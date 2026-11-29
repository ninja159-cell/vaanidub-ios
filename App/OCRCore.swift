import CoreGraphics
import Foundation

// MARK: - Pure On-Screen Subtitle OCR Core (ported from docs/desktop-reference/ocr-core.js)

struct OCRRect: Sendable, Equatable {
    var x: Int
    var y: Int
    var w: Int
    var h: Int
}

struct OCRRowBand: Sendable, Equatable {
    var y0: Int
    var y1: Int
}

enum OCRMaskMode: Sendable {
    case outlined
    case bright
}

struct OCRTextMask: Sendable {
    var mask: [UInt8]
    var count: Int
    var bbox: OCRRect?
    var w: Int
    var h: Int
    var rows: [OCRRowBand]
    var isYellow: Bool
}

struct OCRBoxWord: Sendable, Equatable {
    var text: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

struct OCRBoxLine: Sendable, Equatable {
    var text: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var words: [OCRBoxWord]?
}

struct OCRCue: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
    var isTop: Bool
}

struct SubtitlePacketTime: Sendable, Equatable {
    var t: Double
    var dur: Double
    var size: Int
}

enum OCRCore {
    private nonisolated static let cjkRE = try! NSRegularExpression(
        pattern: "[\\u3040-\\u30FF\\u3400-\\u4DBF\\u4E00-\\u9FFF\\uAC00-\\uD7AF\\uF900-\\uFAFF]"
    )
    private nonisolated static let cjkStrictRE = try! NSRegularExpression(
        pattern: "[\\u3040-\\u30FF\\u3400-\\u4DBF\\u4E00-\\u9FFF\\uAC00-\\uD7AF]"
    )
    private nonisolated static let letterOrDigitRE = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]")
    private nonisolated static let letterRE = try! NSRegularExpression(pattern: "\\p{L}")
    private nonisolated static let twoLetterWordRE = try! NSRegularExpression(pattern: "\\p{L}{2,}")
    private nonisolated static let shortAsciiRE = try! NSRegularExpression(pattern: "^[a-zA-Z]{1,3}$")
    private nonisolated static let asciiOnlyRE = try! NSRegularExpression(pattern: "^[\\x00-\\x7F]+$")
    private nonisolated static let vowelRE = try! NSRegularExpression(pattern: "[aeiouyAEIOUY]")
    private nonisolated static let repeatRunRE = try! NSRegularExpression(pattern: "(.)\\1{4,}")
    private nonisolated static let nonAlphaNumRE = try! NSRegularExpression(pattern: "[^\\p{L}\\p{N}]+")

    // cleanOcrText regexes (matching docs/desktop-reference/ocr-core.js)
    private nonisolated static let pipeRE = try! NSRegularExpression(pattern: "[|¦]")
    private nonisolated static let curlySingleRE = try! NSRegularExpression(pattern: "[‘’`´]")
    private nonisolated static let curlyDoubleRE = try! NSRegularExpression(pattern: "[“”„]")
    private nonisolated static let umlautAposRE = try! NSRegularExpression(
        pattern: "([A-Za-z])[üÜ](t|s|re|ll|ve|m|d)\\b",
        options: [.caseInsensitive]
    )
    private nonisolated static let spaceApos1RE = try! NSRegularExpression(
        pattern: "\\s+'\\s*(t|s|re|ll|ve|m|d)\\b",
        options: [.caseInsensitive]
    )
    private nonisolated static let spaceApos2RE = try! NSRegularExpression(
        pattern: "(\\w)\\s+'(t|s|re|ll|ve|m|d)\\b",
        options: [.caseInsensitive]
    )
    private nonisolated static let spaceBeforePunctRE = try! NSRegularExpression(pattern: "\\s+([,.!?;:])")
    private nonisolated static let spaceAfterPunctRE = try! NSRegularExpression(pattern: "([,.!?;:])(?=[A-Za-z])")
    private nonisolated static let periodBeforeLowerRE = try! NSRegularExpression(pattern: "(?<!\\.)\\.(\\s+[a-z])")
    private nonisolated static let leadJunkRE = try! NSRegularExpression(pattern: "^[\\s\\-–—_~•·*=+<>]+")
    private nonisolated static let trailJunkRE = try! NSRegularExpression(pattern: "[\\s\\-–—_~•·*=+<>]+$")
    private nonisolated static let multiSpaceRE = try! NSRegularExpression(pattern: "\\s+")
    private nonisolated static let zeroBeforeLowerRE = try! NSRegularExpression(pattern: "\\b0(?=[a-z])")
    private nonisolated static let zeroAfterLowerRE = try! NSRegularExpression(pattern: "(?<=[a-z])0\\b")
    private nonisolated static let lBeforeImRE = try! NSRegularExpression(pattern: "\\bl(?=['’]m\\b)")
    private nonisolated static let endsLatinLetterRE = try! NSRegularExpression(pattern: "[A-Za-z]$")
    private nonisolated static let startsLowerLatinRE = try! NSRegularExpression(pattern: "^[a-z]")

    // MARK: - Text Mask

    /// Builds a binary mask of subtitle-coloured pixels (white/yellow with nearby dark outline/shadow,
    /// or bright bitmap pixels in `.bright` mode) from an RGBA pixel buffer (4 bytes/pixel).
    nonisolated static func buildTextMask(
        rgba px: [UInt8],
        width w: Int,
        height h: Int,
        frameHeight: Int = 720,
        mode: OCRMaskMode = .outlined,
        radius customRadius: Int? = nil,
        allowYellow: Bool = true
    ) -> OCRTextMask {
        let n = w * h
        guard w > 0, h > 0, px.count >= n * 4 else {
            return OCRTextMask(mask: [], count: 0, bbox: nil, w: w, h: h, rows: [], isYellow: false)
        }

        var mask = [UInt8](repeating: 0, count: n)
        var count = 0
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1

        if mode == .bright {
            px.withUnsafeBufferPointer { buf in
                for i in 0..<n {
                    let p = i * 4
                    let r = Int(buf[p])
                    let g = Int(buf[p + 1])
                    let b = Int(buf[p + 2])
                    let luma = (r * 299 + g * 587 + b * 114) / 1000
                    if luma >= 120 {
                        mask[i] = 1
                        count += 1
                        let x = i % w
                        let y = i / w
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            let bb: OCRRect? = count > 0 ? OCRRect(x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1) : nil
            return OCRTextMask(mask: mask, count: count, bbox: bb, w: w, h: h, rows: [], isYellow: false)
        }

        let rad = max(2, customRadius ?? Int((max(3.0, Double(frameHeight) * 0.006)).rounded()))
        var dark = [UInt8](repeating: 0, count: n)
        var cand = [UInt8](repeating: 0, count: n)

        px.withUnsafeBufferPointer { buf in
            for i in 0..<n {
                let p = i * 4
                let r = Int(buf[p])
                let g = Int(buf[p + 1])
                let b = Int(buf[p + 2])
                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let luma = (r * 299 + g * 587 + b * 114) / 1000
                if luma <= 72 {
                    dark[i] = 1
                } else if mn >= 165 && (mx - mn) <= 80 {
                    cand[i] = 1 // white / light grey text
                } else if allowYellow && r >= 175 && g >= 150 && b <= 125 && (r - b) >= 90 && abs(r - g) <= 70 {
                    cand[i] = 2 // yellow text
                }
            }
        }

        // Integral image of dark pixels -> O(1) "is there a dark pixel within rad"
        let w1 = w + 1
        var integ = [Int32](repeating: 0, count: w1 * (h + 1))
        for y in 0..<h {
            var rowSum: Int32 = 0
            let rowOff = y * w
            let iOff = (y + 1) * w1
            let iPrev = y * w1
            for x in 0..<w {
                rowSum += Int32(dark[rowOff + x])
                integ[iOff + x + 1] = integ[iPrev + x + 1] + rowSum
            }
        }

        var whiteCount = 0
        var yellowCount = 0
        var near = [UInt8](repeating: 0, count: n)
        for y in 0..<h {
            let y0 = max(0, y - rad)
            let y1 = min(h - 1, y + rad)
            let rowStart = y * w
            let iY1 = (y1 + 1) * w1
            let iY0 = y0 * w1
            for x in 0..<w {
                let i = rowStart + x
                let c = cand[i]
                if c == 0 { continue }
                let x0 = max(0, x - rad)
                let x1 = min(w - 1, x + rad)
                let s = integ[iY1 + x1 + 1] - integ[iY0 + x1 + 1] - integ[iY1 + x0] + integ[iY0 + x0]
                if s > 0 {
                    near[i] = c
                    if c == 1 { whiteCount += 1 } else { yellowCount += 1 }
                }
            }
        }

        let want: UInt8 = (Double(yellowCount) > Double(whiteCount) * 2.5 && yellowCount > 80) ? 2 : 1
        for i in 0..<n {
            if near[i] != want { continue }
            mask[i] = 1
            count += 1
            let x = i % w
            let y = i / w
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
        let bb: OCRRect? = count > 0 ? OCRRect(x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1) : nil
        return OCRTextMask(mask: mask, count: count, bbox: bb, w: w, h: h, rows: [], isYellow: want == 2)
    }

    /// Keeps only mask rows that look like text lines (dense horizontal runs), dropping isolated specks.
    nonisolated static func cleanMaskRows(_ m: inout OCRTextMask, minRowPixels: Int = 6, minLineH: Int = 6) {
        let w = m.w
        let h = m.h
        guard w > 0, h > 0, m.mask.count == w * h else { return }

        var rowCnt = [Int](repeating: 0, count: h)
        for y in 0..<h {
            var c = 0
            let off = y * w
            for x in 0..<w { c += Int(m.mask[off + x]) }
            rowCnt[y] = c
        }

        var rows: [OCRRowBand] = []
        var y = 0
        while y < h {
            if rowCnt[y] < minRowPixels {
                y += 1
                continue
            }
            var y1 = y
            while y1 + 1 < h && rowCnt[y1 + 1] >= minRowPixels {
                y1 += 1
            }
            rows.append(OCRRowBand(y0: y, y1: y1))
            y = y1 + 1
        }

        // Merge rows separated by tiny gaps (descenders / i-dots), then drop too-thin groups
        var merged: [OCRRowBand] = []
        for r in rows {
            if var last = merged.last, r.y0 - last.y1 <= 4 {
                last.y1 = r.y1
                merged[merged.count - 1] = last
            } else {
                merged.append(r)
            }
        }
        let keep = merged.filter { ($0.y1 - $0.y0 + 1) >= minLineH }
        var keepRow = [UInt8](repeating: 0, count: h)
        for r in keep {
            for yy in r.y0...r.y1 { keepRow[yy] = 1 }
        }

        var count = 0
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for yy in 0..<h {
            let off = yy * w
            if keepRow[yy] == 0 {
                for x in 0..<w { m.mask[off + x] = 0 }
                continue
            }
            for x in 0..<w {
                if m.mask[off + x] == 0 { continue }
                count += 1
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if yy < minY { minY = yy }
                if yy > maxY { maxY = yy }
            }
        }

        m.count = count
        m.bbox = count > 0 ? OCRRect(x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1) : nil
        m.rows = keep
    }

    // MARK: - Change Signature

    nonisolated static func maskSignature(_ m: OCRTextMask, cell: Int = 8) -> [UInt16] {
        let w = m.w
        let h = m.h
        guard w > 0, h > 0, cell > 0 else { return [] }
        let gw = (w + cell - 1) / cell
        let gh = (h + cell - 1) / cell
        var sig = [UInt16](repeating: 0, count: gw * gh)
        for y in 0..<h {
            let gy = y / cell
            let off = y * w
            let gRow = gy * gw
            for x in 0..<w {
                if m.mask[off + x] != 0 {
                    sig[gRow + (x / cell)] &+= 1
                }
            }
        }
        return sig
    }

    nonisolated static func sigDiff(_ a: [UInt16]?, _ b: [UInt16]?) -> Double {
        guard let a, let b, a.count == b.count else { return 1.0 }
        var d = 0
        var s = 0
        for i in 0..<a.count {
            let av = Int(a[i])
            let bv = Int(b[i])
            d += abs(av - bv)
            s += av + bv
        }
        return s > 0 ? Double(d) / Double(s) : 0.0
    }

    // MARK: - Black-on-White Antialiased OCR Image

    /// Renders a clean black-text-on-white-background grayscale `CGImage` cropped to `m.bbox + pad`
    /// and upscaled so each text line is at least `minLinePx` tall. When `rgba` is supplied, preserves
    /// smooth font antialiasing inside the 1-px dilated mask while keeping background pixels pure white.
    nonisolated static func maskToOcrCGImage(
        _ m: OCRTextMask,
        rgba px: [UInt8]?,
        pad: Int = 14,
        minLinePx: Int = 34
    ) -> CGImage? {
        guard let bb = m.bbox else { return nil }
        let w = m.w
        let h = m.h
        let x0 = max(0, bb.x - pad)
        let y0 = max(0, bb.y - pad)
        let x1 = min(w - 1, bb.x + bb.w - 1 + pad)
        let y1 = min(h - 1, bb.y + bb.h - 1 + pad)
        let cw = x1 - x0 + 1
        let chh = y1 - y0 + 1
        guard cw > 0, chh > 0 else { return nil }

        let lineH: Int
        if !m.rows.isEmpty {
            lineH = m.rows.map { $0.y1 - $0.y0 + 1 }.max() ?? bb.h
        } else {
            lineH = bb.h
        }
        let scale: Int = lineH < minLinePx
            ? min(3, Int(ceil(Double(minLinePx) / Double(max(1, lineH)))))
            : 1
        let ow = cw * scale
        let oh = chh * scale
        var out = [UInt8](repeating: 255, count: ow * oh)
        let mask = m.mask

        for y in 0..<chh {
            let sy = y0 + y
            let srcOff = sy * w + x0
            for x in 0..<cw {
                let sx = x0 + x
                let val: UInt8
                if let px {
                    let inMask = mask[srcOff + x] != 0
                        || (sx > 0 && mask[srcOff + x - 1] != 0)
                        || (sx + 1 < w && mask[srcOff + x + 1] != 0)
                        || (sy > 0 && mask[srcOff + x - w] != 0)
                        || (sy + 1 < h && mask[srcOff + x + w] != 0)
                    if !inMask { continue }
                    let p = (sy * w + sx) * 4
                    let luma = (Int(px[p]) * 299 + Int(px[p + 1]) * 587 + Int(px[p + 2]) * 114) / 1000
                    val = UInt8(max(0, min(255, 255 - luma)))
                } else {
                    if mask[srcOff + x] == 0 { continue }
                    val = 0
                }
                if scale == 1 {
                    out[y * ow + x] = val
                } else {
                    for dy in 0..<scale {
                        let o = (y * scale + dy) * ow + x * scale
                        for dx in 0..<scale {
                            out[o + dx] = val
                        }
                    }
                }
            }
        }

        let data = Data(out)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: ow,
            height: oh,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: ow,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: - Text Cleanup & Plausibility

    nonisolated static func containsCJK(_ s: String) -> Bool {
        let range = NSRange(s.startIndex..., in: s)
        return cjkRE.firstMatch(in: s, range: range) != nil
    }

    nonisolated static func joinRowWords(_ words: [OCRBoxWord], lineH: Double) -> String {
        let sorted = words
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.x < $1.x }
        guard !sorted.isEmpty else { return "" }
        let isCjk = sorted.contains { containsCJK($0.text) }

        var gaps: [Double] = []
        if sorted.count > 1 {
            for i in 1..<sorted.count {
                let prev = sorted[i - 1]
                let cur = sorted[i]
                let g = cur.x - (prev.x + prev.w)
                if g > 0 { gaps.append(g) }
            }
        }
        gaps.sort()
        let medGap = gaps.isEmpty ? 0.0 : gaps[gaps.count / 2]
        let absThresh = max(2.0, (lineH > 0 ? lineH : 20.0) * 0.32)
        let gapThresh = (gaps.count >= 3 && medGap > 0) ? min(absThresh, medGap * 0.58) : absThresh

        var out = sorted[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        if sorted.count > 1 {
            for i in 1..<sorted.count {
                let prev = sorted[i - 1]
                let cur = sorted[i]
                let prevT = prev.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let curT = cur.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let gap = cur.x - (prev.x + prev.w)
                let tight = !isCjk
                    && gap < gapThresh
                    && prevT.count >= 2 && curT.count >= 2
                    && matches(endsLatinLetterRE, in: prevT)
                    && matches(startsLowerLatinRE, in: curT)
                if isCjk || tight {
                    out += curT
                } else {
                    out += " " + curT
                }
            }
        }
        return out
    }

    /// Merges Vision observations that lie on the same visual text row BEFORE filtering short fragments,
    /// so a lone leading `"I"` stays attached to the rest of the sentence.
    nonisolated static func mergeSameRowLines(_ arr: [OCRBoxLine]) -> [OCRBoxLine] {
        var withBox = arr.map { l -> OCRBoxLine in
            OCRBoxLine(
                text: l.text.trimmingCharacters(in: .whitespacesAndNewlines),
                x: l.x,
                y: l.y,
                w: l.w,
                h: l.h > 0 ? l.h : 1.0,
                words: (l.words?.isEmpty == false) ? l.words : nil
            )
        }.filter { !$0.text.isEmpty }

        withBox.sort { a, b in
            let ay = a.y + a.h / 2.0
            let by = b.y + b.h / 2.0
            if abs(ay - by) > 0.001 { return ay < by }
            return a.x < b.x
        }

        struct RowAccum {
            var items: [OCRBoxLine]
            var x: Double
            var y: Double
            var x2: Double
            var y2: Double
            var h: Double
        }

        var rows: [RowAccum] = []
        for item in withBox {
            let ic = item.y + item.h / 2.0
            var targetIdx: Int?
            for idx in rows.indices {
                let r = rows[idx]
                let rc = r.y + r.h / 2.0
                let overlap = min(r.y + r.h, item.y + item.h) - max(r.y, item.y)
                let minH = min(r.h, item.h)
                let maxH = max(r.h, item.h)
                if abs(ic - rc) <= maxH * 0.55 || (minH > 0 && overlap >= minH * 0.4) {
                    targetIdx = idx
                    break
                }
            }
            if let idx = targetIdx {
                rows[idx].items.append(item)
                rows[idx].x = min(rows[idx].x, item.x)
                rows[idx].y = min(rows[idx].y, item.y)
                rows[idx].x2 = max(rows[idx].x2, item.x + item.w)
                rows[idx].y2 = max(rows[idx].y2, item.y + item.h)
                rows[idx].h = max(rows[idx].h, item.h)
            } else {
                rows.append(RowAccum(
                    items: [item],
                    x: item.x,
                    y: item.y,
                    x2: item.x + item.w,
                    y2: item.y + item.h,
                    h: item.h
                ))
            }
        }

        return rows.map { r in
            let sortedItems = r.items.sorted { $0.x < $1.x }
            let hasWords = sortedItems.allSatisfy { ($0.words?.isEmpty == false) }
            let joined: String
            if hasWords {
                let allWords = sortedItems.flatMap { $0.words ?? [] }
                joined = joinRowWords(allWords, lineH: r.h)
            } else {
                let isCjk = sortedItems.contains { containsCJK($0.text) }
                joined = sortedItems.map(\.text).joined(separator: isCjk ? "" : " ")
            }
            return OCRBoxLine(text: joined, x: r.x, y: r.y, w: r.x2 - r.x, h: r.h, words: nil)
        }
    }

    /// Cleans OCR observations (exact port of `cleanOcrText` in `docs/desktop-reference/ocr-core.js`).
    nonisolated static func cleanOcrText(_ lines: [OCRBoxLine]) -> String {
        let arr = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !arr.isEmpty else { return "" }

        let mergedRows = mergeSameRowLines(arr)
        let maxH = mergedRows.map { $0.h > 0 ? $0.h : 1.0 }.max() ?? 1.0

        let kept = mergedRows
            .filter { ($0.h > 0 ? $0.h : 1.0) >= maxH * 0.45 }
            .filter { line in
                countMatches(letterOrDigitRE, in: line.text) >= 2 || containsCJK(line.text)
            }
            .sorted { $0.y < $1.y }

        guard !kept.isEmpty else { return "" }
        let isCjk = kept.contains { containsCJK($0.text) }
        var s = kept.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: isCjk ? "" : " ")

        s = replace(pipeRE, in: s, with: "I")
        s = replace(curlySingleRE, in: s, with: "'")
        s = replace(curlyDoubleRE, in: s, with: "\"")
        s = replace(umlautAposRE, in: s, with: "$1'$2")
        s = replace(spaceApos1RE, in: s, with: "'$1")
        s = replace(spaceApos2RE, in: s, with: "$1'$2")
        s = replace(spaceBeforePunctRE, in: s, with: "$1")
        s = replace(spaceAfterPunctRE, in: s, with: "$1 ")
        s = replace(periodBeforeLowerRE, in: s, with: ",$1")
        s = replace(leadJunkRE, in: s, with: "")
        s = replace(trailJunkRE, in: s, with: "")
        s = replace(multiSpaceRE, in: s, with: " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        // Common OCR confusions inside English words
        s = replace(zeroBeforeLowerRE, in: s, with: "O")
        s = replace(zeroAfterLowerRE, in: s, with: "o")
        s = replace(lBeforeImRE, in: s, with: "I")
        return s
    }

    nonisolated static func isPlausibleSubtitle(_ s: String, lang: String = "auto") -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if containsCJK(t) {
            return countMatches(cjkStrictRE, in: t) >= 2
        }
        let chars = replace(multiSpaceRE, in: t, with: "")
        guard chars.count >= 3 else { return false }
        let letters = countMatches(letterRE, in: chars)
        guard letters >= 3 else { return false }
        if Double(letters) / Double(chars.count) < 0.6 { return false }
        let words = t.components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { matches(twoLetterWordRE, in: $0) }
        guard !words.isEmpty else { return false }
        if matches(shortAsciiRE, in: t) { return false }
        if lang == "en" || lang == "auto" {
            if matches(asciiOnlyRE, in: t) && !words.contains(where: { matches(vowelRE, in: $0) }) {
                return false
            }
            if matches(repeatRunRE, in: chars) {
                return false
            }
        }
        return true
    }

    // MARK: - Similarity & Levenshtein

    nonisolated static func normForCompare(_ s: String) -> String {
        replace(nonAlphaNumRE, in: s.lowercased(), with: "")
    }

    nonisolated static func levenshtein(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let aChars = Array(a.unicodeScalars)
        let bChars = Array(b.unicodeScalars)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var prev = Array(0...bChars.count)
        var cur = [Int](repeating: 0, count: bChars.count + 1)
        for i in 1...aChars.count {
            cur[0] = i
            for j in 1...bChars.count {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, min(cur[j - 1] + 1, prev[j - 1] + cost))
            }
            swap(&prev, &cur)
        }
        return prev[bChars.count]
    }

    nonisolated static func textSimilarity(_ a: String, _ b: String) -> Double {
        let x = normForCompare(a)
        let y = normForCompare(b)
        if x.isEmpty && y.isEmpty { return 1.0 }
        if x.isEmpty || y.isEmpty { return 0.0 }
        let maxLen = max(x.unicodeScalars.count, y.unicodeScalars.count)
        return 1.0 - Double(levenshtein(x, y)) / Double(max(1, maxLen))
    }

    // MARK: - Merging & Packet Snapping

    /// Combines bottom-band cues with top-band cues. Top cues are dropped if static > 10 s,
    /// fewer than 2 words (non-CJK), or overlapping any bottom cue.
    nonisolated static func mergeBandCues(bottom: [OCRCue], top: [OCRCue]) -> [OCRCue] {
        var out = bottom
        for c in top {
            if c.end - c.start > 10.0 { continue }
            let wordCount = c.text.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount < 2 && !containsCJK(c.text) { continue }
            let overlaps = bottom.contains { b in b.start < c.end - 0.1 && c.start < b.end - 0.1 }
            if !overlaps {
                var topCue = c
                topCue.isTop = true
                out.append(topCue)
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Snaps OCR cue boundaries to the nearest image-subtitle packet times (PGS/VobSub).
    nonisolated static func snapCuesToPackets(_ cues: [OCRCue], packets: [SubtitlePacketTime], tol: Double = 0.35) -> [OCRCue] {
        guard !packets.isEmpty else { return cues }
        let sortedPkts = packets.sorted { $0.t < $1.t }
        let times = sortedPkts.map(\.t)

        func nearest(_ t: Double) -> Double? {
            var best: Double?
            var bestDist = Double.greatestFiniteMagnitude
            for x in times {
                let d = abs(x - t)
                if d < bestDist {
                    bestDist = d
                    best = x
                }
            }
            return bestDist <= tol ? best : nil
        }

        return cues.map { c in
            let s = nearest(c.start)
            let effStart = s ?? c.start
            var e: Double?
            for x in times where x > effStart + 0.05 {
                if abs(x - c.end) <= tol {
                    e = x
                    break
                }
            }
            if e == nil, let sVal = s,
               let pk = sortedPkts.first(where: { abs($0.t - sVal) < 0.0005 }),
               pk.dur > 0.2,
               abs(sVal + pk.dur - c.end) <= 1.0 {
                e = sVal + pk.dur
            }
            let finalStart = (effStart * 1000.0).rounded() / 1000.0
            let finalEnd = max(finalStart + 0.2, (((e ?? c.end) * 1000.0).rounded() / 1000.0))
            return OCRCue(start: finalStart, end: finalEnd, text: c.text, isTop: c.isTop)
        }
    }

    // MARK: - Regex Utilities

    private nonisolated static func replace(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        let range = NSRange(s.startIndex..., in: s)
        return re.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }

    private nonisolated static func matches(_ re: NSRegularExpression, in s: String) -> Bool {
        let range = NSRange(s.startIndex..., in: s)
        return re.firstMatch(in: s, range: range) != nil
    }

    private nonisolated static func countMatches(_ re: NSRegularExpression, in s: String) -> Int {
        let range = NSRange(s.startIndex..., in: s)
        return re.numberOfMatches(in: s, range: range)
    }
}

// MARK: - CueTracker (ported from docs/desktop-reference/ocr-core.js)

/// Tracks frame-by-frame OCR observations across time, skips OCR while the mask signature is
/// unchanged, votes for the highest-confidence text reading, merges flicker, and drops static
/// watermarks / channel bugs lasting > 10 s.
final class OCRCueTracker {
    private struct ActiveCue {
        var start: Double
        var lastT: Double
        var votes: [String: Double]
        var best: String
        var sig: [UInt16]
    }

    let minDur: Double
    let maxDur: Double
    let mergeSim: Double
    let sigThreshold: Double
    let isTopBand: Bool
    let onCue: ((OCRCue) -> Void)?

    private var cur: ActiveCue?
    private var prevT: Double?
    private var junkSig: [UInt16]?
    private var staticJunkTexts: Set<String> = []
    private(set) var cues: [OCRCue] = []

    init(
        minDur: Double = 0.3,
        maxDur: Double = 10.0,
        mergeSim: Double = 0.72,
        sigThreshold: Double = 0.16,
        isTopBand: Bool = false,
        onCue: ((OCRCue) -> Void)? = nil
    ) {
        self.minDur = minDur
        self.maxDur = maxDur
        self.mergeSim = mergeSim
        self.sigThreshold = sigThreshold
        self.isTopBand = isTopBand
        self.onCue = onCue
    }

    var hasActiveCue: Bool { cur != nil }

    func sameAsCurrent(_ sig: [UInt16]) -> Bool {
        guard let cur else { return false }
        return OCRCore.sigDiff(sig, cur.sig) < sigThreshold
    }

    func sameAsJunk(_ sig: [UInt16]) -> Bool {
        guard let junkSig else { return false }
        return OCRCore.sigDiff(sig, junkSig) < sigThreshold
    }

    func isKnownStaticJunk(_ text: String) -> Bool {
        let norm = OCRCore.normForCompare(text)
        return !norm.isEmpty && staticJunkTexts.contains(norm)
    }

    func gap(at t: Double, junkSig: [UInt16]? = nil) {
        if let cur {
            finalize(end: (cur.lastT + t) / 2.0)
        }
        self.junkSig = junkSig
        prevT = t
    }

    func extend(at t: Double, sig: [UInt16]?) {
        guard var c = cur else { return }
        // Drop static logos / watermarks / channel bugs immediately once > maxDur (10 s)
        if t - c.start > maxDur {
            let norm = OCRCore.normForCompare(c.best)
            if !norm.isEmpty { staticJunkTexts.insert(norm) }
            self.junkSig = sig ?? c.sig
            self.cur = nil
            self.prevT = t
            return
        }
        c.lastT = t
        if let sig { c.sig = sig }
        cur = c
        prevT = t
    }

    /// Feeds a recognized text reading at time `t`. Returns true when a brand-new cue started.
    @discardableResult
    func text(at t: Double, text: String, sig: [UInt16], confidence: Double = 1.0) -> Bool {
        if isKnownStaticJunk(text) {
            gap(at: t, junkSig: sig)
            return false
        }
        junkSig = nil
        if var c = cur, OCRCore.textSimilarity(text, c.best) >= mergeSim {
            if t - c.start > maxDur {
                let norm = OCRCore.normForCompare(c.best)
                if !norm.isEmpty { staticJunkTexts.insert(norm) }
                junkSig = sig
                cur = nil
                prevT = t
                return false
            }
            c.votes[text, default: 0] += confidence
            c.best = bestOf(c.votes)
            c.lastT = t
            c.sig = sig
            cur = c
            prevT = t
            return false
        }
        if let c = cur {
            let endT = prevT != nil ? (c.lastT + t) / 2.0 : t
            finalize(end: endT)
        }
        let start = prevT != nil ? (prevT! + t) / 2.0 : t
        cur = ActiveCue(start: start, lastT: t, votes: [text: confidence], best: text, sig: sig)
        prevT = t
        return true
    }

    /// Time before which every cue is final (used as `processedUntil`).
    func safeUntil(scannedT: Double) -> Double {
        if let cur {
            return max(0, cur.start - 0.01)
        }
        return scannedT
    }

    func flush(tEnd: Double? = nil) {
        if let cur {
            finalize(end: tEnd ?? (cur.lastT + 0.1))
        }
    }

    func reset() {
        cur = nil
        prevT = nil
        junkSig = nil
        cues.removeAll()
    }

    private func bestOf(_ votes: [String: Double]) -> String {
        var best = ""
        var bv = -1.0
        for (txt, v) in votes {
            if v > bv || (v == bv && txt.count > best.count) {
                best = txt
                bv = v
            }
        }
        return best
    }

    private func finalize(end: Double) {
        guard let c = cur else { return }
        cur = nil
        let dur = end - c.start
        if dur > maxDur {
            let norm = OCRCore.normForCompare(c.best)
            if !norm.isEmpty { staticJunkTexts.insert(norm) }
            return
        }
        if dur < minDur { return }
        if isTopBand {
            let wordCount = c.best.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount < 2 && !OCRCore.containsCJK(c.best) { return }
        }
        let roundedStart = (max(0, c.start) * 1000.0).rounded() / 1000.0
        let roundedEnd = (max(roundedStart + 0.1, end) * 1000.0).rounded() / 1000.0
        let cue = OCRCue(start: roundedStart, end: roundedEnd, text: c.best, isTop: isTopBand)
        if let last = cues.last,
           cue.start - last.end < 0.6,
           OCRCore.textSimilarity(cue.text, last.text) >= mergeSim {
            cues[cues.count - 1].end = cue.end
            return
        }
        cues.append(cue)
        onCue?(cue)
    }
}
