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
    /// "en-US" / "en.4" / "EN" -> "en"
    static func base(_ code: String?) -> String {
        guard let code, !code.isEmpty else { return "" }
        return code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." }).first.map(String.init) ?? ""
    }

    static func same(_ a: String?, _ b: String?) -> Bool {
        let x = base(a), y = base(b)
        return !x.isEmpty && x == y
    }

    /// Whisper language code -> Apple Translation language.
    static func appleLanguage(fromWhisper code: String) -> Locale.Language {
        let b = base(code)
        if b == "zh" { return Locale.Language(identifier: "zh-Hans") }
        return Locale.Language(identifier: b)
    }

    static func displayName(_ code: String) -> String {
        let b = base(code)
        let hi = Locale(identifier: "hi")
        return hi.localizedString(forLanguageCode: b) ?? b
    }
}
