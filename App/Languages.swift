import Foundation

/// Languages the app can dub INTO.
enum DubLanguage: String, CaseIterable, Identifiable, Codable {
    case hi, en, ja, zh

    var id: String { rawValue }

    var name: String {
        switch self {
        case .hi: return "हिंदी"
        case .en: return "English"
        case .ja: return "日本語"
        case .zh: return "中文"
        }
    }

    var hindiName: String {
        switch self {
        case .hi: return "हिंदी"
        case .en: return "अंग्रेज़ी"
        case .ja: return "जापानी"
        case .zh: return "चीनी"
        }
    }

    /// Code YouTube uses for auto-translated captions (tlang=…).
    var ytCode: String { self == .zh ? "zh-Hans" : rawValue }

    /// Code for AVSpeechSynthesisVoice.
    var ttsCode: String {
        switch self {
        case .hi: return "hi-IN"
        case .en: return "en-US"
        case .ja: return "ja-JP"
        case .zh: return "zh-CN"
        }
    }

    /// Apple Translation framework language.
    var localeLanguage: Locale.Language { Locale.Language(identifier: self == .zh ? "zh-Hans" : rawValue) }

    /// Roughly how many characters a voice says per second at the normal rate.
    var charsPerSecond: Double {
        switch self {
        case .hi: return 13
        case .en: return 15
        case .ja: return 7.5
        case .zh: return 5.0
        }
    }
}

enum LangUtil {
    private static let aliases: [String: String] = [
        "eng": "en", "english": "en",
        "hin": "hi", "hindi": "hi", "हिंदी": "hi", "हिन्दी": "hi",
        "jpn": "ja", "japanese": "ja", "日本語": "ja",
        "chi": "zh", "zho": "zh", "cmn": "zh", "chinese": "zh", "mandarin": "zh", "中文": "zh",
        "spa": "es", "spanish": "es", "español": "es", "espanol": "es",
        "fra": "fr", "fre": "fr", "french": "fr", "français": "fr",
        "deu": "de", "ger": "de", "german": "de", "deutsch": "de",
        "rus": "ru", "russian": "ru",
        "kor": "ko", "korean": "ko", "한국어": "ko",
        "por": "pt", "portuguese": "pt",
        "ita": "it", "italian": "it",
        "ara": "ar", "arabic": "ar",
        "tur": "tr", "turkish": "tr",
        "ind": "id", "indonesian": "id",
        "vie": "vi", "vietnamese": "vi",
        "tha": "th", "thai": "th",
        "tam": "ta", "tel": "te", "ben": "bn", "mar": "mr", "urd": "ur"
    ]

    /// Normalizes "en-US" / "eng" / "English" / "en.4" -> "en".
    static func base(_ code: String?) -> String {
        guard let code else { return "" }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "und", trimmed != "auto", trimmed != "unknown" else { return "" }
        if let mapped = aliases[trimmed] { return mapped }
        let token = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." || $0 == " " || $0 == "(" }).first.map(String.init) ?? ""
        if let mapped = aliases[token] { return mapped }
        return token
    }

    static func same(_ a: String?, _ b: String?) -> Bool {
        let x = base(a), y = base(b)
        return !x.isEmpty && x == y
    }

    /// Infers a BCP-47 language code from subtitle text script when `<track srclang>` is missing.
    static func infer(fromText text: String, fallback: String = "en") -> String {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x0900...0x097F).contains(v) { return "hi" }          // Devanagari
            if (0x3040...0x30FF).contains(v) { return "ja" }          // Hiragana / Katakana
            if (0xAC00...0xD7AF).contains(v) { return "ko" }          // Hangul
            if (0x0400...0x04FF).contains(v) { return "ru" }          // Cyrillic
            if (0x0600...0x06FF).contains(v) { return "ar" }          // Arabic
        }
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) { return "zh" } // CJK Ideographs
        }
        return fallback
    }

    /// Whisper / web track language code -> Apple Translation language.
    static func appleLanguage(fromWhisper code: String, sampleText: String? = nil) -> Locale.Language {
        var b = base(code)
        if b.isEmpty || b.count > 3 {
            b = sampleText.map { infer(fromText: $0) } ?? "en"
        }
        if b == "zh" { return Locale.Language(identifier: "zh-Hans") }
        return Locale.Language(identifier: b)
    }

    static func displayName(_ code: String) -> String {
        let b = base(code)
        guard !b.isEmpty else { return code }
        let hi = Locale(identifier: "hi")
        return hi.localizedString(forLanguageCode: b) ?? b
    }
}
