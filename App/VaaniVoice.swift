import AVFoundation
import Foundation
import os
import SherpaOnnx
import UIKit

/// Speaker ids (sid) of the Hindi voices inside sherpa-onnx kokoro-multi-lang-v1_0's voices.bin.
/// From the model's own metadata (speaker2id): hf_alpha->31, hf_beta->32, hm_omega->33, hm_psi->34.
enum KokoroHindi {
    static let hfAlpha = 31
    static let hfBeta = 32
    static let hmOmega = 33
    static let hmPsi = 34
}

/// Offline Piper/VITS voices run on the phone with sherpa-onnx ("voice packs").
/// Packs are NOT part of the public build: they are added on the owner's computer before
/// installing (folder `voices/<pack>/` inside the app, espeak data in `voices/espeak-ng-data`),
/// or copied into Documents/voices. Without packs the app uses the iPhone voices.
///
/// Known packs: rohan, pratham (real recorded Hindi men), vaani (VaaniDub's own 5 voices).
final class VoicePack: @unchecked Sendable {
    struct Speaker: Identifiable, Hashable {
        let id: String      // voice id used in settings, e.g. "pack:rohan:0"
        let sid: Int
        let name: String
    }

    let name: String
    let dir: URL
    let dataDir: URL
    let model: URL
    let speakers: [Speaker]
    /// Language of the pack's own voice: "en" for English Piper packs ("en-…"), "multi" for
    /// Kokoro (Hindi + English speakers, any of them can read either language), else "hi".
    /// Every pack can read Hindi and English text (tested), so the dub language and the voice
    /// are chosen separately.
    let language: String

    private let queue: DispatchQueue
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var failed = false
    /// Kokoro reads text by language: the engine is rebuilt when the dub language changes.
    private var engineLang = ""
    private var wantLang = "hi"

    init(name: String, dir: URL, dataDir: URL, model: URL) {
        self.name = name
        self.dir = dir
        self.dataDir = dataDir
        self.model = model
        self.queue = DispatchQueue(label: "voicepack.\(name)", qos: .userInitiated)
        self.language = name.hasPrefix("en-") ? "en" : (name == "kokoro" ? "multi" : "hi")
        self.speakers = VoicePack.speakerList(for: name).map {
            Speaker(id: "pack:\(name):\($0.sid)", sid: $0.sid, name: $0.name)
        }
    }

