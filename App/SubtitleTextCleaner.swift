import Foundation

/// Result of cleaning a raw subtitle cue for both on-screen display and TTS/translation.
/// Tag-only SDH lines (e.g. `[MUSIC]`, `(laughs)`, `♪ lyrics ♪`) have non-empty `displayText`
/// and empty `speechText`, so they are shown in captions without being translated or dubbed.
struct CleanedSubtitle: Sendable, Equatable {
    let displayText: String
    let speechText: String

    var isTagOnly: Bool { !displayText.isEmpty && speechText.isEmpty }
    var isEmpty: Bool { displayText.isEmpty }
}

/// Metadata parsed from an ASS/SSA `[Script Info]` and `[V4+ Styles]` header.
struct ASSMetadata: Sendable, Equatable {
    var playResY: Double = 288.0
    var hasExplicitPlayResY: Bool = false
    var topStyles: Set<String> = []

    nonisolated static func parse(headerText: String) -> ASSMetadata {
        var meta = ASSMetadata()
        let lines = headerText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var inStyles = false
        var nameCol = 0
        var alignCol = -1
        var isV4Plus = true

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let sec = line.lowercased()
                inStyles = sec.contains("styles")
                isV4Plus = sec.contains("v4+")
                continue
            }
            if line.lowercased().hasPrefix("playresy:") {
                let valStr = line.dropFirst("playresy:".count).trimmingCharacters(in: .whitespaces)
                if let val = Double(valStr), val > 0 {
                    meta.playResY = val
                    meta.hasExplicitPlayResY = true
                }
                continue
            }
            if inStyles {
                if line.lowercased().hasPrefix("format:") {
                    let cols = line.dropFirst("format:".count)
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    if let ni = cols.firstIndex(of: "name") { nameCol = ni }
                    if let ai = cols.firstIndex(of: "alignment") { alignCol = ai }
                } else if line.lowercased().hasPrefix("style:") {
                    let fields = line.dropFirst("style:".count)
                        .split(separator: ",", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    guard nameCol < fields.count else { continue }
                    let styleName = fields[nameCol].lowercased()
                    if alignCol >= 0 && alignCol < fields.count, let align = Int(fields[alignCol]) {
                        // ASS v4+: numpad 7/8/9 are top; legacy SSA v4: 5/6/7 are top.
                        let isTop = isV4Plus ? (align >= 7 && align <= 9) : (align >= 5 && align <= 7)
                        if isTop {
                            meta.topStyles.insert(styleName)
                        }
                    }
                }
            }
        }
        return meta
    }
}

/// Unified ASS & SDH subtitle text cleanup used across all subtitle sources
/// (sidecar SRT/VTT/ASS, MKV tracks, AVPlayer legible tracks, YouTube CC, web captions, and OCR).
enum SubtitleTextCleaner {
    private nonisolated static let vectorDrawingRE = try! NSRegularExpression(pattern: "\\{[^}]*\\\\p[1-9]")
    private nonisolated static let assOverrideBlockRE = try! NSRegularExpression(pattern: "\\{([^}]*)\\}")
    private nonisolated static let topAlignNumpadRE = try! NSRegularExpression(pattern: "\\\\an[789](?!\\d)")
    private nonisolated static let topAlignLegacyRE = try! NSRegularExpression(pattern: "\\\\a[567](?!\\d)")
    private nonisolated static let posOrMoveRE = try! NSRegularExpression(
        pattern: "\\\\(?:pos|move)\\(\\s*([+-]?\\d+(?:\\.\\d+)?)\\s*,\\s*([+-]?\\d+(?:\\.\\d+)?)"
    )
    private nonisolated static let htmlTagRE = try! NSRegularExpression(pattern: "<[^>]+>")
    private nonisolated static let bracketTagRE = try! NSRegularExpression(pattern: "\\[[^\\]]*\\]")
    private nonisolated static let parenTagRE = try! NSRegularExpression(pattern: "\\([^)]*\\)")
    private nonisolated static let lyricSpanRE = try! NSRegularExpression(pattern: "[♪♫][^♪♫]*[♪♫]")
    private nonisolated static let musicSymbolRE = try! NSRegularExpression(pattern: "[♪♫]+")
    private nonisolated static let leadingLyricLineRE = try! NSRegularExpression(pattern: "^\\s*[♪♫].*$")
    private nonisolated static let leadingDashRE = try! NSRegularExpression(pattern: "^(?:>>\\s*)?(?:[-–—]\\s*)?")
    private nonisolated static let allCapsSpeakerRE = try! NSRegularExpression(pattern: "^[A-Z][A-Z0-9 .'\\-]{0,24}:\\s*")
    private nonisolated static let titleSpeakerRE = try! NSRegularExpression(
        pattern: "^(?:[A-Z][a-z]{1,15}\\.?\\s+){0,2}[A-Z][a-z]{1,15}:\\s*"
    )
    private nonisolated static let multiSpaceRE = try! NSRegularExpression(pattern: "\\s+")

    /// Returns true if an ASS style name indicates a sign, title, karaoke, or top-positioned caption.
    nonisolated static func isSignOrTopStyle(_ style: String, metadata: ASSMetadata? = nil) -> Bool {
        let lower = style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if let metadata, metadata.topStyles.contains(lower) {
            return true
        }
        if lower.contains("sign") || lower.contains("title") || lower.contains("karaoke")
            || lower.contains("watermark") || lower.contains("logo") || lower.contains("credit") {
            return true
        }
        let tokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let skipTokens: Set<String> = ["top", "op", "ed", "song", "songs", "note", "notes", "kara", "typeset", "ts"]
        return tokens.contains(where: { skipTokens.contains($0) })
    }

