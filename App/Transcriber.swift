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

    func load(model: String) async throws {
        if kit != nil && loadedModel == model { return }
        kit = nil
        do {
            let config = WhisperKitConfig(model: model)
            config.verbose = false
            config.prewarm = true
            config.load = true
            config.download = true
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
