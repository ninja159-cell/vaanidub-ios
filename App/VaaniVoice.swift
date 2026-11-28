import AVFoundation
import Foundation
import SherpaOnnx

/// VaaniDub's own Hindi voices (the 5-speaker Piper model trained for the desktop app), run on
/// the phone with sherpa-onnx. The model files are NOT part of the public build: they are added
/// to the app (folder "vaani") on the owner's computer before installing, or copied into the
/// app's Documents/vaani folder. Without them the app uses the iPhone voices.
final class VaaniVoice: @unchecked Sendable {
    static let shared = VaaniVoice()

    struct Speaker: Identifiable, Hashable { let id: Int; let name: String }

    static let speakers: [Speaker] = [
        Speaker(id: 0, name: "कहानीकार (आदमी)"),
        Speaker(id: 1, name: "गंभीर आदमी"),
        Speaker(id: 2, name: "जवान आदमी"),
        Speaker(id: 3, name: "औरत"),
        Speaker(id: 4, name: "लड़की"),
    ]

    /// Voice ids used in settings: "vaani:0" … "vaani:4".
    static func voiceID(_ sid: Int) -> String { "vaani:\(sid)" }
    static func sid(from voiceID: String?) -> Int? {
        guard let v = voiceID, v.hasPrefix("vaani:") else { return nil }
        return Int(v.dropFirst(6))
    }

    private let queue = DispatchQueue(label: "vaani.tts", qos: .userInitiated)
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var failed = false
    // keep the C strings' Swift owners alive for as long as the engine exists
    private var keep: [String] = []

    /// The folder holding the model (*.onnx + tokens.txt + espeak-ng-data), if any.
    static var folder: URL? {
        var candidates: [URL] = []
        if let b = Bundle.main.url(forResource: "vaani", withExtension: nil) { candidates.append(b) }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        candidates.append(docs.appendingPathComponent("vaani", isDirectory: true))
        return candidates.first { dir in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("tokens.txt").path) &&
                FileManager.default.fileExists(atPath: dir.appendingPathComponent("espeak-ng-data").path) &&
                modelFile(in: dir) != nil
        }
    }

    /// Available = the model is installed and it did not crash the app the last time it loaded.
    static var isAvailable: Bool { folder != nil && !crashedBefore }

    // If the app dies while the native engine is loading, the flag stays set and the next launch
    // falls back to the iPhone voices instead of crashing again.
    private static let loadingKey = "vaani.loading"
    static var crashedBefore: Bool { UserDefaults.standard.bool(forKey: loadingKey) }
    static func resetCrashFlag() { UserDefaults.standard.set(false, forKey: loadingKey) }

    private static func modelFile(in dir: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension.lowercased() == "onnx" }
    }

    /// Loads the model once (≈0.5 s). Safe to call repeatedly.
    func warmUp() {
        queue.async { _ = self.engine() }
    }

    private func engine() -> SherpaOnnxOfflineTtsWrapper? {
        if let tts { return tts }
        if failed { return nil }
        guard !Self.crashedBefore, let dir = Self.folder, let model = Self.modelFile(in: dir) else { failed = true; return nil }
        let modelPath = model.path
        let tokens = dir.appendingPathComponent("tokens.txt").path
        let data = dir.appendingPathComponent("espeak-ng-data").path
        keep = [modelPath, tokens, data]
        let vits = sherpaOnnxOfflineTtsVitsModelConfig(model: modelPath, lexicon: "", tokens: tokens, dataDir: data,
                                                       noiseScale: 0.667, noiseScaleW: 0.8, lengthScale: 1.0)
        let modelConfig = sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: 2, debug: 0)
        var config = sherpaOnnxOfflineTtsConfig(model: modelConfig)
        UserDefaults.standard.set(true, forKey: Self.loadingKey)
        UserDefaults.standard.synchronize()
        let t = SherpaOnnxOfflineTtsWrapper(config: &config)
        if t.tts == nil { failed = true; UserDefaults.standard.set(false, forKey: Self.loadingKey); return nil }
        // a first test sentence: if this crashes, the flag stays set too
        _ = t.generate(text: "नमस्ते", sid: 0, speed: 1)
        UserDefaults.standard.set(false, forKey: Self.loadingKey)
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

/// Plays synthesized audio (Vaani voices) through one AVAudioEngine.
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
