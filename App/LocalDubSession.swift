import AVFoundation
import Foundation
import SwiftUI

/// Receives the video's own subtitle cues ahead of display time so we can pre-synthesize and dub straight from them.
final class LegibleReader: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private let onCue: (Double, String) -> Void
    init(onCue: @escaping (Double, String) -> Void) { self.onCue = onCue; super.init() }
    func legibleOutput(_ output: AVPlayerItemLegibleOutput,
                       didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map { $0.string }.joined(separator: " ")
        onCue(itemTime.seconds, text)
    }
}

/// Dubs a local video file: decode audio -> Whisper (short ~9 s first chunk, then 28 s chunks) ->
/// Apple Translation -> Hinglish touch-up -> pre-synthesized neural/iOS voices in time with the video.
/// Gates playback until both the transcript stretch AND the first upcoming line's audio are ready.
@MainActor
final class LocalDubSession: ObservableObject, DubPlayback {
    let url: URL
    let player: AVPlayer
    let engine = DubEngine()
    let translator = TranslatorBridge()
    let pip = PiPBridge()

    @Published var status = ""
    @Published var warning: String?
    @Published var error: String?
    @Published var duration: Double = 0
    @Published var currentTime: Double = 0
    @Published var playingNow = false
    @Published var processedUntil: Double = 0
    @Published var finished = false
    @Published var waiting = true
    @Published var sourceLanguage: String?
    @Published var dubEnabled = true
    @Published var userSpeed: Float = 1.0
    @Published var isScrubbing = false
    @Published private(set) var pipPossible = false
    @Published private(set) var pipActive = false

    private var timeObserver: Any?
    private var work: Task<Void, Never>?
    private var userPaused = false
    private var currentRate: Float = 1
    private var fadeTimer: Timer?
    private var target: DubLanguage = .hi
    private var initialResumeApplied = false
    private var initialStartOffset: Double = 0

    // Caption-based dub: sidecar (.srt/.vtt/.ass) or embedded MP4 legible track
    @Published var usingCaptions = false
    private var usingLiveLegible = false
    private var legibleOutput: AVPlayerItemLegibleOutput?
    private var legibleReader: LegibleReader?
    private var capPrepared = false
    private var capTranslate = false
    private var capHinglish = true
    private var lastCueText = ""
    private var nextCapID = 0

    // Inline <-> Fullscreen layer handoff
    private weak var inlineLayer: AVPlayerLayer?
    private weak var fullScreenLayer: AVPlayerLayer?

    init(url: URL) {
        self.url = url
        self.player = AVPlayer(url: url)
        engine.playback = self
        pip.onStateChange = { [weak self] possible, active in
            self?.pipPossible = possible
            self?.pipActive = active
        }
    }

    // MARK: - Layer & PiP Attachment

    func attachInlineLayer(_ layer: AVPlayerLayer) {
        inlineLayer = layer
        if fullScreenLayer == nil {
            layer.player = player
            pip.attach(to: layer)
        }
    }

    func attachFullScreenLayer(_ layer: AVPlayerLayer) {
        fullScreenLayer = layer
        inlineLayer?.player = nil
        layer.player = player
        pip.attach(to: layer)
    }

    func detachFullScreenLayer(_ layer: AVPlayerLayer) {
        guard fullScreenLayer === layer else { return }
        layer.player = nil
        fullScreenLayer = nil
        if let inlineLayer {
            inlineLayer.player = player
            pip.attach(to: inlineLayer)
        }
    }

    // MARK: - Lifecycle

