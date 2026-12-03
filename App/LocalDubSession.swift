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
        let text = strings.map { $0.string }.joined(separator: "\n")
        onCue(itemTime.seconds, text)
    }
}

/// Dubs a local AVFoundation-playable video file using priority:
///   Source 1: Sidecar (.srt/.vtt/.ass) or embedded MP4/MOV legible tracks
///   Source 2: On-screen Vision OCR ahead-of-playback pre-scan (hardsubs)
///   Source 3: On-device Whisper speech recognition
/// Supports manual source & track switching, the "स्क्रीन पर भी सबटाइटल मिले — बदलें?" hint pill,
/// ASS/SDH cleanup (tag-only lines shown without dubbing), and ±1 s timing offset.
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

    // Subtitle source selection, track picker & screen-OCR hint
    @Published var sourceChoice: SubtitleSourceChoice = .auto
    @Published var activeSource: ActiveSubtitleSource = .none
    @Published var availableTracks: [SubtitleTrackOption] = []
    @Published var selectedTrackID: String? = nil
    @Published var screenSubtitlesAlsoFound = false
    @Published var screenHintDismissed = false
    @Published var usingCaptions = false

    var showScreenHint: Bool {
        screenSubtitlesAlsoFound && !screenHintDismissed && activeSource == .textSubtitles
    }

    private var timeObserver: Any?
    private var work: Task<Void, Never>?
    private var screenProbeTask: Task<Void, Never>?
    private var ocrAnchor = OCRScanAnchor()
    private var pipelineGen = 0
    private var userPaused = false
    private var currentRate: Float = 1
    private var fadeTimer: Timer?
    private var target: DubLanguage = .hi
    private var ocrLanguage: OCRLanguageOption = .auto
    private var initialResumeApplied = false
    private var initialStartOffset: Double = 0
    private var seekGuardTarget: Double?
    private var seekGuardUntil: Double = 0

    // Embedded MP4 legible track live feed
    private var usingLiveLegible = false
    private var legibleOutput: AVPlayerItemLegibleOutput?
    private var legibleReader: LegibleReader?
    private var capPrepared = false
    private var capTranslate = false
    private var capHinglish = true
    private var lastCueText = ""
    private var nextCapID = 0

    // Streaming OCR pre-scan state (MainActor-isolated so @Sendable callbacks capture no mutable locals)
    private var ocrTranslationReady = false
    private var ocrNeedTranslate = false
    private var ocrDetectedSrcLang: String? = nil
    private var ocrNextLineID = 0
    private var ocrAllBuiltLines: [DubLine] = []
    private var ocrHinglish = true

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

    // MARK: - Lifecycle & Settings Sync

    func start(state: AppState) {
        guard work == nil else { return }
        configureEngine(state: state)

        try? AVAudioSessionHelper.activate()

        // Restore saved resume position if available
        if !initialResumeApplied {
            initialResumeApplied = true
            if let resumeSec = WatchProgressStore.shared.resumePosition(for: url) {
                initialStartOffset = resumeSec
                currentTime = resumeSec
                seekGuardTarget = resumeSec
                seekGuardUntil = CFAbsoluteTimeGetCurrent() + 0.75
                player.seek(to: CMTime(seconds: resumeSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                engine.seek(to: resumeSec)
            }
        }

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
        let ocrLang = state.ocrLanguage
        let chosenSource = sourceChoice
        let chosenTrack = selectedTrackID
        pipelineGen += 1
        let gen = pipelineGen
        ocrAnchor = OCRScanAnchor()

        work = Task { [weak self] in
            await self?.pipeline(
                gen: gen,
                model: model,
                hinglish: hinglish,
                perChar: perChar,
                ocrLang: ocrLang,
                sourceChoice: chosenSource,
                trackID: chosenTrack
            )
        }
    }

    private func configureEngine(state: AppState) {
        target = state.target
        ocrLanguage = state.ocrLanguage
        VoiceLibrary.warmUp(state.voiceIDs[state.target.rawValue], for: state.target)
        engine.language = state.target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        engine.userSpeed = userSpeed
        engine.timingOffset = state.dubOffset
    }

    func close() {
        WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration, force: true)
        pipelineGen += 1
        work?.cancel()
        work = nil
        screenProbeTask?.cancel()
        screenProbeTask = nil
        detachLegibleOutput()
        pip.onStateChange = nil
        pip.stop()
        engine.playback = nil
        engine.shutdown()
        translator.stop()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        fadeTimer?.invalidate()
        fadeTimer = nil
        player.replaceCurrentItem(with: nil)
    }

    private func detachLegibleOutput() {
        if let out = legibleOutput {
            player.currentItem?.remove(out)
        }
        legibleOutput = nil
        legibleReader = nil
    }

    /// Re-dubs from the current playhead (language change, source switch, track switch, or OCR language change).
    func restart(state: AppState) {
        let keepTime = currentTime
        pipelineGen += 1
        work?.cancel(); work = nil
        screenProbeTask?.cancel(); screenProbeTask = nil
        detachLegibleOutput()
        engine.stop()
        engine.setLines([])
        usingCaptions = false
        usingLiveLegible = false
        capPrepared = false
        capTranslate = false
        lastCueText = ""
        nextCapID = 0
        activeSource = .none
        finished = false
        waiting = dubEnabled
        processedUntil = 0
        status = "डब तैयार हो रहा है…"
        error = nil
        warning = nil
        sourceLanguage = nil
        initialStartOffset = keepTime
        player.pause()
        engine.seek(to: keepTime)
        start(state: state)
    }

    func selectSource(_ choice: SubtitleSourceChoice, state: AppState) {
        sourceChoice = choice
        if choice == .screenOCR { screenHintDismissed = true }
        restart(state: state)
    }

    func selectTrack(_ trackID: String, state: AppState) {
        selectedTrackID = trackID
        sourceChoice = .textSubtitles
        restart(state: state)
    }

    func selectOCRLanguage(_ lang: OCRLanguageOption, state: AppState) {
        state.ocrLanguage = lang
        ocrLanguage = lang
        if activeSource == .screenOCR || sourceChoice == .screenOCR {
            restart(state: state)
        }
    }

    func selectVoice(_ voiceID: String, state: AppState) {
        state.voiceIDs[state.target.rawValue] = voiceID
        VoiceLibrary.warmUp(voiceID, for: state.target)
        engine.preferredVoiceID = voiceID.isEmpty ? nil : voiceID
    }

    func setOriginalVolume(_ vol: Double, state: AppState) {
        state.origVolume = vol
        engine.originalLevel = Float(vol)
    }

    func setDubOffset(_ offset: Double, state: AppState) {
        state.dubOffset = offset
        engine.timingOffset = offset
    }

    func dismissScreenHint() {
        screenHintDismissed = true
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
            return true
        }
        let transcriptReady = finished || processedUntil > t + 3.5
        guard transcriptReady else { return false }
        return engine.isFirstUpcomingLineReady(at: t)
    }

    private func onTick(_ t: Double) {
        guard t.isFinite else { return }
        if !isScrubbing {
            let settlingSeek: Bool
            if let targetSec = seekGuardTarget, CFAbsoluteTimeGetCurrent() < seekGuardUntil {
                if abs(t - targetSec) < 1.5 {
                    seekGuardTarget = nil
                    settlingSeek = false
                } else {
                    settlingSeek = true
                }
            } else {
                seekGuardTarget = nil
                settlingSeek = false
            }
            if !settlingSeek {
                currentTime = max(0, t)
            }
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
        if activeSource == .screenOCR && !finished {
            let anchor = ocrAnchor
            Task { await anchor.updatePlayhead(effT) }
        }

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
        seekGuardTarget = targetSec
        seekGuardUntil = CFAbsoluteTimeGetCurrent() + 0.75
        player.seek(to: CMTime(seconds: targetSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        engine.seek(to: targetSec)
        if activeSource == .screenOCR && !finished {
            let anchor = ocrAnchor
            Task { await anchor.requestSeek(targetSec) }
        }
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
            fadeTimer = nil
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
                if self.fadeStep >= 6 {
                    tm.invalidate()
                    if self.fadeTimer === tm { self.fadeTimer = nil }
                }
            }
        }
    }

    func setRate(_ rate: Float) {
        currentRate = rate
        if isPlaying { player.rate = effectiveRate }
    }

    // MARK: - Track Discovery

    private func discoverAllTextTracks() async -> [SubtitleTrackOption] {
        let sidecarCatalog = await SubtitleExtractor.discoverTracks(for: url)
        var all = sidecarCatalog.textTracks
        let asset = (player.currentItem?.asset as? AVURLAsset) ?? AVURLAsset(url: url)
        if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
            for (i, opt) in group.options.enumerated() {
                if opt.mediaType == .subtitle || opt.mediaType == .closedCaption {
                    let lang = opt.extendedLanguageTag ?? opt.locale?.language.languageCode?.identifier
                    let title = opt.displayName.isEmpty
                        ? (lang.map { LangUtil.displayName($0) } ?? "ट्रैक \(i + 1)")
                        : opt.displayName
                    all.append(SubtitleTrackOption(
                        id: "legible:\(i)",
                        title: "\(title) (वीडियो)",
                        language: lang,
                        isImageTrack: false
                    ))
                }
            }
        }
        return all
    }

    // MARK: - Unified 3-Source Pipeline (1: Text Subs > 2: On-Screen OCR > 3: Whisper)

    private func pipeline(
        gen: Int,
        model: String,
        hinglish: Bool,
        perChar: Bool,
        ocrLang: OCRLanguageOption,
        sourceChoice: SubtitleSourceChoice,
        trackID: String?
    ) async {
        do {
            let asset = (player.currentItem?.asset as? AVURLAsset) ?? AVURLAsset(url: url)
            if let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0 {
                duration = d
            }
            guard gen == pipelineGen, !Task.isCancelled else { return }

            let tracks = await discoverAllTextTracks()
            guard gen == pipelineGen, !Task.isCancelled else { return }
            availableTracks = tracks

            switch sourceChoice {
            case .textSubtitles:
                if await tryTextSubtitleSource(gen: gen, trackID: trackID, model: model, hinglish: hinglish, ocrLang: ocrLang) {
                    return
                }
                guard gen == pipelineGen else { return }
                warning = "इस वीडियो में टेक्स्ट सबटाइटल नहीं मिले — 'स्क्रीन पर लिखे सबटाइटल' या 'आवाज़ से (Whisper)' चुनें।"
                status = ""
                finished = true
                waiting = false
                return

            case .screenOCR:
                try await runScreenOCRDub(gen: gen, ocrLang: ocrLang, model: model, hinglish: hinglish)
                return

            case .whisper:
                try await runWhisperDub(gen: gen, model: model, hinglish: hinglish, perChar: perChar)
                return

            case .auto:
                // Priority 1: Sidecar or embedded text subtitles
                if await tryTextSubtitleSource(gen: gen, trackID: trackID, model: model, hinglish: hinglish, ocrLang: ocrLang) {
                    return
                }
                guard gen == pipelineGen, !Task.isCancelled else { return }

                // Priority 2: On-screen burned-in subtitles (Vision OCR)
                status = "स्क्रीन पर लिखे सबटाइटल खोज रहा हूँ…"
                let hasScreenSubs = await LocalAssetOCRScanner.probe(url: url, ocrLanguage: ocrLang)
                guard gen == pipelineGen, !Task.isCancelled else { return }
                if hasScreenSubs {
                    screenSubtitlesAlsoFound = true
                    try await runScreenOCRDub(gen: gen, ocrLang: ocrLang, model: model, hinglish: hinglish)
                    return
                }

                // Priority 3: On-device Whisper speech recognition
                try await runWhisperDub(gen: gen, model: model, hinglish: hinglish, perChar: perChar)
            }
        } catch is CancellationError {
            return
        } catch {
            guard gen == pipelineGen else { return }
            self.error = error.localizedDescription
            status = ""
            finished = true
        }
    }

    private func tryTextSubtitleSource(
        gen: Int,
        trackID: String?,
        model: String,
        hinglish: Bool,
        ocrLang: OCRLanguageOption
    ) async -> Bool {
        // Explicit legible track requested
        if let tid = trackID, tid.hasPrefix("legible:") {
            capHinglish = hinglish
            if await tryEmbeddedSubtitleDub(trackID: tid) {
                activeSource = .textSubtitles
                selectedTrackID = tid
                launchBackgroundScreenProbe(gen: gen, ocrLang: ocrLang)
                return true
            }
            return false
        }

        // Sidecar (.srt/.vtt/.ass) or explicit sidecar track
        if let extracted = await SubtitleExtractor.extract(for: url, preferredLang: target.rawValue, trackID: trackID),
           !extracted.cues.isEmpty {
            guard gen == pipelineGen, !Task.isCancelled else { return true }
            activeSource = .textSubtitles
            selectedTrackID = extracted.trackID
            launchBackgroundScreenProbe(gen: gen, ocrLang: ocrLang)
            do {
                try await runSidecarSubtitleDub(gen: gen, extracted: extracted, model: model, hinglish: hinglish)
            } catch is CancellationError {
                return true
            } catch {
                warning = error.localizedDescription
                finished = true
                status = ""
            }
            return true
        }

        // Embedded MP4/MOV legible track
        capHinglish = hinglish
        if await tryEmbeddedSubtitleDub(trackID: nil) {
            activeSource = .textSubtitles
            launchBackgroundScreenProbe(gen: gen, ocrLang: ocrLang)
            return true
        }
        return false
    }

    /// Probes in the background while Source 1 is active so if burned-in subtitles ALSO exist,
    /// we show the hint pill: "स्क्रीन पर भी सबटाइटल मिले — बदलें?".
    private func launchBackgroundScreenProbe(gen: Int, ocrLang: OCRLanguageOption) {
        screenProbeTask?.cancel()
        screenSubtitlesAlsoFound = false
        screenProbeTask = Task { [weak self] in
            guard let self else { return }
            let found = await LocalAssetOCRScanner.probe(url: self.url, ocrLanguage: ocrLang)
            guard !Task.isCancelled, gen == self.pipelineGen else { return }
            if found {
                self.screenSubtitlesAlsoFound = true
            }
        }
    }

    // MARK: - Source 1: Sidecar & Embedded Legible Subtitles

    private func runSidecarSubtitleDub(
        gen: Int,
        extracted: ExtractedSubtitles,
        model: String,
        hinglish: Bool
    ) async throws {
        usingCaptions = true
        let cacheKey = "text-\(extracted.trackID.hashValue)"
        if let cached = DubCache.load(video: url, target: target, sourceKey: cacheKey) {
            sourceLanguage = cached.language
            engine.setLines(cached.lines)
            processedUntil = max(duration, cached.lines.last?.end ?? 0) + 1
            finished = true
            status = ""
            return
        }

        if duration <= 0 {
            duration = extracted.cues.last?.end ?? 0
        }
        let sampleText = extracted.cues.first(where: { $0.speakable })?.text
        let src = extracted.language ?? sampleText.map { LangUtil.infer(fromText: $0) } ?? "en"
        sourceLanguage = src

        let needTranslate: Bool
        if LangUtil.same(src, target.rawValue) {
            needTranslate = false
        } else {
            needTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src, sampleText: sampleText), target: target.localeLanguage)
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
            if Task.isCancelled || gen != pipelineGen { return }
            let batchSize = idx == 0 ? 12 : 40
            let upper = min(cues.count, idx + batchSize)
            let slice = Array(cues[idx..<upper])
            let built = await buildLinesFromCues(
                slice,
                baseID: idx,
                needTranslate: needTranslate,
                srcIsEnglish: srcIsEn,
                hinglish: hinglish
            )
            guard !Task.isCancelled, gen == pipelineGen else { return }
            engine.append(built)
            allLines.append(contentsOf: built)
            processedUntil = slice.last?.end ?? processedUntil
            idx = upper
            if !waiting { status = "" }
        }
        finished = true
        status = ""
        DubCache.save(video: url, target: target, sourceKey: cacheKey, language: src, lines: allLines)
    }

    private func buildLinesFromCues(
        _ slice: [SubtitleCue],
        baseID: Int,
        needTranslate: Bool,
        srcIsEnglish: Bool,
        hinglish: Bool
    ) async -> [DubLine] {
        let speakableIndices = slice.indices.filter { slice[$0].speakable && !slice[$0].text.isEmpty }
        var translatedByOffset: [Int: String] = [:]

        if !speakableIndices.isEmpty {
            var texts = speakableIndices.map { slice[$0].text }
            if needTranslate {
                do {
                    texts = try await translator.translate(texts)
                } catch {
                    warning = "अनुवाद नहीं हो पाया — मूल सबटाइटल बोल रहा हूँ।"
                }
            }
            if target == .hi && hinglish {
                let batch = speakableIndices.enumerated().map { pos, sliceIdx -> (hindi: String, english: String?) in
                    let raw = pos < texts.count ? texts[pos] : slice[sliceIdx].text
                    return (raw, srcIsEnglish ? slice[sliceIdx].text : nil)
                }
                texts = await Hinglish.shared.convertBatch(batch)
            }
            for (pos, sliceIdx) in speakableIndices.enumerated() {
                let out = pos < texts.count ? texts[pos] : slice[sliceIdx].text
                translatedByOffset[sliceIdx] = out.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var built: [DubLine] = []
        for (offset, cue) in slice.enumerated() {
            if cue.speakable {
                let finalText = translatedByOffset[offset] ?? cue.text
                if !finalText.isEmpty {
                    built.append(DubLine(
                        id: baseID + offset,
                        start: cue.start,
                        end: cue.end,
                        source: cue.displayText,
                        text: finalText,
                        pitch: nil,
                        speakable: true
                    ))
                }
            } else if !cue.displayText.isEmpty {
                // SDH tag-only line: shown in caption overlay without translation or TTS
                built.append(DubLine(
                    id: baseID + offset,
                    start: cue.start,
                    end: cue.end,
                    source: cue.displayText,
                    text: cue.displayText,
                    pitch: nil,
                    speakable: false
                ))
            }
        }
        return built
    }

    private func tryEmbeddedSubtitleDub(trackID: String?) async -> Bool {
        let asset = (player.currentItem?.asset as? AVURLAsset) ?? AVURLAsset(url: url)
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible), !group.options.isEmpty else { return false }

        let chosenIndex: Int
        if let tid = trackID, tid.hasPrefix("legible:"),
           let idx = Int(tid.dropFirst("legible:".count)),
           idx >= 0 && idx < group.options.count {
            chosenIndex = idx
        } else if let subIdx = group.options.firstIndex(where: { $0.mediaType == .subtitle }) {
            chosenIndex = subIdx
        } else if let ccIdx = group.options.firstIndex(where: { $0.mediaType == .closedCaption }) {
            chosenIndex = ccIdx
        } else {
            chosenIndex = 0
        }

        let option = group.options[chosenIndex]
        player.currentItem?.select(option, in: group)
        detachLegibleOutput()
        let out = AVPlayerItemLegibleOutput()
        out.advanceIntervalForDelegateInvocation = 12.0
        let reader = LegibleReader { [weak self] t, text in
            Task { @MainActor in await self?.handleCue(t, text) }
        }
        out.setDelegate(reader, queue: .main)
        player.currentItem?.add(out)
        legibleOutput = out
        legibleReader = reader
        selectedTrackID = "legible:\(chosenIndex)"
        usingCaptions = true
        usingLiveLegible = true
        if duration <= 0 {
            duration = (try? await asset.load(.duration).seconds) ?? 0
        }
        sourceLanguage = option.extendedLanguageTag ?? option.locale?.language.languageCode?.identifier
        processedUntil = (duration.isFinite ? duration : 0) + 1
        finished = true
        status = ""
        return true
    }

    private func handleCue(_ t: Double, _ raw: String) async {
        guard activeSource == .textSubtitles, usingLiveLegible else { return }
        guard let cleaned = SubtitleTextCleaner.cleanSRTorVTT(raw), !cleaned.isEmpty else { return }
        let dedupeText = cleaned.displayText
        guard dedupeText != lastCueText else { return }
        lastCueText = dedupeText

        if cleaned.isTagOnly {
            let dur = 2.4
            engine.append([DubLine(
                id: nextCapID,
                start: t,
                end: t + dur,
                source: cleaned.displayText,
                text: cleaned.displayText,
                pitch: nil,
                speakable: false
            )])
            nextCapID += 1
            return
        }

        let speech = cleaned.speechText
        let src = sourceLanguage ?? LangUtil.infer(fromText: speech)
        if !capPrepared {
            capPrepared = true
            if LangUtil.same(src, target.rawValue) { capTranslate = false }
            else { capTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src, sampleText: speech), target: target.localeLanguage) }
        }
        var out = speech
        if capTranslate { out = (try? await translator.translate([speech]))?.first ?? speech }
        if target == .hi && capHinglish { out = await Hinglish.shared.convertAsync(out, english: LangUtil.same(src, "en") ? speech : nil) }
        let dur = max(2.2, Double(out.count) / max(8.0, target.charsPerSecond))
        engine.append([DubLine(id: nextCapID, start: t, end: t + dur, source: cleaned.displayText, text: out, pitch: nil, speakable: true)])
        nextCapID += 1
    }

    // MARK: - Source 2: On-Screen Vision OCR Pre-Scan (Hardsubs)

    private func runScreenOCRDub(
        gen: Int,
        ocrLang: OCRLanguageOption,
        model: String,
        hinglish: Bool
    ) async throws {
        activeSource = .screenOCR
        usingCaptions = true
        let cacheKey = "ocr-\(ocrLang.rawValue)"

        // 1. Instant hit if already dubbed & cached for this target language + OCR language
        if let cachedDub = DubCache.load(video: url, target: target, sourceKey: cacheKey) {
            sourceLanguage = cachedDub.language
            engine.setLines(cachedDub.lines)
            processedUntil = max(duration, cachedDub.lines.last?.end ?? 0) + 1
            finished = true
            status = ""
            return
        }

        // 2. Fast hit if Vision OCR cues are already cached in Application Support
        if let cachedOCR = OCRCache.load(url: url, ocrLanguage: ocrLang), !cachedOCR.cues.isEmpty {
            let subtitleCues = cachedOCR.cues.compactMap { cue -> SubtitleCue? in
                guard let cleaned = SubtitleTextCleaner.cleanSDH(cue.text), !cleaned.isEmpty else { return nil }
                return SubtitleCue(
                    start: cue.start,
                    end: cue.end,
                    text: cleaned.speechText,
                    displayText: cleaned.displayText,
                    speakable: !cleaned.isTagOnly
                )
            }
            if !subtitleCues.isEmpty {
                let sample = subtitleCues.first(where: { $0.speakable })?.text
                let src = cachedOCR.detectedLanguage ?? sample.map { LangUtil.infer(fromText: $0) } ?? "en"
                sourceLanguage = src
                let needTranslate: Bool
                if LangUtil.same(src, target.rawValue) {
                    needTranslate = false
                } else {
                    needTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src, sampleText: sample), target: target.localeLanguage)
                    if !needTranslate { warning = "इस भाषा का अनुवाद उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।" }
                }
                let srcIsEn = LangUtil.same(src, "en")
                var allLines: [DubLine] = []
                var idx = 0
                status = "स्क्रीन सबटाइटल से डब तैयार हो रहा है…"
                while idx < subtitleCues.count {
                    if Task.isCancelled || gen != pipelineGen { return }
                    let upper = min(subtitleCues.count, idx + (idx == 0 ? 12 : 40))
                    let slice = Array(subtitleCues[idx..<upper])
                    let built = await buildLinesFromCues(slice, baseID: idx, needTranslate: needTranslate, srcIsEnglish: srcIsEn, hinglish: hinglish)
                    guard !Task.isCancelled, gen == pipelineGen else { return }
                    engine.append(built)
                    allLines.append(contentsOf: built)
                    processedUntil = max(processedUntil, slice.last?.end ?? 0)
                    idx = upper
                    if !waiting { status = "" }
                }
                processedUntil = max(duration, processedUntil) + 1
                finished = true
                status = ""
                DubCache.save(video: url, target: target, sourceKey: cacheKey, language: src, lines: allLines)
                return
            }
        }

        // 3. Ahead-of-playback Vision OCR pre-scan (AVAssetImageGenerator, ~4.5 fps, zero tolerance)
        status = "स्क्रीन सबटाइटल पढ़ रहा हूँ…"
        let startScanT = initialStartOffset > 12.0 && initialStartOffset < max(0, duration - 5.0)
            ? max(0, initialStartOffset - 1.0)
            : 0.0
        await ocrAnchor.updatePlayhead(currentTime)

        ocrTranslationReady = false
        ocrNeedTranslate = false
        ocrDetectedSrcLang = (ocrLang == .auto) ? nil : ocrLang.rawValue
        ocrNextLineID = 0
        ocrAllBuiltLines = []
        ocrHinglish = hinglish
        let initialDetected = ocrDetectedSrcLang

        let result = await LocalAssetOCRScanner.scan(
            url: url,
            duration: duration,
            startTime: startScanT,
            ocrLanguage: ocrLang,
            detectedLanguage: initialDetected,
            anchor: ocrAnchor
        ) { [weak self] newCues, safeUntil, inferredLang in
            await self?.handleOCRProgress(gen: gen, newCues: newCues, safeUntil: safeUntil, inferredLang: inferredLang)
        }

        guard gen == pipelineGen, !Task.isCancelled else { return }
        finished = true
        processedUntil = max(duration, processedUntil) + 1
        status = ""
        if ocrAllBuiltLines.isEmpty {
            warning = "स्क्रीन पर सबटाइटल नहीं मिले — स्रोत बदलकर 'आवाज़ से (Whisper)' चुनें।"
        } else if result.completedFull {
            DubCache.save(video: url, target: target, sourceKey: cacheKey, language: ocrDetectedSrcLang ?? "en", lines: ocrAllBuiltLines)
        }
    }

    private func handleOCRProgress(gen: Int, newCues: [OCRCue], safeUntil: Double, inferredLang: String?) async {
        guard gen == pipelineGen, !Task.isCancelled else { return }
        if waiting {
            let clockNow = LocalDubSession.clock(max(0, safeUntil))
            let clockDur = duration > 0 ? " / \(LocalDubSession.clock(duration))" : ""
            status = "स्क्रीन सबटाइटल पढ़ रहा हूँ… \(clockNow)\(clockDur)"
        } else {
            status = ""
        }

        if !newCues.isEmpty {
            let cleanedCues = newCues.compactMap { cue -> SubtitleCue? in
                guard let cleaned = SubtitleTextCleaner.cleanSDH(cue.text), !cleaned.isEmpty else { return nil }
                return SubtitleCue(
                    start: cue.start,
                    end: cue.end,
                    text: cleaned.speechText,
                    displayText: cleaned.displayText,
                    speakable: !cleaned.isTagOnly
                )
            }
            if !cleanedCues.isEmpty {
                if ocrDetectedSrcLang == nil {
                    let sample = cleanedCues.first(where: { $0.speakable })?.text
                    ocrDetectedSrcLang = inferredLang ?? sample.map { LangUtil.infer(fromText: $0) } ?? "en"
                    sourceLanguage = ocrDetectedSrcLang
                }
                let srcLang = ocrDetectedSrcLang ?? "en"
                if !ocrTranslationReady {
                    let sample = cleanedCues.first(where: { $0.speakable })?.text
                    if LangUtil.same(srcLang, target.rawValue) {
                        ocrNeedTranslate = false
                    } else {
                        let canTr = await translator.prepare(
                            source: LangUtil.appleLanguage(fromWhisper: srcLang, sampleText: sample),
                            target: target.localeLanguage
                        )
                        ocrNeedTranslate = canTr
                        if !canTr {
                            warning = "इस भाषा का अनुवाद उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।"
                        }
                    }
                    ocrTranslationReady = true
                }

                guard gen == pipelineGen, !Task.isCancelled else { return }
                let baseID = ocrNextLineID
                ocrNextLineID += cleanedCues.count
                let built = await buildLinesFromCues(
                    cleanedCues,
                    baseID: baseID,
                    needTranslate: ocrNeedTranslate,
                    srcIsEnglish: LangUtil.same(srcLang, "en"),
                    hinglish: ocrHinglish
                )
                guard gen == pipelineGen, !Task.isCancelled else { return }
                if !built.isEmpty {
                    engine.append(built)
                    ocrAllBuiltLines.append(contentsOf: built)
                }
            }
        }

        if safeUntil > processedUntil {
            processedUntil = safeUntil
        }
    }

    // MARK: - Source 3: On-Device Whisper Speech Recognition

    private func runWhisperDub(gen: Int, model: String, hinglish: Bool, perChar: Bool) async throws {
        activeSource = .whisper
        let cacheKey = "whisper-\(model)"

        if let cached = DubCache.load(video: url, target: target, sourceKey: cacheKey) {
            if duration <= 0 { duration = cached.lines.last?.end ?? 0 }
            sourceLanguage = cached.language
            engine.setLines(cached.lines)
            processedUntil = max(duration, cached.lines.last?.end ?? 0) + 1
            finished = true
            status = ""
            return
        }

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
        guard gen == pipelineGen, !Task.isCancelled else { loader.cancel(); return }
        let sr = Double(AudioExtractor.sampleRate)
        duration = Double(samples.count) / sr
        let readyNow = await Transcriber.shared.isLoaded(model)
        if !modelReady && !readyNow {
            status = "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है… (पहली बार 1–2 मिनट)"
        }
        try await loader.value
        guard gen == pipelineGen, !Task.isCancelled else { return }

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
            if Task.isCancelled || gen != pipelineGen { return }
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
            guard gen == pipelineGen, !Task.isCancelled else { return }
            if language == nil && !result.segments.isEmpty {
                language = result.language
                sourceLanguage = result.language
                (translate, englishPivot) = await setUpTranslation(from: result.language)
                if englishPivot {
                    let again = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: true)
                    guard gen == pipelineGen, !Task.isCancelled else { return }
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
            DubCache.save(video: url, target: target, sourceKey: cacheKey, language: language ?? "", lines: all)
        }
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
            let batch = zip(texts, merged).map { ($0.0, sourceIsEnglish ? $0.1.text : nil) }
            texts = await Hinglish.shared.convertBatch(batch)
        }
        let sr = Double(AudioExtractor.sampleRate)
        let lines = merged.enumerated().map { i, s in
            DubLine(id: startID + i, start: s.start, end: s.end, source: s.text, text: texts[i],
                    pitch: perChar ? AudioExtractor.medianPitch(samples, from: Int(s.start * sr), to: Int(s.end * sr)) : nil,
                    speakable: true)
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

/// Finished dubs are kept per source key, so opening the same video again starts instantly
/// and switching subtitle sources never collides with another source's cache.
enum DubCache {
    struct File: Codable {
        var language: String
        var lines: [Line]
        struct Line: Codable {
            var start: Double
            var end: Double
            var source: String
            var text: String
            var pitch: Double?
            var speakable: Bool?
        }
    }

    private static func path(video: URL, target: DubLanguage, sourceKey: String) -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int) ?? 0
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("dubs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeKey = sourceKey.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "_", options: .regularExpression)
        let name = "\(video.lastPathComponent)-\(size)-\(target.rawValue)-\(safeKey)".replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(name + ".json")
    }

    static func load(video: URL, target: DubLanguage, sourceKey: String) -> (language: String, lines: [DubLine])? {
        guard let data = try? Data(contentsOf: path(video: video, target: target, sourceKey: sourceKey)),
              let f = try? JSONDecoder().decode(File.self, from: data), !f.lines.isEmpty else { return nil }
        let lines = f.lines.enumerated().map { i, l in
            DubLine(id: i, start: l.start, end: l.end, source: l.source, text: l.text, pitch: l.pitch, speakable: l.speakable ?? true)
        }
        return (f.language, lines)
    }

    static func save(video: URL, target: DubLanguage, sourceKey: String, language: String, lines: [DubLine]) {
        guard !lines.isEmpty else { return }
        let f = File(language: language, lines: lines.map {
            .init(start: $0.start, end: $0.end, source: $0.source, text: $0.text, pitch: $0.pitch, speakable: $0.speakable)
        })
        if let data = try? JSONEncoder().encode(f) {
            try? data.write(to: path(video: video, target: target, sourceKey: sourceKey))
        }
    }
}