    /// True for the Kokoro pack (it ships a voices.bin of speaker embeddings); false for Piper/VITS.
    var isKokoro: Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("voices.bin").path) }

    static func speakerList(for pack: String) -> [(sid: Int, name: String)] {
        switch pack {
        case "vaani": return [(0, "वाणी · कहानीकार (आदमी)"), (1, "वाणी · गंभीर आदमी"), (2, "वाणी · जवान आदमी"), (3, "वाणी · औरत"), (4, "वाणी · लड़की")]
        case "rohan": return [(0, "रोहन · असली आदमी की आवाज़")]
        case "pratham": return [(0, "प्रथम · असली आदमी की आवाज़")]
        // Kokoro multi-lang v1.0 Hindi speakers, by their sid in the model's voices.bin.
        // Kokoro (Apache-2.0): Hindi speakers + the English ones VaaniDub for Windows uses
        // (af_heart 3, am_michael 16, bf_emma 21). Any of them reads Hindi or English.
        case "kokoro": return [(KokoroHindi.hmOmega, "कोकोरो · हिंदी (आदमी, गहरी)"),
                               (KokoroHindi.hmPsi, "कोकोरो · हिंदी (आदमी, जवान)"),
                               (KokoroHindi.hfAlpha, "कोकोरो · हिंदी (औरत)"),
                               (KokoroHindi.hfBeta, "कोकोरो · हिंदी (औरत 2)"),
                               (3, "हार्ट · अंग्रेज़ी आवाज़ (अमेरिकी औरत)"),
                               (16, "माइकल · अंग्रेज़ी आवाज़ (अमेरिकी आदमी)"),
                               (21, "एम्मा · अंग्रेज़ी आवाज़ (ब्रिटिश औरत)")]
        // Piper English voices with open licences (Joe: CC0, Alba: CC BY 4.0)
        case "en-joe": return [(0, "जो · अंग्रेज़ी आवाज़ (अमेरिकी आदमी)")]
        case "en-alba": return [(0, "एल्बा · अंग्रेज़ी आवाज़ (ब्रिटिश औरत)")]
        default: return [(0, pack)]
        }
    }

    // If the app dies while this pack's native engine loads, the flag stays set and the next
    // launch skips the pack instead of crashing again.
    private var loadingKey: String { "voicepack.loading.\(name)" }
    var crashedBefore: Bool { UserDefaults.standard.bool(forKey: loadingKey) }
    func resetCrashFlag() { UserDefaults.standard.set(false, forKey: loadingKey); failed = false }
    var usable: Bool { !crashedBefore && !failed }

    func warmUp() { queue.async { _ = self.engine() } }

    private func engine() -> SherpaOnnxOfflineTtsWrapper? {
        if isKokoro, tts != nil, engineLang != wantLang { tts = nil }   // language changed: rebuild
        if let tts { return tts }
        if failed || crashedBefore { return nil }
        let tokens = dir.appendingPathComponent("tokens.txt").path
        // Built in a closure so the sherpa C-struct type is inferred (its Swift type name isn't
        // directly referenceable). Kokoro packs (voices.bin present) use the Kokoro config;
        // everything else uses Piper/VITS.
        let modelConfig = {
            if self.isKokoro {
                let lex = self.dir.appendingPathComponent("lexicon-us-en.txt")
                let lexicon = FileManager.default.fileExists(atPath: lex.path) ? lex.path : ""
                let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                    model: self.model.path, voices: self.dir.appendingPathComponent("voices.bin").path,
                    tokens: tokens, dataDir: self.dataDir.path, lengthScale: 1.0, dictDir: "", lexicon: lexicon,
                    lang: self.wantLang == "en" ? "en-us" : "hi")
                return sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: 2, debug: 0)
            } else {
                // Lower noise than Piper's default = steadier, clearer words (less mumbling/skipping);
                // natural length (speed-ups are decided per line by DubEngine, max 15 %).
                let vits = sherpaOnnxOfflineTtsVitsModelConfig(
                    model: self.model.path, lexicon: "", tokens: tokens,
                    dataDir: self.dataDir.path, noiseScale: 0.6, noiseScaleW: 0.75, lengthScale: 1.0)
                return sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: 2, debug: 0)
            }
        }()
        var config = sherpaOnnxOfflineTtsConfig(model: modelConfig)
        UserDefaults.standard.set(true, forKey: loadingKey)
        UserDefaults.standard.synchronize()
        let t = SherpaOnnxOfflineTtsWrapper(config: &config)
        guard t.tts != nil else {
            failed = true
            UserDefaults.standard.set(false, forKey: loadingKey)
            return nil
        }
        _ = t.generate(text: wantLang == "en" ? "Hello" : "नमस्ते", sid: 0, speed: 1) // first test sentence, still guarded
        UserDefaults.standard.set(false, forKey: loadingKey)
        engineLang = wantLang
        tts = t
        return t
    }

    /// Speaks `text` with speaker `sid`; `speed` > 1 is faster. Returns mono samples + rate.
    func synthesize(_ text: String, sid: Int, speed: Float, lang: String = "hi") async -> (samples: [Float], sampleRate: Int)? {
        guard let res = await synthesizeWithMetrics(text, sid: sid, speed: speed, urgent: true, lang: lang) else { return nil }
        return (res.samples, res.sampleRate)
    }

    /// Synthesizes `text` and measures pure synthesis compute seconds (excluding model load) so
    /// DubEngine can estimate per-character synthesis cost (`secPerChar`) and prioritize urgent lines.
    func synthesizeWithMetrics(_ text: String, sid: Int, speed: Float, urgent: Bool = false, lang: String = "hi") async -> (samples: [Float], sampleRate: Int, computeSeconds: Double)? {
        await withCheckedContinuation { cont in
            let qos: DispatchQoS = urgent ? .userInitiated : .utility
            queue.async(qos: qos) {
                self.wantLang = (lang == "en") ? "en" : "hi"
                guard let tts = self.engine() else { cont.resume(returning: nil); return }
                let t0 = CFAbsoluteTimeGetCurrent()
                var said = text
                if HindiTTSText.hasDevanagari(text) {
                    let c = HindiTTSText.clean(text)
                    if !c.isEmpty { said = c }
                }
                var samples: [Float] = []
                var rate = 22050
                if self.isKokoro {
                    let audio = tts.generate(text: said, sid: sid, speed: speed)
                    samples = audio.samples
                    rate = Int(audio.sampleRate)
                } else {
                    // Piper/VITS: say the line clause by clause (as VaaniDub for Windows does) —
                    // long sentences make VITS skip or garble words.
                    for part in HindiTTSText.clauses(said) {
                        let audio = tts.generate(text: part.text, sid: sid, speed: speed)
                        rate = Int(audio.sampleRate)
                        let piece = DubEngine.trimSilence(audio.samples, sampleRate: rate)
                        if piece.isEmpty { continue }
                        samples.append(contentsOf: piece)
                        if part.pause > 0 {
                            samples.append(contentsOf: [Float](repeating: 0, count: Int(Double(rate) * part.pause)))
                        }
                    }
                }
                let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - t0)
                cont.resume(returning: samples.isEmpty ? nil : (samples, rate, elapsed))
            }
        }
    }
}