    func start(state: AppState) {
        guard work == nil else { return }
        target = state.target
        if state.target == .hi { VoiceLibrary.warmUp(state.voiceIDs["hi"]) }
        engine.language = state.target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        engine.userSpeed = userSpeed

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        // Restore saved resume position if available
        if !initialResumeApplied {
            initialResumeApplied = true
            if let resumeSec = WatchProgressStore.shared.resumePosition(for: url) {
                initialStartOffset = resumeSec
                currentTime = resumeSec
                player.seek(to: CMTime(seconds: resumeSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                engine.seek(to: resumeSec)
            }
        }

        // Hold playback initially until first dub line's audio is ready
        if dubEnabled {
            waiting = true
            player.pause()
        }

        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.onTick(time.seconds) }
        }
        let model = state.model.rawValue
        let hinglish = state.hinglish
        let perChar = state.voiceMode == .perChar
        work = Task { [weak self] in
            await self?.pipeline(model: model, hinglish: hinglish, perChar: perChar)
        }
    }

    func close() {
        WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration, force: true)
        work?.cancel()
        work = nil
        pip.stop()
        engine.shutdown()
        translator.stop()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        fadeTimer?.invalidate()
    }

    /// Re-dub in a different language (from the in-player language menu).
    func restart(state: AppState) {
        let keepTime = currentTime
        work?.cancel(); work = nil
        engine.stop(); engine.setLines([])
        if let out = legibleOutput { player.currentItem?.remove(out) }
        legibleOutput = nil; legibleReader = nil
        usingCaptions = false; usingLiveLegible = false
        capPrepared = false; capTranslate = false; lastCueText = ""; nextCapID = 0
        finished = false; waiting = true; processedUntil = 0; status = "डब तैयार हो रहा है…"; error = nil; warning = nil; sourceLanguage = nil
        initialStartOffset = keepTime
        player.pause()
        engine.seek(to: keepTime)
        start(state: state)
    }

    // MARK: - Playback Gate & Transport

    private var isPlaying: Bool { player.timeControlStatus == .playing || player.rate > 0 }
    private var effectiveRate: Float { max(0.25, min(3.0, currentRate * userSpeed)) }

    var displayStatus: String {
        if !dubEnabled { return "डब बंद है — मूल आवाज़ चल रही है" }
        if !status.isEmpty { return status }
        if waiting { return "डब तैयार हो रहा है…" }
        return ""
    }

    private func isPlaybackUngated(at t: Double) -> Bool {
        guard dubEnabled else { return true }
        if usingLiveLegible && engine.lines.isEmpty {
            // AVPlayerItemLegibleOutput pushes cues as item time advances; once a cue arrives, normal prefetch applies.
            return true
        }
        let transcriptReady = finished || processedUntil > t + 3.5
        guard transcriptReady else { return false }
        return engine.isFirstUpcomingLineReady(at: t)
    }

    private func onTick(_ t: Double) {
        guard t.isFinite else { return }
        if !isScrubbing {
            currentTime = max(0, t)
        }
        let pl = isPlaying
        if playingNow != pl { playingNow = pl }
        if duration <= 0, let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 {
            duration = d
        }

        if pl && currentTime > 1.5 {
            WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration)
        }

        let effT = currentTime
        if dubEnabled {
            let needTranscriptWait = !finished && !usingLiveLegible && effT > processedUntil - 0.5
            let firstLineReady = engine.isFirstUpcomingLineReady(at: effT)

            if needTranscriptWait {
                if pl { player.pause() }
                if !waiting { waiting = true }
            } else if waiting {
                if isPlaybackUngated(at: effT) {
                    waiting = false
                    if !userPaused {
                        player.playImmediately(atRate: effectiveRate)
                    }
                } else if pl {
                    player.pause()
                }
            } else if !firstLineReady,
                      let nextLine = engine.firstUpcomingLine(at: effT, within: 0.35),
                      effT >= nextLine.start - 0.05 {
                // Right on top of an uncached line (e.g. immediately after seek): hold briefly so dialogue isn't missed
                player.pause()
                waiting = true
            }

            engine.tick(time: effT, playing: isPlaying && !waiting)
        } else if waiting {
            waiting = false
            if !userPaused { player.playImmediately(atRate: effectiveRate) }
        }
    }

    func userTogglePlay() {
        if isPlaying || (!userPaused && waiting) {
            player.pause()
            userPaused = true
            playingNow = false
            WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration, force: true)
        } else {
            userPaused = false
            if dubEnabled && !isPlaybackUngated(at: currentTime) {
                waiting = true
            } else {
                waiting = false
                player.playImmediately(atRate: effectiveRate)
                playingNow = true
            }
        }
    }

    func skip(by seconds: Double) {
        let targetSec = max(0, min(duration > 0 ? duration : Double.greatestFiniteMagnitude, currentTime + seconds))
        commitSeek(to: targetSec)
    }

    func seek(to fraction: Double) {
        guard duration > 0 else { return }
        let targetSec = max(0, min(duration, fraction * duration))
        commitSeek(to: targetSec)
    }

    func handleScrub(fraction: Double, editing: Bool) {
        guard duration > 0 else { return }
        let targetSec = max(0, min(duration, fraction * duration))
        isScrubbing = editing
        currentTime = targetSec
        if !editing {
            commitSeek(to: targetSec)
        }
    }

    private func commitSeek(to targetSec: Double) {
        currentTime = targetSec
        player.seek(to: CMTime(seconds: targetSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        engine.seek(to: targetSec)
        WatchProgressStore.shared.record(url: url, position: targetSec, duration: duration, force: true)
        if dubEnabled && !isPlaybackUngated(at: targetSec) {
            player.pause()
            waiting = true
        }
    }

    func setDubEnabled(_ enabled: Bool, state: AppState) {
        dubEnabled = enabled
        if !enabled {
            waiting = false
            engine.stop()
            fadeTimer?.invalidate()
            player.volume = 1
            currentRate = 1
            if isPlaying { player.rate = effectiveRate }
            else if !userPaused { player.playImmediately(atRate: effectiveRate) }
        } else if work == nil && engine.lines.isEmpty && !usingCaptions {
            start(state: state)
        } else if !isPlaybackUngated(at: currentTime) {
            player.pause()
            waiting = true
        }
    }

    func setUserSpeed(_ speed: Float) {
        userSpeed = speed
        engine.userSpeed = speed
        if isPlaying { player.rate = effectiveRate }
    }

    private var fadeFrom: Float = 1
    private var fadeTo: Float = 1
    private var fadeStep = 0

    func setOriginalLevel(_ level: Float) {
        let targetLevel = dubEnabled ? level : 1
        fadeTimer?.invalidate()
        fadeFrom = player.volume
        fadeTo = targetLevel
        fadeStep = 0
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] tm in
            MainActor.assumeIsolated {
                guard let self else { tm.invalidate(); return }
                self.fadeStep += 1
                let k = Float(min(1, Double(self.fadeStep) / 6))
                self.player.volume = self.fadeFrom + (self.fadeTo - self.fadeFrom) * k
                if self.fadeStep >= 6 { tm.invalidate() }
            }
        }
    }

    func setRate(_ rate: Float) {
        currentRate = rate
        if isPlaying { player.rate = effectiveRate }
    }

    // MARK: - Dub Pipeline (Cache -> Sidecar/Embedded Subtitles -> Fast-Start Whisper)

    private func pipeline(model: String, hinglish: Bool, perChar: Bool) async {
        do {
            // 1. Cached dub of this video: load lines and let DubEngine prefetch from current position
            if let cached = DubCache.load(video: url, target: target, model: model) {
                duration = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
                if !duration.isFinite || duration <= 0 { duration = cached.lines.last?.end ?? 0 }
                sourceLanguage = cached.language
                engine.setLines(cached.lines)
                processedUntil = max(duration, cached.lines.last?.end ?? 0) + 1
                finished = true
                status = ""
                return
            }

            // 2. Sidecar subtitle file (.srt / .vtt / .ass) -> full timeline known upfront for 40 s prefetch
            if let extracted = await SubtitleExtractor.extract(for: url, preferredLang: target.rawValue),
               !extracted.cues.isEmpty {
                try await runSidecarSubtitleDub(extracted, model: model, hinglish: hinglish)
                return
            }

            // 3. Embedded MP4/MOV subtitle track with 12 s advance cue lookahead
            capHinglish = hinglish
            if await tryEmbeddedSubtitleDub() { return }

            // 4. On-device Whisper: short ~9 s first chunk for fast time-to-first-dub, then 28 s chunks continuously
            let modelReady = await Transcriber.shared.isLoaded(model)
            status = modelReady ? "डब तैयार हो रहा है…" : "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है…"
            let loader = Task { () throws -> Void in
                try await Transcriber.shared.load(model: model) { p in
                    Task { @MainActor [weak self] in
                        guard let self, !self.finished, p < 1 else { return }
                        self.status = "आवाज़ पहचानने वाला मॉडल डाउनलोड हो रहा है (सिर्फ़ पहली बार)… \(Int(p * 100))%"
                    }
                }
            }
            let samples = try await AudioExtractor.extract16kMono(url: url)
            let sr = Double(AudioExtractor.sampleRate)
            duration = Double(samples.count) / sr
            let readyNow = await Transcriber.shared.isLoaded(model)
            if !modelReady && !readyNow {
                status = "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है… (पहली बार 1–2 मिनट)"
            }
            try await loader.value

            var language: String?
            var translate = false
            var englishPivot = false
            var all: [DubLine] = []

            let startSample: Int
            if initialStartOffset > 12.0 && initialStartOffset < duration - 5.0 {
                startSample = max(0, min(samples.count, Int((initialStartOffset - 1.0) * sr)))
            } else {
                startSample = 0
            }
            var pos = startSample
            var chunkIndex = 0

            while pos < samples.count {
                if Task.isCancelled { return }
                // Short first chunk (~9 s) for fast first-line playback, then normal 28 s chunks
                let targetSec: Double = (chunkIndex == 0) ? 9.0 : 28.0
                let minCutSec: Double = (chunkIndex == 0) ? 4.5 : 6.0
                let windowSec: Int = (chunkIndex == 0) ? Int(1.5 * sr) : Int(2.0 * sr)

                var end = min(samples.count, pos + Int(targetSec * sr))
                if end < samples.count {
                    let cut = AudioExtractor.quietCut(samples, near: end, window: windowSec)
                    if cut > pos + Int(minCutSec * sr) { end = cut }
                }

                status = chunkIndex == 0
                    ? "डब तैयार हो रहा है…"
                    : "आगे की डब तैयार हो रही है… \(Self.clock(Double(pos) / sr)) / \(Self.clock(duration))"

                let result = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: englishPivot)
                if language == nil && !result.segments.isEmpty {
                    language = result.language
                    sourceLanguage = result.language
                    (translate, englishPivot) = await setUpTranslation(from: result.language)
                    if englishPivot {
                        let again = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: true)
                        all += try await makeLines(again.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                                   samples: samples, startID: all.count, translate: translate,
                                                   sourceIsEnglish: true, hinglish: hinglish, perChar: perChar)
                        pos = end
                        chunkIndex += 1
                        processedUntil = Double(end) / sr
                        continue
                    }
                }
                let srcIsEnglish = englishPivot || LangUtil.same(language, "en")
                all += try await makeLines(result.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                           samples: samples, startID: all.count, translate: translate,
                                           sourceIsEnglish: srcIsEnglish, hinglish: hinglish, perChar: perChar)
                pos = end
                chunkIndex += 1
                processedUntil = Double(end) / sr
                if !waiting { status = "" }
            }
            finished = true
            status = ""
            if all.isEmpty { warning = "इस वीडियो में बोली नहीं मिली।" }
            if startSample == 0 {
                DubCache.save(video: url, target: target, model: model, language: language ?? "", lines: all)
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
            status = ""
            finished = true
        }
    }

    // MARK: - Subtitle Dubbing

    private func runSidecarSubtitleDub(_ extracted: ExtractedSubtitles, model: String, hinglish: Bool) async throws {
        usingCaptions = true
        duration = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? (extracted.cues.last?.end ?? 0)
        let src = extracted.language ?? "en"
        sourceLanguage = src
        let needTranslate: Bool
        if LangUtil.same(src, target.rawValue) {
            needTranslate = false
        } else {
            needTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src), target: target.localeLanguage)
            if !needTranslate {
                warning = "इस सबटाइटल भाषा का अनुवाद उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।"
            }
        }

        status = "डब तैयार हो रहा है…"
        let cues = extracted.cues
        let srcIsEn = LangUtil.same(src, "en")
        var allLines: [DubLine] = []
        var idx = 0

        while idx < cues.count {
            if Task.isCancelled { return }
            let batchSize = idx == 0 ? 12 : 40
            let upper = min(cues.count, idx + batchSize)
            let slice = Array(cues[idx..<upper])
            var texts = slice.map(\.text)
            if needTranslate {
                do { texts = try await translator.translate(texts) }
                catch { warning = "अनुवाद नहीं हो पाया — मूल सबटाइटल बोल रहा हूँ।" }
            }
            if target == .hi && hinglish {
                texts = zip(texts, slice).map { Hinglish.shared.convert($0.0, english: srcIsEn ? $0.1.text : nil) }
            }
            let built = slice.enumerated().map { offset, cue in
                DubLine(id: idx + offset, start: cue.start, end: cue.end, source: cue.text, text: texts[offset], pitch: nil)
            }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }

            engine.append(built)
            allLines.append(contentsOf: built)
            processedUntil = slice.last?.end ?? processedUntil
            idx = upper
            if !waiting { status = "" }
        }
        finished = true
        status = ""
        DubCache.save(video: url, target: target, model: model, language: src, lines: allLines)
    }

    private func tryEmbeddedSubtitleDub() async -> Bool {
        let asset = (player.currentItem?.asset as? AVURLAsset) ?? AVURLAsset(url: url)
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible), !group.options.isEmpty else { return false }
        let option = group.options.first { $0.mediaType == .subtitle } ?? group.options.first { $0.mediaType == .closedCaption } ?? group.options[0]
        player.currentItem?.select(option, in: group)
        let out = AVPlayerItemLegibleOutput()
        // Deliver embedded MP4 subtitle cues 12 seconds ahead of display time so neural TTS prefetches them in time!
        out.advanceIntervalForDelegateInvocation = 12.0
        let reader = LegibleReader { [weak self] t, text in
            Task { @MainActor in await self?.handleCue(t, text) }
        }
        out.setDelegate(reader, queue: .main)
        player.currentItem?.add(out)
        legibleOutput = out; legibleReader = reader
        usingCaptions = true
        usingLiveLegible = true
        duration = (try? await asset.load(.duration).seconds) ?? 0
        sourceLanguage = option.extendedLanguageTag ?? option.locale?.language.languageCode?.identifier
        processedUntil = (duration.isFinite ? duration : 0) + 1
        finished = true
        status = ""
        return true
    }

    private func handleCue(_ t: Double, _ raw: String) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != lastCueText else { return }
        lastCueText = text
        let src = sourceLanguage ?? "en"
        if !capPrepared {
            capPrepared = true
            if LangUtil.same(src, target.rawValue) { capTranslate = false }
            else { capTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src), target: target.localeLanguage) }
        }
        var out = text
        if capTranslate { out = (try? await translator.translate([text]))?.first ?? text }
        if target == .hi && capHinglish { out = Hinglish.shared.convert(out, english: LangUtil.same(src, "en") ? text : nil) }
        let dur = max(2.2, Double(out.count) / max(8.0, target.charsPerSecond))
        engine.append([DubLine(id: nextCapID, start: t, end: t + dur, source: text, text: out, pitch: nil)])
        nextCapID += 1
    }

    private func setUpTranslation(from lang: String) async -> (Bool, Bool) {
        if LangUtil.same(lang, target.rawValue) { return (false, false) }
        if await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: lang), target: target.localeLanguage) {
            return (true, false)
        }
        if target == .en { return (false, true) }
        if await translator.prepare(source: Locale.Language(identifier: "en"), target: target.localeLanguage) {
            warning = "\(LangUtil.displayName(lang)) से सीधा अनुवाद नहीं होता, इसलिए पहले English में बदलकर अनुवाद हो रहा है।"
            return (true, true)
        }
        warning = "इस भाषा का अनुवाद फोन पर उपलब्ध नहीं है — मूल भाषा में ही बोल रहा हूँ।"
        return (false, false)
    }

    private func makeLines(_ heard: [HeardSegment], offset: Double, chunkEnd: Double, samples: [Float], startID: Int,
                           translate: Bool, sourceIsEnglish: Bool, hinglish: Bool, perChar: Bool) async throws -> [DubLine] {
        let merged = Self.merge(heard.map {
            HeardSegment(start: $0.start + offset, end: min($0.end + offset, chunkEnd), text: $0.text)
        })
        if merged.isEmpty { return [] }
        var texts = merged.map(\.text)
        if translate {
            do {
                texts = try await translator.translate(texts)
            } catch {
                warning = "अनुवाद नहीं हो पाया (\(error.localizedDescription)) — मूल भाषा में बोल रहा हूँ।"
            }
        }
        if target == .hi && hinglish {
            texts = zip(texts, merged).map { Hinglish.shared.convert($0.0, english: sourceIsEnglish ? $0.1.text : nil) }
        }
        let sr = Double(AudioExtractor.sampleRate)
        let lines = merged.enumerated().map { i, s in
            DubLine(id: startID + i, start: s.start, end: s.end, source: s.text, text: texts[i],
                    pitch: perChar ? AudioExtractor.medianPitch(samples, from: Int(s.start * sr), to: Int(s.end * sr)) : nil)
        }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        engine.append(lines)
        return lines
    }

    static func merge(_ segs: [HeardSegment]) -> [HeardSegment] {
        var out: [HeardSegment] = []
        let sentenceEnd = try! NSRegularExpression(pattern: "[.?!।॥。？！؟…][\"'”’)\\]]*$")
        for s in segs {
            if var last = out.last {
                let ended = sentenceEnd.firstMatch(in: last.text, range: NSRange(last.text.startIndex..., in: last.text)) != nil
                if s.start - last.end <= 0.6 && s.end - last.start <= 8 && last.text.count + s.text.count < 200 && !ended {
                    last.text += " " + s.text
                    last.end = max(last.end, s.end)
                    out[out.count - 1] = last
                    continue
                }
            }
            out.append(s)
        }
        return out
    }

    nonisolated static func clock(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Finished dubs are kept, so opening the same video again starts instantly.
enum DubCache {
    struct File: Codable {
        var language: String
        var lines: [Line]
        struct Line: Codable { var start, end: Double; var source, text: String; var pitch: Double? }
    }

    private static func path(video: URL, target: DubLanguage, model: String) -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int) ?? 0
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("dubs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "\(video.lastPathComponent)-\(size)-\(target.rawValue)-\(model)".replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(name + ".json")
    }

    static func load(video: URL, target: DubLanguage, model: String) -> (language: String, lines: [DubLine])? {
        guard let data = try? Data(contentsOf: path(video: video, target: target, model: model)),
              let f = try? JSONDecoder().decode(File.self, from: data), !f.lines.isEmpty else { return nil }
        let lines = f.lines.enumerated().map { i, l in
            DubLine(id: i, start: l.start, end: l.end, source: l.source, text: l.text, pitch: l.pitch)
        }
        return (f.language, lines)
    }

    static func save(video: URL, target: DubLanguage, model: String, language: String, lines: [DubLine]) {
        guard !lines.isEmpty else { return }
        let f = File(language: language, lines: lines.map { .init(start: $0.start, end: $0.end, source: $0.source, text: $0.text, pitch: $0.pitch) })
        if let data = try? JSONEncoder().encode(f) {
            try? data.write(to: path(video: video, target: target, model: model))
        }
    }
}
