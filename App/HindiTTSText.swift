import Foundation

/// Text clean-up before Hindi TTS, so the voice says every word the way a person would:
/// digits become Hindi number words, symbols become words, sound tags and stray marks are removed.
/// Same rules as VaaniDub for Windows (src/tts-text.js) and Android (HindiTtsText.kt).
enum HindiTTSText {
    static let ones = ["शून्य", "एक", "दो", "तीन", "चार", "पाँच", "छह", "सात", "आठ", "नौ", "दस",
        "ग्यारह", "बारह", "तेरह", "चौदह", "पंद्रह", "सोलह", "सत्रह", "अठारह", "उन्नीस", "बीस",
        "इक्कीस", "बाईस", "तेईस", "चौबीस", "पच्चीस", "छब्बीस", "सत्ताईस", "अट्ठाईस", "उनतीस", "तीस",
        "इकतीस", "बत्तीस", "तैंतीस", "चौंतीस", "पैंतीस", "छत्तीस", "सैंतीस", "अड़तीस", "उनतालीस", "चालीस",
        "इकतालीस", "बयालीस", "तैंतालीस", "चवालीस", "पैंतालीस", "छियालीस", "सैंतालीस", "अड़तालीस", "उनचास", "पचास",
        "इक्यावन", "बावन", "तिरपन", "चौवन", "पचपन", "छप्पन", "सत्तावन", "अट्ठावन", "उनसठ", "साठ",
        "इकसठ", "बासठ", "तिरसठ", "चौंसठ", "पैंसठ", "छियासठ", "सड़सठ", "अड़सठ", "उनहत्तर", "सत्तर",
        "इकहत्तर", "बहत्तर", "तिहत्तर", "चौहत्तर", "पचहत्तर", "छिहत्तर", "सतहत्तर", "अठहत्तर", "उनासी", "अस्सी",
        "इक्यासी", "बयासी", "तिरासी", "चौरासी", "पचासी", "छियासी", "सत्तासी", "अट्ठासी", "नवासी", "नब्बे",
        "इक्यानबे", "बानबे", "तिरानबे", "चौरानबे", "पचानबे", "छियानबे", "सत्तानबे", "अट्ठानबे", "निन्यानबे"]

    static func numberWords(_ value: Int) -> String {
        var n = max(0, value)
        if n < 100 { return ones[n] }
        var out: [String] = []
        for (v, name) in [(10_000_000, "करोड़"), (100_000, "लाख"), (1000, "हज़ार"), (100, "सौ")] where n >= v {
            out.append(numberWords(n / v)); out.append(name)
            n %= v
        }
        if n > 0 { out.append(ones[n]) }
        return out.joined(separator: " ")
    }

    private static func digitString(_ s: Substring) -> String {
        s.compactMap { $0.wholeNumberValue }.map { ones[$0] }.joined(separator: " ")
    }

    private static func numberToken(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: ",", with: "")
        var trailing = ""
        if s.hasSuffix(".") { s.removeLast(); trailing = "." }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard let intPart = parts.first, !intPart.isEmpty, intPart.allSatisfy(\.isASCII) else { return raw }
        var words: String
        if intPart.count > 9 || (intPart.count > 1 && intPart.first == "0") {
            words = digitString(intPart)
        } else {
            words = numberWords(Int(intPart) ?? 0)
        }
        if parts.count == 2, !parts[1].isEmpty { words += " दशमलव " + digitString(parts[1]) }
        return words + trailing
    }

    private static func re(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let r = try? NSRegularExpression(pattern: pattern) else { return text }
        return r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func hasDevanagari(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
    }

    static func clean(_ text: String) -> String {
        var t = String(text.unicodeScalars.map { u -> Character in
            if (0x0966...0x096F).contains(u.value) { return Character(String(u.value - 0x0966)) }
            return Character(u)
        })
        t = re(t, "\\[[^\\]]*\\]|\\([^)]*\\)|♪[^♪]*♪|[♪♫]", " ")
        t = re(t, "^\\s*(?:>>|-|–|—)\\s*", "")
        t = re(t, "\\s>>\\s", " ")
        t = re(t, "(\\d)\\s*%", "$1 प्रतिशत")
        t = t.replacingOccurrences(of: "%", with: " प्रतिशत")
        t = re(t, "\\s*&\\s*", " और ")
        t = re(t, "₹\\s*([\\d,.]+)", "$1 रुपये")
        t = re(t, "\\$\\s*([\\d,.]+)", "$1 डॉलर")
        t = re(t, "(\\d)\\s*[xX×]\\s*(\\d)", "$1 गुणा $2")
        t = re(t, "(\\d)\\s*-\\s*(\\d)", "$1 से $2")
        t = re(t, "(\\d)\\s*\\+", "$1 से ज़्यादा")
        // numbers with thousands separators / decimals
        if let r = try? NSRegularExpression(pattern: "\\d[\\d,]*(?:\\.\\d+)?") {
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in r.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                var tok = ns.substring(with: m.range)
                var comma = ""
                if tok.hasSuffix(",") { tok.removeLast(); comma = "," }
                out += numberToken(tok) + comma
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            t = out
        }
        t = re(t, "…|\\.{2,}", ", ")
        t = re(t, "\\s[-–—]+\\s", ", ")
        t = re(t, "[*_#~^|<>{}\"“”«»`]", " ")
        t = t.replacingOccurrences(of: "\u{200B}", with: "").replacingOccurrences(of: "\u{FEFF}", with: "")
        t = re(t, "\\s+([,।!?.;])", "$1")
        t = re(t, "([,।!?.;]){2,}", "$1")
        t = re(t, "\\s+", " ")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits a line into clauses (like VaaniDub for Windows): a VITS voice says short pieces far
    /// more reliably than one long sentence, where it tends to swallow or garble words.
    static func clauses(_ text: String) -> [(text: String, pause: Double)] {
        var parts: [(String, Double)] = []
        var clause = ""
        func push(_ pause: Double) {
            let c = clause.trimmingCharacters(in: .whitespaces)
            if !c.isEmpty { parts.append((c, pause)) }
            clause = ""
        }
        for ch in text {
            clause.append(ch)
            if "।!?.".contains(ch) {
                push(0.16)
            } else if (ch == "," || ch == ";") && clause.count >= 30 {
                push(0.08)
            }
        }
        push(0)
        return parts.isEmpty ? [(text, 0)] : parts
    }
}