enum VoiceLibrary {
    /// Preferred order for the Hindi storyteller: real recorded men first.
    static let narratorOrder = ["rohan", "pratham", "vaani"]

    static let packs: [VoicePack] = discover()

    private static func discover() -> [VoicePack] {
        let fm = FileManager.default
        var roots: [URL] = []
        if let b = Bundle.main.url(forResource: "voices", withExtension: nil) { roots.append(b) }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        roots.append(docs.appendingPathComponent("voices", isDirectory: true))
        var out: [VoicePack] = []
        for root in roots {
            let shared = root.appendingPathComponent("espeak-ng-data")
            let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for dir in dirs where dir.lastPathComponent != "espeak-ng-data" && !dir.lastPathComponent.hasPrefix(".") {
                guard fm.fileExists(atPath: dir.appendingPathComponent("tokens.txt").path) else { continue }
                // Pick the single .onnx in the pack folder (e.g. model.int8.onnx or hi_IN-rohan-medium.int8.onnx),
                // ignoring any hidden / macOS AppleDouble files.
                let items = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                guard let model = items.first(where: { $0.pathExtension.lowercased() == "onnx" && !$0.lastPathComponent.hasPrefix("._") }) else { continue }
                let own = dir.appendingPathComponent("espeak-ng-data")
                let data = fm.fileExists(atPath: own.path) ? own : shared
                guard fm.fileExists(atPath: data.path) else { continue }
                let name = dir.lastPathComponent.lowercased()
                if out.contains(where: { $0.name == name }) { continue }
                out.append(VoicePack(name: name, dir: dir, dataDir: data, model: model))

            }
        }
        return out.sorted {
            (narratorOrder.firstIndex(of: $0.name) ?? 99) < (narratorOrder.firstIndex(of: $1.name) ?? 99)
        }
    }

    static func pack(_ name: String) -> VoicePack? { packs.first { $0.name == name && $0.usable } }

    /// Packs with a Hindi voice (Hindi Piper packs + Kokoro).
    static var usablePacks: [VoicePack] { packs.filter { $0.usable && $0.language != "en" } }
    static var hasHindiVoices: Bool { !usablePacks.isEmpty }

    /// Every offline voice (Hindi and English) — any of them can speak a Hindi or English dub.
    static var allUsablePacks: [VoicePack] {
        let order = ["rohan", "pratham", "vaani", "kokoro", "en-joe", "en-alba"]
        return packs.filter(\.usable).sorted { (order.firstIndex(of: $0.name) ?? 99) < (order.firstIndex(of: $1.name) ?? 99) }
    }

    /// Packs whose own voice is in `lang` (for "automatic" choices and voice lists).
    static func usablePacks(for lang: DubLanguage) -> [VoicePack] {
        switch lang {
        case .hi: return usablePacks
        case .en: return ["kokoro", "en-joe", "en-alba"].compactMap { pack($0) }
        default: return []
        }
    }
    /// True when offline voices can speak `lang` (Hindi and English).
    static func hasVoices(for lang: DubLanguage) -> Bool { (lang == .hi || lang == .en) && !allUsablePacks.isEmpty }