    /// Returns true if an ASS line contains vector drawing commands (`\p1`..`\p9`).
    nonisolated static func isASSVectorDrawing(_ raw: String) -> Bool {
        let range = NSRange(raw.startIndex..., in: raw)
        return vectorDrawingRE.firstMatch(in: raw, range: range) != nil
    }

    /// Returns true if an ASS line uses `\an7-9`, legacy `\a5-7`, or `\pos`/`\move` near the top of the frame.
    nonisolated static func hasASSTopPositioning(_ raw: String, metadata: ASSMetadata? = nil) -> Bool {
        let ns = raw as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let blocks = assOverrideBlockRE.matches(in: raw, range: fullRange)
        for block in blocks where block.numberOfRanges > 1 {
            let content = ns.substring(with: block.range(at: 1))
            let cRange = NSRange(content.startIndex..., in: content)
            if topAlignNumpadRE.firstMatch(in: content, range: cRange) != nil {
                return true
            }
            if topAlignLegacyRE.firstMatch(in: content, range: cRange) != nil {
                return true
            }
            let posMatches = posOrMoveRE.matches(in: content, range: cRange)
            for pm in posMatches where pm.numberOfRanges > 2 {
                let cns = content as NSString
                let yStr = cns.substring(with: pm.range(at: 2))
                if let y = Double(yStr) {
                    let resY: Double
                    if let metadata, metadata.hasExplicitPlayResY, metadata.playResY > 0 {
                        resY = metadata.playResY
                    } else if y > 720 {
                        resY = 1080.0
                    } else if y > 288 {
                        resY = 720.0
                    } else {
                        resY = 288.0
                    }
                    if y >= 0 && (y / resY) < 0.35 {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Cleans an ASS/SSA dialogue payload. Returns `nil` for vector drawings, signs, titles, or top-positioned lines.
    nonisolated static func cleanASS(rawText: String, style: String? = nil, metadata: ASSMetadata? = nil) -> CleanedSubtitle? {
        if let style, isSignOrTopStyle(style, metadata: metadata) {
            return nil
        }
        if isASSVectorDrawing(rawText) {
            return nil
        }
        if hasASSTopPositioning(rawText, metadata: metadata) {
            return nil
        }
        var s = rawText.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        s = replace(assOverrideBlockRE, in: s, with: "")
        s = s.replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
        s = replace(htmlTagRE, in: s, with: "")
        return cleanSDH(s)
    }

    /// Cleans an SRT, VTT, or plain text subtitle payload (strips ASS/HTML tags and performs SDH cleanup).
    nonisolated static func cleanSRTorVTT(_ raw: String) -> CleanedSubtitle? {
        var s = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        if isASSVectorDrawing(s) { return nil }
        s = decodeHTMLEntities(s)
        s = replace(assOverrideBlockRE, in: s, with: "")
        s = s.replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
        s = replace(htmlTagRE, in: s, with: " ")
        return cleanSDH(s)
    }

    /// Cleans SDH tags (`[MUSIC]`, `(laughs)`, speaker labels `JOHN:`, and `♪` lyrics) before translation/TTS.
    /// Returns a `CleanedSubtitle` whose `speechText` is empty when the line is tag-only (shown, not dubbed).
    nonisolated static func cleanSDH(_ raw: String) -> CleanedSubtitle? {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized
            .components(separatedBy: "\n")
            .map { collapseSpaces($0) }
            .filter { !$0.isEmpty }

        guard !rawLines.isEmpty else { return nil }
        let displayText = collapseSpaces(rawLines.joined(separator: " "))
        guard !displayText.isEmpty else { return nil }

        var speechLines: [String] = []
        for line in rawLines {
            var part = line
            // Strip paired lyric spans first (e.g. "♪ La la la ♪ Hello" -> "Hello")
            part = replace(lyricSpanRE, in: part, with: " ")
            // If the remaining line still starts with a music note, it's an unclosed lyric line -> drop for speech
            let pRange = NSRange(part.startIndex..., in: part)
            if leadingLyricLineRE.firstMatch(in: part, range: pRange) != nil {
                continue
            }
            part = replace(musicSymbolRE, in: part, with: " ")
            part = replace(bracketTagRE, in: part, with: " ")
            part = replace(parenTagRE, in: part, with: " ")
            part = collapseSpaces(part)

            // Strip leading dialogue dashes/chevrons and speaker labels (e.g. "- JOHN: Hello")
            for _ in 0..<2 {
                let before = part
                part = replace(leadingDashRE, in: part, with: "")
                part = replace(allCapsSpeakerRE, in: part, with: "")
                part = replace(titleSpeakerRE, in: part, with: "")
                part = replace(bracketTagRE, in: part, with: " ")
                part = replace(parenTagRE, in: part, with: " ")
                part = collapseSpaces(part)
                if part == before { break }
            }

            part = part.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:>")))
            part = collapseSpaces(part)
            if !part.isEmpty {
                speechLines.append(part)
            }
        }

        var speechText = collapseSpaces(speechLines.joined(separator: " "))
        let hasAlphaNum = speechText.unicodeScalars.contains {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }
        if !hasAlphaNum {
            speechText = ""
        }

        return CleanedSubtitle(displayText: displayText, speechText: speechText)
    }

    nonisolated static func decodeHTMLEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "&quot;", with: "\"", options: .caseInsensitive)
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'", options: .caseInsensitive)
            .replacingOccurrences(of: "&lt;", with: "<", options: .caseInsensitive)
            .replacingOccurrences(of: "&gt;", with: ">", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }

    private nonisolated static func replace(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        let range = NSRange(s.startIndex..., in: s)
        return re.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }

    private nonisolated static func collapseSpaces(_ s: String) -> String {
        replace(multiSpaceRE, in: s, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
