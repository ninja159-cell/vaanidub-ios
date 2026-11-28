import Foundation
import WhisperKit

struct HeardSegment: Sendable {
    var start: Double
    var end: Double
    var text: String
}

/// On-device speech recognition with Whisper (WhisperKit / Core ML). The model is downloaded
/// once from Hugging Face on first use and then works offline.
actor Transcriber {
    static let shared = Transcriber()

    private var kit: WhisperKit?
    private var loadedModel: String?

    /// Where models are kept (survives app updates; not backed up to iCloud).
    static var downloadBase: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whisperkit", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var u = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
        return base
    }

    /// Folder of an already downloaded model, if any.
    static func downloadedFolder(_ model: String) -> String? {
        guard let path = UserDefaults.standard.string(forKey: "modelFolder." + model) else { return nil }
        let items = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return items.contains(where: { $0.hasSuffix(".mlmodelc") }) ? path : nil
    }

    func isLoaded(_ model: String) -> Bool { kit != nil && loadedModel == model }

    /// Downloads (first time only, with progress 0…1) and loads the model. Loading an already
    /// loaded model returns at once, so the app can warm it up at launch.
    private var loading: (model: String, task: Task<Void, Error>)?

    func load(model: String, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        if kit != nil && loadedModel == model { return }
        // a load of the same model is already running (e.g. the launch warm-up): wait for it
        if let l = loading, l.model == model { return try await l.task.value }
        let task = Task { try await self.reallyLoad(model: model, progress: progress) }
        loading = (model, task)
        defer { if loading?.model == model { loading = nil } }
        try await task.value
    }

    private func reallyLoad(model: String, progress: (@Sendable (Double) -> Void)?) async throws {
        kit = nil
        do {
            var folder = Self.downloadedFolder(model)
            if folder == nil {
                let url = try await WhisperKit.download(variant: model, downloadBase: Self.downloadBase,
                                                        progressCallback: { p in progress?(p.fractionCompleted) })
                folder = url.path
                UserDefaults.standard.set(url.path, forKey: "modelFolder." + model)
            }
            let config = WhisperKitConfig(model: model, downloadBase: Self.downloadBase, modelFolder: folder)
            config.verbose = false
            config.prewarm = false   // load() below compiles once; prewarm would load twice
            config.load = true
            config.download = false
            kit = try await WhisperKit(config)
            loadedModel = model
        } catch {
            throw VDError.model(error.localizedDescription)
        }
    }

    /// Transcribes 16 kHz samples. `language` nil = detect. Returns the language and segments
    /// (times relative to the start of `samples`).
    func transcribe(_ samples: [Float], language: String?, toEnglish: Bool = false) async throws -> (language: String, segments: [HeardSegment]) {
        guard let kit else { throw VDError.model("लोड नहीं हुआ") }
        var o = DecodingOptions()
        o.task = toEnglish ? .translate : .transcribe
        o.language = language
        o.detectLanguage = (language == nil)
        o.usePrefillPrompt = (language != nil)
        o.skipSpecialTokens = true
        o.withoutTimestamps = false
        o.temperature = 0
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: o)
        var lang = language ?? ""
        var segs: [HeardSegment] = []
        for r in results {
            if lang.isEmpty { lang = r.language }
            for s in r.segments {
                let t = Self.clean(s.text)
                if t.isEmpty { continue }
                segs.append(HeardSegment(start: Double(s.start), end: Double(s.end), text: t))
            }
        }
        return (lang.isEmpty ? "en" : lang, segs)
    }

    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
        // sound tags like [Music], (applause), ♪
        t = t.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)|[♪♫]+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        // whisper's hallucinated "Thank you." on silence and similar fillers
        let junk: Set<String> = ["thank you.", "thanks for watching!", "you", "...", "."]
        if junk.contains(t.lowercased()) { return "" }
        guard t.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }) else { return "" }
        return t
    }
}