    /// The automatic offline voice for `lang` (a voice of that language).
    static func defaultVoice(for lang: DubLanguage) -> (VoicePack, Int)? {
        switch lang {
        case .hi: return defaultNarrator
        case .en:
            if let k = pack("kokoro") { return (k, 3) }
            if let p = pack("en-joe") { return (p, 0) }
            if let p = pack("en-alba") { return (p, 0) }
            return nil
        default: return nil
        }
    }

    /// Per-character choice for any language with packs.
    static func forPitch(_ f0: Double, lang: DubLanguage) -> (VoicePack, Int)? {
        if lang == .hi { return forPitch(f0) }
        guard lang == .en else { return nil }
        let male = f0 < 165
        if let k = pack("kokoro") { return (k, male ? 16 : (f0 < 260 ? 3 : 21)) }
        if male, let p = pack("en-joe") { return (p, 0) }
        if !male, let p = pack("en-alba") { return (p, 0) }
        return defaultVoice(for: .en)
    }

    /// "pack:rohan:0" (or the older "vaani:3") -> (pack, sid)
    static func resolve(_ id: String?) -> (VoicePack, Int)? {
        guard let id else { return nil }
        if id.hasPrefix("vaani:"), let sid = Int(id.dropFirst(6)), let p = pack("vaani") { return (p, sid) }
        let parts = id.split(separator: ":")
        guard parts.count == 3, parts[0] == "pack", let sid = Int(parts[2]), let p = pack(String(parts[1])) else { return nil }
        return (p, sid)
    }

    /// The default Hindi storyteller: a real recorded man when available.
    static var defaultNarrator: (VoicePack, Int)? {
        for n in narratorOrder { if let p = pack(n) { return (p, p.speakers.first?.sid ?? 0) } }
        return usablePacks.first.map { ($0, $0.speakers.first?.sid ?? 0) }
    }

    /// Per-character choice by pitch class (deep man, young man, woman, girl).
    static func forPitch(_ f0: Double) -> (VoicePack, Int)? {
        switch f0 {
        case ..<110:
            if let p = pack("rohan") { return (p, 0) }
            if let p = pack("vaani") { return (p, 1) }
            if let p = pack("pratham") { return (p, 0) }
        case ..<165:
            if let p = pack("pratham") { return (p, 0) }
            if let p = pack("vaani") { return (p, 2) }
            if let p = pack("rohan") { return (p, 0) }
        case ..<260:
            if let p = pack("vaani") { return (p, 3) }
        default:
            if let p = pack("vaani") { return (p, 4) }
        }
        return nil
    }


    static func warmUp(_ id: String?, for lang: DubLanguage = .hi) {
        // a chosen iPhone voice: nothing to load
        if let id, !id.isEmpty, resolve(id) == nil { return }
        (resolve(id) ?? defaultVoice(for: lang))?.0.warmUp()
    }
}

/// Plays synthesized audio through one AVAudioEngine with automatic recovery across
/// interruptions (calls/Siri), route changes (Bluetooth/headphones), engine configuration
/// changes (fullscreen/rotation), and app foreground transitions.
@MainActor
final class PCMPlayer {
    private static let logger = Logger(subsystem: "com.vaanidub.app", category: "PCMPlayer")

    private var engine = AVAudioEngine()
    private var node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var nodeAttached = false
    private var needsRebuild = false
    private var interrupted = false
    private var lastSampleRate: Int = 22050
    private(set) var isPlaying = false
    private(set) var isPaused = false
    private(set) var lastBufferScheduledAt: Double = 0
    private var generation = 0
    private var watchdogTask: Task<Void, Never>?
    // The line being played, so it can be resumed (not lost) after the audio system hiccups —
    // e.g. WebKit re-configuring the shared audio session when the YouTube video is muted.
    private var curSamples: [Float] = []
    private var curRate: Int = 22050
    private var curOffset: Int = 0               // sample index the scheduled buffer starts at
    private var curDone: (@MainActor () -> Void)?
    private var curResumes = 0
    private var monitorTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// Fired after interruption end, route change, engine config change, or foreground resume.
    var onRecovered: (() -> Void)?

