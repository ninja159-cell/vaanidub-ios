import AVFoundation
import Foundation
import SherpaOnnx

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
        self.speakers = VoicePack.speakerNames(for: name).enumerated().map {
            Speaker(id: "pack:\(name):\($0.offset)", sid: $0.offset, name: $0.element)
        }
    }

    static func speakerNames(for pack: String) -> [String] {
        switch pack {
        case "vaani": return ["वाणी · कहानीकार (आदमी)", "वाणी · गंभीर आदमी", "वाणी · जवान आदमी", "वाणी · औरत", "वाणी · लड़की"]
        case "rohan": return ["रोहन · असली आदमी की आवाज़"]
        case "pratham": return ["प्रथम · असली आदमी की आवाज़"]
        default: return ["\(pack)"]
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
        // Prosody tuned so the narrator sounds like a man talking to you, not reading a story aloud:
        // a slightly quicker base pace (lengthScale 0.96) and more rhythm variation between words
        // (noiseScaleW 0.9) break the even, sing-song cadence that reads as "storytelling". Hindi
        // manhwa/anime recap narration on YouTube is short, casual and conversational, which is the
        // feel this aims for.
        let vits = sherpaOnnxOfflineTtsVitsModelConfig(
            model: model.path, lexicon: "", tokens: dir.appendingPathComponent("tokens.txt").path,
            dataDir: dataDir.path, noiseScale: 0.667, noiseScaleW: 0.9, lengthScale: 0.96)
        let modelConfig = sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: 2, debug: 0)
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
        await withCheckedContinuation { cont in
            queue.async {
                guard let tts = self.engine() else { cont.resume(returning: nil); return }
                let audio = tts.generate(text: text, sid: sid, speed: speed)
                let samples = audio.samples
                cont.resume(returning: samples.isEmpty ? nil : (samples, Int(audio.sampleRate)))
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
            let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for dir in dirs where dir.lastPathComponent != "espeak-ng-data" {
                guard fm.fileExists(atPath: dir.appendingPathComponent("tokens.txt").path) else { continue }
                let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                guard let model = items.first(where: { $0.pathExtension.lowercased() == "onnx" }) else { continue }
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
        for n in narratorOrder { if let p = pack(n) { return (p, 0) } }
        return usablePacks.first.map { ($0, 0) }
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

    func play(_ samples: [Float], sampleRate: Int, done: @escaping @MainActor () -> Void) {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { done(); return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        if format == nil || format!.sampleRate != fmt.sampleRate {
            if engine.isRunning { engine.stop() }
            if format != nil { engine.disconnectNodeOutput(node) } else { engine.attach(node) }
            engine.connect(node, to: engine.mainMixerNode, format: fmt)
            format = fmt
        }
        do { if !engine.isRunning { try engine.start() } } catch { done(); return }
        generation += 1
        let gen = generation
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
}
