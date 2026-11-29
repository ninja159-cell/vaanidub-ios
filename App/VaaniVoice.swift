import AVFoundation
import Foundation
import SherpaOnnx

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

    private let queue: DispatchQueue
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var failed = false

    init(name: String, dir: URL, dataDir: URL, model: URL) {
        self.name = name
        self.dir = dir
        self.dataDir = dataDir
        self.model = model
        self.queue = DispatchQueue(label: "voicepack.\(name)", qos: .userInitiated)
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
        case "kokoro": return [(KokoroHindi.hmOmega, "कोकोरो · हिंदी (आदमी, गहरी)"),
                               (KokoroHindi.hmPsi, "कोकोरो · हिंदी (आदमी, जवान)"),
                               (KokoroHindi.hfAlpha, "कोकोरो · हिंदी (औरत)"),
                               (KokoroHindi.hfBeta, "कोकोरो · हिंदी (औरत 2)")]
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
                    tokens: tokens, dataDir: self.dataDir.path, lengthScale: 1.0, dictDir: "", lexicon: lexicon, lang: "hi")
                return sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: 2, debug: 0)
            } else {
                // Prosody tuned so the narrator sounds like a man talking, not reading a story.
                let vits = sherpaOnnxOfflineTtsVitsModelConfig(
                    model: self.model.path, lexicon: "", tokens: tokens,
                    dataDir: self.dataDir.path, noiseScale: 0.70, noiseScaleW: 0.9, lengthScale: 0.94)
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
        _ = t.generate(text: "नमस्ते", sid: 0, speed: 1) // first test sentence, still guarded
        UserDefaults.standard.set(false, forKey: loadingKey)
        tts = t
        return t
    }

    /// Speaks `text` with speaker `sid`; `speed` > 1 is faster. Returns mono samples + rate.
    func synthesize(_ text: String, sid: Int, speed: Float) async -> (samples: [Float], sampleRate: Int)? {
        guard let res = await synthesizeWithMetrics(text, sid: sid, speed: speed, urgent: true) else { return nil }
        return (res.samples, res.sampleRate)
    }

    /// Synthesizes `text` and measures pure synthesis compute seconds (excluding model load) so
    /// DubEngine can estimate per-character synthesis cost (`secPerChar`) and prioritize urgent lines.
    func synthesizeWithMetrics(_ text: String, sid: Int, speed: Float, urgent: Bool = false) async -> (samples: [Float], sampleRate: Int, computeSeconds: Double)? {
        await withCheckedContinuation { cont in
            let qos: DispatchQoS = urgent ? .userInitiated : .utility
            queue.async(qos: qos) {
                guard let tts = self.engine() else { cont.resume(returning: nil); return }
                let t0 = CFAbsoluteTimeGetCurrent()
                let audio = tts.generate(text: text, sid: sid, speed: speed)
                let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - t0)
                let samples = audio.samples
                cont.resume(returning: samples.isEmpty ? nil : (samples, Int(audio.sampleRate), elapsed))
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

    static var usablePacks: [VoicePack] { packs.filter(\.usable) }
    static var hasHindiVoices: Bool { !usablePacks.isEmpty }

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

    static func warmUp(_ id: String?) {
        (resolve(id) ?? defaultNarrator)?.0.warmUp()
    }
}

/// Plays synthesized audio through one AVAudioEngine.
@MainActor
final class PCMPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private(set) var isPlaying = false
    private(set) var isPaused = false
    private var generation = 0

    func prepare(sampleRate: Int) {
        guard sampleRate > 0,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false) else { return }
        if format == nil || format!.sampleRate != fmt.sampleRate {
            if engine.isRunning { engine.stop() }
            if format != nil { engine.disconnectNodeOutput(node) } else { engine.attach(node) }
            engine.connect(node, to: engine.mainMixerNode, format: fmt)
            format = fmt
        }
        if !engine.isRunning {
            try? engine.start()
        }
    }

    func play(_ samples: [Float], sampleRate: Int, done: @escaping @MainActor () -> Void) {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { done(); return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        prepare(sampleRate: sampleRate)
        do { if !engine.isRunning { try engine.start() } } catch { done(); return }
        generation += 1
        let gen = generation
        // Ensure no stale buffer remains queued from before a seek or rapid source switch.
        node.stop()
        isPlaying = true
        isPaused = false
        node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.isPlaying = false
                done()
            }
        }
        node.play()
    }

    func pause() { if isPlaying && !isPaused { node.pause(); isPaused = true } }
    func resume() { if isPlaying && isPaused { node.play(); isPaused = false } }

    func stop() {
        generation += 1
        node.stop()
        isPlaying = false
        isPaused = false
    }

    func shutdown() {
        stop()
        if engine.isRunning { engine.stop() }
    }
}