    init() {
        installObservers()
    }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func installObservers() {
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeVal = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optVal = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleInterruption(typeRaw: typeVal, optionsRaw: optVal)
            }
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonVal = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleRouteChange(reasonRaw: reasonVal)
            }
        })

        observers.append(nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let objID = (note.object as AnyObject?).map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if objID == nil || objID == ObjectIdentifier(self.engine) {
                    self.handleEngineConfigurationChange()
                }
            }
        })

        observers.append(nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppForegrounded()
            }
        })
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            interrupted = true
            Self.logger.info("AVAudioSession interruption began")
            if isPlaying && !isPaused {
                node.pause()
            }
        case .ended:
            interrupted = false
            Self.logger.info("AVAudioSession interruption ended — recovering engine")
            needsRebuild = true
            recoverEngine(notify: true)
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange, .override, .wakeFromSleep, .routeConfigurationChange:
            Self.logger.info("AVAudioSession route change (\(reason.rawValue)) — verifying engine")
            needsRebuild = true
            recoverEngine(notify: true)
        default:
            break
        }
    }

    private func handleEngineConfigurationChange() {
        Self.logger.info("AVAudioEngineConfigurationChange — rebuilding player graph")
        needsRebuild = true
        recoverEngine(notify: true)
    }

    private func handleAppForegrounded() {
        if !engine.isRunning && (format != nil || isPlaying) {
            Self.logger.info("App became active with stopped AVAudioEngine — recovering")
            recoverEngine(notify: true)
        }
    }

    /// Forces a clean AVAudioSession activation + AVAudioEngine rebuild/restart.
    func forceRecover() {
        interrupted = false
        needsRebuild = true
        recoverEngine(notify: true)
    }

    private func recoverEngine(notify: Bool) {
        try? AVAudioSessionHelper.activate()
        let rate = lastSampleRate > 0 ? lastSampleRate : 22050
        let wasPlaying = isPlaying
        let wasPaused = isPaused
        let playedTo = wasPlaying ? currentSamplePosition() : 0
        if wasPlaying {
            generation += 1
            watchdogTask?.cancel()
            watchdogTask = nil
        }
        rebuildGraph(sampleRate: rate)
        if wasPlaying, curDone != nil, playedTo < curSamples.count - curRate / 20, curResumes < 4 {
            // carry on from where the voice was cut off instead of dropping the rest of the line
            curResumes += 1
            Self.logger.info("Resuming dub line after audio reconfiguration at sample \(playedTo)")
            scheduleCurrent(from: playedTo)
            if wasPaused { node.pause(); isPaused = true }
        } else if wasPlaying {
            isPlaying = false
            isPaused = false
            finishCurrent()
        }
        if notify {
            onRecovered?()
        }
    }

    private func rebuildGraph(sampleRate: Int) {
        guard sampleRate > 0,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false) else { return }
        lastSampleRate = sampleRate
        if engine.isRunning { engine.stop() }
        node.stop()
        engine.reset()
        // Recreate engine+node cleanly if previous graph got invalidated by an AVKit/route config change
        if needsRebuild {
            engine = AVAudioEngine()
            node = AVAudioPlayerNode()
            nodeAttached = false
            needsRebuild = false
        }
        if !nodeAttached || !engine.attachedNodes.contains(node) {
            engine.attach(node)
            nodeAttached = true
        } else {
            engine.disconnectNodeOutput(node)
        }
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        format = fmt
        engine.prepare()
        do {
            try engine.start()
        } catch {
            try? AVAudioSessionHelper.activate()
            try? engine.start()
        }
    }

    func prepare(sampleRate: Int) {
        guard sampleRate > 0 else { return }
        lastSampleRate = sampleRate
        if needsRebuild || format == nil || format!.sampleRate != Double(sampleRate) || !engine.attachedNodes.contains(node) {
            try? AVAudioSessionHelper.activate()
            rebuildGraph(sampleRate: sampleRate)
            return
        }
        if !engine.isRunning {
            try? AVAudioSessionHelper.activate()
            engine.prepare()
            if (try? engine.start()) == nil {
                needsRebuild = true
                rebuildGraph(sampleRate: sampleRate)
            }
        }
    }

    @discardableResult
    func play(_ samples: [Float], sampleRate: Int, done: @escaping @MainActor () -> Void) -> Bool {
        guard !samples.isEmpty, sampleRate > 0 else {
            done()
            return false
        }
        try? AVAudioSessionHelper.activate()
        prepare(sampleRate: sampleRate)
        if !engine.isRunning {
            needsRebuild = true
            rebuildGraph(sampleRate: sampleRate)
        }
        guard engine.isRunning else {
            Self.logger.error("AVAudioEngine failed to start after rebuild")
            done()
            return false
        }
        curSamples = samples
        curRate = sampleRate
        curDone = done
        curResumes = 0
        return scheduleCurrent(from: 0)
    }

    /// Where the voice is now, as an index into the current line's samples.
    private func currentSamplePosition() -> Int {
        guard let nodeTime = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nodeTime) else { return curOffset }
        let played = Int(Double(pt.sampleTime) * Double(curRate) / max(1, pt.sampleRate))
        return min(curSamples.count, curOffset + max(0, played))
    }

    private func finishCurrent() {
        let d = curDone
        curDone = nil
        curSamples = []
        monitorTask?.cancel()
        monitorTask = nil
        d?()
    }

    @discardableResult
    private func scheduleCurrent(from offset: Int) -> Bool {
        let sampleRate = curRate
        let count = curSamples.count - offset
        guard count > 0,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)) else {
            isPlaying = false
            finishCurrent()
            return false
        }
        buf.frameLength = AVAudioFrameCount(count)
        curSamples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                buf.floatChannelData![0].update(from: base + offset, count: count)
            }
        }
        if format?.sampleRate != Double(sampleRate) { rebuildGraph(sampleRate: sampleRate) }

        generation += 1
        let gen = generation
        watchdogTask?.cancel()
        watchdogTask = nil

        // Ensure no stale buffer remains queued from before a seek or rapid source switch.
        node.stop()
        curOffset = offset
        isPlaying = true
        isPaused = false
        lastBufferScheduledAt = CFAbsoluteTimeGetCurrent()

        let expectedDuration = Double(count) / Double(sampleRate)
        node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.watchdogTask?.cancel()
                self.watchdogTask = nil
                self.isPlaying = false
                self.isPaused = false
                self.finishCurrent()
            }
        }
        node.play()

        // Stall watchdog: if AVAudioEngine stops silently and never invokes completionCallback, recover automatically.
        let timeoutNs = UInt64(max(3.0, expectedDuration + 2.5) * 1_000_000_000)
        watchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNs)
            guard let self, !Task.isCancelled, gen == self.generation, self.isPlaying, !self.isPaused else { return }
            Self.logger.warning("PCMPlayer buffer completion timed out after \(expectedDuration, format: .fixed(precision: 1))s — recovering engine")
            self.isPlaying = false
            self.needsRebuild = true
            self.rebuildGraph(sampleRate: sampleRate)
            self.finishCurrent()
        }
        startMonitor(gen: gen)
        return true
    }

    /// Silent-output guard: while a line is playing, the player's clock must move. If it stands
    /// still (engine stopped or audio session taken away), restart the audio and resume the line.
    private func startMonitor(gen: Int) {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            var lastPos = -1
            var stuckSince: Double = 0
            try? await Task.sleep(nanoseconds: 350_000_000)
            while let self, !Task.isCancelled, gen == self.generation, self.isPlaying {
                if self.isPaused || self.interrupted {
                    stuckSince = 0
                } else {
                    let pos = self.currentSamplePosition()
                    let now = CFAbsoluteTimeGetCurrent()
                    if !self.engine.isRunning || pos == lastPos {
                        if stuckSince == 0 { stuckSince = now }
                        if now - stuckSince > 0.7 {
                            Self.logger.warning("PCMPlayer output stalled — restarting audio and resuming the line")
                            self.needsRebuild = true
                            self.recoverEngine(notify: false)
                            return
                        }
                    } else {
                        stuckSince = 0
                    }
                    lastPos = pos
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    func pause() {
        if isPlaying && !isPaused {
            node.pause()
            isPaused = true
        }
    }

    func resume() {
        if isPlaying && isPaused {
            if !engine.isRunning {
                try? AVAudioSessionHelper.activate()
                try? engine.start()
            }
            node.play()
            isPaused = false
        }
    }

    func stop() {
        generation += 1
        watchdogTask?.cancel()
        watchdogTask = nil
        monitorTask?.cancel()
        monitorTask = nil
        curDone = nil
        curSamples = []
        if nodeAttached && engine.attachedNodes.contains(node) {
            node.stop()
        }
        isPlaying = false
        isPaused = false
    }

    func shutdown() {
        stop()
        if engine.isRunning { engine.stop() }
        onRecovered = nil
    }
}
