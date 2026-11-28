import AVFoundation
import Foundation
import SwiftUI

/// Dubs a video file: decode audio -> Whisper (on device) -> Apple Translation (on device)
/// -> Hinglish touch-up -> spoken by iOS voices in time with the video.
/// Works chunk by chunk, so playback starts after the first ~30 seconds are ready.
@MainActor
final class LocalDubSession: ObservableObject, DubPlayback {
    let url: URL
    let player: AVPlayer
    let engine = DubEngine()
    let translator = TranslatorBridge()

    @Published var status = ""
    @Published var warning: String?
    @Published var error: String?
    @Published var duration: Double = 0
    @Published var processedUntil: Double = 0
    @Published var finished = false
    @Published var waiting = true
    @Published var sourceLanguage: String?

    private var timeObserver: Any?
    private var work: Task<Void, Never>?
    private var userPaused = false
    private var currentRate: Float = 1
    private var fadeTimer: Timer?
    private var target: DubLanguage = .hi

    init(url: URL) {
        self.url = url
        self.player = AVPlayer(url: url)
        engine.playback = self
    }

    // MARK: lifecycle

    func start(state: AppState) {
        guard work == nil else { return }
        target = state.target
        if state.target == .hi && VaaniVoice.isAvailable { VaaniVoice.shared.warmUp() }
        engine.language = state.target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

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
        work?.cancel()
        work = nil
        engine.stop()
        translator.stop()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        fadeTimer?.invalidate()
    }

    // MARK: playback helpers

    private var isPlaying: Bool { player.timeControlStatus == .playing || player.rate > 0 }

    private func onTick(_ t: Double) {
        guard t.isFinite else { return }
        if !finished && t > processedUntil - 0.5 && isPlaying {
            player.pause()
            waiting = true
        }
        if waiting && (finished || processedUntil > t + 6) {
            waiting = false
            if !userPaused { player.playImmediately(atRate: currentRate) }
        }
        engine.tick(time: t, playing: isPlaying)
    }

    func userTogglePlay() {
        if isPlaying { player.pause(); userPaused = true } else { userPaused = false; player.playImmediately(atRate: currentRate) }
    }

    private var fadeFrom: Float = 1
    private var fadeTo: Float = 1
    private var fadeStep = 0

    func setOriginalLevel(_ level: Float) {
        fadeTimer?.invalidate()
        fadeFrom = player.volume
        fadeTo = level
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
        if isPlaying { player.rate = rate }
    }

    // MARK: pipeline

    private func pipeline(model: String, hinglish: Bool, perChar: Bool) async {
        do {
            // a finished dub of this video: no need to listen again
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

            // load the speech model while the audio is being decoded
            let modelReady = await Transcriber.shared.isLoaded(model)
            status = modelReady ? "वीडियो की आवाज़ निकाल रहा हूँ…" : "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है…"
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
            var pos = 0
            let chunk = Int(28 * sr)
            while pos < samples.count {
                if Task.isCancelled { return }
                var end = min(samples.count, pos + chunk)
                if end < samples.count {
                    let cut = AudioExtractor.quietCut(samples, near: end)
                    if cut > pos + Int(5 * sr) { end = cut }
                }
                status = "सुन रहा हूँ और अनुवाद कर रहा हूँ… \(Self.clock(Double(pos) / sr)) / \(Self.clock(duration))"
                let result = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: englishPivot)
                if language == nil && !result.segments.isEmpty {
                    language = result.language
                    sourceLanguage = result.language
                    (translate, englishPivot) = await setUpTranslation(from: result.language)
                    if englishPivot {
                        // redo this chunk with Whisper's built-in translation to English
                        let again = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: true)
                        all += try await makeLines(again.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                                   samples: samples, startID: all.count, translate: translate,
                                                   sourceIsEnglish: true, hinglish: hinglish, perChar: perChar)
                        pos = end
                        processedUntil = Double(end) / sr
                        continue
                    }
                }
                let srcIsEnglish = englishPivot || LangUtil.same(language, "en")
                all += try await makeLines(result.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                           samples: samples, startID: all.count, translate: translate,
                                           sourceIsEnglish: srcIsEnglish, hinglish: hinglish, perChar: perChar)
                pos = end
                processedUntil = Double(end) / sr
            }
            finished = true
            status = ""
            if all.isEmpty { warning = "इस वीडियो में बोली नहीं मिली।" }
            DubCache.save(video: url, target: target, model: model, language: language ?? "", lines: all)
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
            status = ""
            finished = true
        }
    }

    /// Returns (needs Apple translation, use Whisper→English first).
    private func setUpTranslation(from lang: String) async -> (Bool, Bool) {
        if LangUtil.same(lang, target.rawValue) { return (false, false) }
        if await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: lang), target: target.localeLanguage) {
            return (true, false)
        }
        // Apple can't translate this language directly: let Whisper turn it into English first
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

    /// Joins very short Whisper segments into speakable sentences (like the desktop buildChunks).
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

    static func clock(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = Int(t)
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
