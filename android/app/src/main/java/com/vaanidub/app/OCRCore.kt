package com.vaanidub.app

import android.graphics.Bitmap
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

data class OCRRect(val x: Int, val y: Int, val w: Int, val h: Int)
data class OCRRowBand(var y0: Int, var y1: Int)

enum class OCRMaskMode {
    OUTLINED, // White/yellow text with dark outline/shadow
    BRIGHT,   // Bright bitmap subtitles on transparent/black background (PGS/VobSub)
}

class OCRTextMask(
    val mask: ByteArray,
    var count: Int,
    var bbox: OCRRect?,
    val width: Int,
    val height: Int,
    var rows: List<OCRRowBand> = emptyList(),
    val colour: String = "white",
)

data class OCRBoxWord(val text: String, val x: Double, val w: Double)

data class OCRBoxLine(
    val text: String,
    val x: Double,
    val y: Double,
    val w: Double,
    val h: Double,
    val words: List<OCRBoxWord>? = null,
)

data class OCRCue(
    val start: Double,
    var end: Double,
    val text: String,
    val isTop: Boolean = false,
)

data class SubtitlePacketTime(
    val t: Double,
    val dur: Double,
    val size: Int,
)

/**
 * Pure Kotlin port of docs/desktop-reference/ocr-core.js:
 * - subtitle-text mask (outlined white/yellow or bright PGS bitmap)
 * - row filtering & cheap 8x8 change signature so OCR only runs when band changes
 * - black-on-white antialiased OCR image generation
 * - same-row merging (keeps leading lone "I"), punctuation/quote fixes, garbage/watermark filter
 * - CueTracker (votes for best reading, merges flickers, drops >10s static logos)
 * - packet snapping for PGS/VobSub tracks
 */
object OCRCore {
    private val cjkRe = Regex("""[\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF]""")
    private val devanagariRe = Regex("""[\u0900-\u097F]""")
    private val letterOrDigitRe = Regex("""[\p{L}\p{N}]""")
    private val letterRe = Regex("""\p{L}""")
    private val word2LetterRe = Regex("""\p{L}{2,}""")
    private val nonAlphaNumRe = Regex("""[^\p{L}\p{N}]+""")
    private val apostropheMisreadRe = Regex("""([A-Za-z])[üÜ](t|s|re|ll|ve|m|d)\b""", RegexOption.IGNORE_CASE)
    private val spaceBeforeApostropheRe = Regex("""\s+'\s*(t|s|re|ll|ve|m|d)\b""", RegexOption.IGNORE_CASE)
    private val wordSpaceApostropheRe = Regex("""(\w)\s+'(t|s|re|ll|ve|m|d)\b""", RegexOption.IGNORE_CASE)
    private val spaceBeforePunctRe = Regex("""\s+([,.!?;:])""")
    private val punctNoSpaceAlphaRe = Regex("""([,.!?;:])(?=[A-Za-z])""")
    private val periodBeforeLowerRe = Regex("""(?<!\.)\.(\s+[a-z])""")
    private val leadingDecorRe = Regex("""^[\s\-–—_~•·*=+<>]+""")
    private val trailingDecorRe = Regex("""[\s\-–—_~•·*=+<>]+$""")
    private val multiSpaceRe = Regex("""\s+""")
    private val zeroBeforeLowerRe = Regex("""\b0(?=[a-z])""")
    private val zeroAfterLowerRe = Regex("""(?<=[a-z])0\b""")
    private val lowerLBeforeImRe = Regex("""\bl(?=['’]m\b)""")
    private val shortLatinRe = Regex("""^[a-z]{1,3}$""", RegexOption.IGNORE_CASE)
    private val asciiOnlyRe = Regex("""^[\u0000-\u007F]+$""")
    private val vowelRe = Regex("""[aeiouyAEIOUY]""")
    private val repeatedCharRe = Regex("""(.)\1{4,}""")

    fun containsCjk(s: String): Boolean = cjkRe.containsMatchIn(s)
    fun containsDevanagari(s: String): Boolean = devanagariRe.containsMatchIn(s)

    /** Builds binary subtitle mask from Android ARGB_8888 pixel array. */
    fun buildTextMask(
        argb: IntArray,
        w: Int,
        h: Int,
        frameH: Int = 720,
        mode: OCRMaskMode = OCRMaskMode.OUTLINED,
        radius: Int? = null,
        allowYellow: Boolean = true,
    ): OCRTextMask {
        val n = w * h
        val mask = ByteArray(n)
        if (n <= 0 || argb.size < n) return OCRTextMask(mask, 0, null, w, h)

        var count = 0
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1

        if (mode == OCRMaskMode.BRIGHT) {
            for (i in 0 until n) {
                val px = argb[i]
                val a = (px ushr 24) and 0xFF
                if (a < 64) continue
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                val lum = (r * 299 + g * 587 + b * 114) / 1000
                if (lum >= 115) {
                    mask[i] = 1
                    count++
                    val x = i % w
                    val y = i / w
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                }
            }
            val bb = if (count > 0) OCRRect(minX, minY, maxX - minX + 1, maxY - minY + 1) else null
            return OCRTextMask(mask, count, bb, w, h)
        }

        val rad = max(2, radius ?: max(3, (frameH * 0.006).roundToInt()))
        val dark = ByteArray(n)
        val cand = ByteArray(n)
        for (i in 0 until n) {
            val px = argb[i]
            val r = (px ushr 16) and 0xFF
            val g = (px ushr 8) and 0xFF
            val b = px and 0xFF
            val mx = max(r, max(g, b))
            val mn = min(r, min(g, b))
            val lum = (r * 299 + g * 587 + b * 114) / 1000
            if (lum <= 72) {
                dark[i] = 1
            } else if (mn >= 165 && mx - mn <= 80) {
                cand[i] = 1 // white / light grey text
            } else if (allowYellow && r >= 175 && g >= 150 && b <= 125 && r - b >= 90 && abs(r - g) <= 70) {
                cand[i] = 2 // yellow text
            }
        }

        // Integral image of dark pixels for O(1) dark-outline neighborhood check
        val w1 = w + 1
        val integ = IntArray(w1 * (h + 1))
        for (y in 0 until h) {
            var rowSum = 0
            val rowOff = y * w
            val iOff = (y + 1) * w1
            val iPrev = y * w1
            for (x in 0 until w) {
                rowSum += dark[rowOff + x].toInt()
                integ[iOff + x + 1] = integ[iPrev + x + 1] + rowSum
            }
        }

        var whiteCount = 0
        var yellowCount = 0
        val near = ByteArray(n)
        for (y in 0 until h) {
            val y0 = max(0, y - rad)
            val y1 = min(h - 1, y + rad)
            val r1 = (y1 + 1) * w1
            val r0 = y0 * w1
            val rowOff = y * w
            for (x in 0 until w) {
                val i = rowOff + x
                val c = cand[i]
                if (c.toInt() == 0) continue
                val x0 = max(0, x - rad)
                val x1 = min(w - 1, x + rad)
                val s = integ[r1 + x1 + 1] - integ[r0 + x1 + 1] - integ[r1 + x0] + integ[r0 + x0]
                if (s > 0) {
                    near[i] = c
                    if (c.toInt() == 1) whiteCount++ else yellowCount++
                }
            }
        }

        val want: Byte = if (yellowCount > whiteCount * 2.5 && yellowCount > 80) 2 else 1
        for (i in 0 until n) {
            if (near[i] != want) continue
            mask[i] = 1
            count++
            val x = i % w
            val y = i / w
            if (x < minX) minX = x
            if (x > maxX) maxX = x
            if (y < minY) minY = y
            if (y > maxY) maxY = y
        }
        val bb = if (count > 0) OCRRect(minX, minY, maxX - minX + 1, maxY - minY + 1) else null
        return OCRTextMask(mask, count, bb, w, h, colour = if (want.toInt() == 2) "yellow" else "white")
    }

    /** Keeps only horizontal rows dense enough to be subtitle text; zeroes isolated noise specks in-place. */
    fun cleanMaskRows(m: OCRTextMask, minRowPixels: Int = 6, minLineH: Int = 6): OCRTextMask {
        val w = m.width
        val h = m.height
        val mask = m.mask
        val rowCnt = IntArray(h)
        for (y in 0 until h) {
            var c = 0
            val off = y * w
            for (x in 0 until w) c += mask[off + x].toInt()
            rowCnt[y] = c
        }
        val rows = ArrayList<OCRRowBand>()
        var y = 0
        while (y < h) {
            if (rowCnt[y] < minRowPixels) { y++; continue }
            var y1 = y
            while (y1 + 1 < h && rowCnt[y1 + 1] >= minRowPixels) y1++
            rows.add(OCRRowBand(y, y1))
            y = y1 + 1
        }
        val merged = ArrayList<OCRRowBand>()
        for (r in rows) {
            val last = merged.lastOrNull()
            if (last != null && r.y0 - last.y1 <= 4) last.y1 = r.y1
            else merged.add(r.copy())
        }
        val keep = merged.filter { it.y1 - it.y0 + 1 >= minLineH }
        val keepRow = BooleanArray(h)
        for (r in keep) for (yy in r.y0..r.y1) keepRow[yy] = true

        var count = 0
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for (yy in 0 until h) {
            val off = yy * w
            if (!keepRow[yy]) {
                mask.fill(0, off, off + w)
                continue
            }
            for (x in 0 until w) {
                if (mask[off + x].toInt() == 0) continue
                count++
                if (x < minX) minX = x
                if (x > maxX) maxX = x
                if (yy < minY) minY = yy
                if (yy > maxY) maxY = yy
            }
        }
        m.count = count
        m.bbox = if (count > 0) OCRRect(minX, minY, maxX - minX + 1, maxY - minY + 1) else null
        m.rows = keep
        return m
    }

    /** Compact cell-count grid signature for fast frame-change detection. */
    fun maskSignature(m: OCRTextMask, cell: Int = 8): IntArray {
        val w = m.width
        val h = m.height
        val gw = (w + cell - 1) / cell
        val gh = (h + cell - 1) / cell
        val sig = IntArray(gw * gh)
        val mask = m.mask
        for (y in 0 until h) {
            val gy = y / cell
            val off = y * w
            val gOff = gy * gw
            for (x in 0 until w) {
                if (mask[off + x].toInt() != 0) sig[gOff + (x / cell)]++
            }
        }
        return sig
    }

    fun sigDiff(a: IntArray?, b: IntArray?): Double {
        if (a == null || b == null || a.size != b.size) return 1.0
        var d = 0L
        var s = 0L
        for (i in a.indices) {
            d += abs(a[i] - b[i])
            s += a[i] + b[i]
        }
        return if (s > 0L) d.toDouble() / s.toDouble() else 0.0
    }

    /**
     * Renders a cropped, padded, upscaled black-text-on-white-background Bitmap for ML Kit OCR,
     * preserving smooth font antialiasing inside the 1-px dilated mask when [argb] is supplied.
     */
    fun maskToOcrBitmap(
        m: OCRTextMask,
        argb: IntArray? = null,
        pad: Int = 14,
        minLinePx: Int = 34,
    ): Bitmap? {
        val bb = m.bbox ?: return null
        val w = m.width
        val h = m.height
        val mask = m.mask
        val x0 = max(0, bb.x - pad)
        val y0 = max(0, bb.y - pad)
        val x1 = min(w - 1, bb.x + bb.w - 1 + pad)
        val y1 = min(h - 1, bb.y + bb.h - 1 + pad)
        val cw = x1 - x0 + 1
        val ch = y1 - y0 + 1
        if (cw < 4 || ch < 4) return null

        val lineH = m.rows.maxOfOrNull { it.y1 - it.y0 + 1 } ?: bb.h
        val scale = if (lineH < minLinePx) min(3, ceil(minLinePx.toDouble() / max(1, lineH)).toInt()) else 1
        val ow = cw * scale
        val oh = ch * scale
        if (ow > 4096 || oh > 2048) return null

        val pixels = IntArray(ow * oh) { 0xFFFFFFFF.toInt() }
        for (y in 0 until ch) {
            val sy = y0 + y
            val srcOff = sy * w + x0
            for (x in 0 until cw) {
                val sx = x0 + x
                val v: Int
                if (argb != null) {
                    val inMask = mask[srcOff + x].toInt() != 0 ||
                        (sx > 0 && mask[srcOff + x - 1].toInt() != 0) ||
                        (sx + 1 < w && mask[srcOff + x + 1].toInt() != 0) ||
                        (sy > 0 && mask[srcOff + x - w].toInt() != 0) ||
                        (sy + 1 < h && mask[srcOff + x + w].toInt() != 0)
                    if (!inMask) continue
                    val px = argb[sy * w + sx]
                    val r = (px ushr 16) and 0xFF
                    val g = (px ushr 8) and 0xFF
                    val b = px and 0xFF
                    val lum = (r * 299 + g * 587 + b * 114) / 1000
                    v = (255 - lum).coerceIn(0, 255)
                } else {
                    if (mask[srcOff + x].toInt() == 0) continue
                    v = 0
                }
                val color = (0xFF shl 24) or (v shl 16) or (v shl 8) or v
                if (scale == 1) {
                    pixels[y * ow + x] = color
                } else {
                    for (dy in 0 until scale) {
                        val o = (y * scale + dy) * ow + x * scale
                        for (dx in 0 until scale) pixels[o + dx] = color
                    }
                }
            }
        }
        return Bitmap.createBitmap(pixels, ow, oh, Bitmap.Config.ARGB_8888)
    }

    fun joinRowWords(words: List<OCRBoxWord>, lineH: Double): String {
        val sorted = words.filter { it.text.isNotBlank() }.sortedBy { it.x }
        if (sorted.isEmpty()) return ""
        val isCjk = sorted.any { containsCjk(it.text) }
        val gaps = ArrayList<Double>()
        for (i in 1 until sorted.size) {
            val g = sorted[i].x - (sorted[i - 1].x + sorted[i - 1].w)
            if (g > 0) gaps.add(g)
        }
        gaps.sort()
        val medGap = if (gaps.isNotEmpty()) gaps[gaps.size / 2] else 0.0
        val absThresh = max(2.0, (if (lineH > 0) lineH else 20.0) * 0.32)
        val gapThresh = if (gaps.size >= 3 && medGap > 0) min(absThresh, medGap * 0.58) else absThresh

        val sb = StringBuilder(sorted[0].text.trim())
        for (i in 1 until sorted.size) {
            val prev = sorted[i - 1]
            val cur = sorted[i]
            val prevT = prev.text.trim()
            val curT = cur.text.trim()
            val gap = cur.x - (prev.x + prev.w)
            val tight = !isCjk && gap < gapThresh &&
                prevT.length >= 2 && curT.length >= 2 &&
                prevT.last().isLetter() && prevT.last().code < 128 &&
                curT.first() in 'a'..'z'
            if (!isCjk && !tight) sb.append(' ')
            sb.append(curT)
        }
        return sb.toString()
    }

    private class RowAccum(
        val items: MutableList<OCRBoxLine>,
        var x: Double,
        var y: Double,
        var x2: Double,
        var y2: Double,
        var h: Double,
    )

    fun mergeSameRowLines(arr: List<OCRBoxLine>): List<OCRBoxLine> {
        val withBox = arr.map {
            it.copy(text = it.text.trim(), h = if (it.h > 0) it.h else 1.0)
        }.sortedWith(compareBy<OCRBoxLine> { it.y + it.h / 2.0 }.thenBy { it.x })

        val rows = ArrayList<RowAccum>()
        for (item in withBox) {
            val ic = item.y + item.h / 2.0
            var target: RowAccum? = null
            for (r in rows) {
                val rc = r.y + r.h / 2.0
                val overlap = min(r.y + r.h, item.y + item.h) - max(r.y, item.y)
                val minH = min(r.h, item.h)
                val maxH = max(r.h, item.h)
                if (abs(ic - rc) <= maxH * 0.55 || (minH > 0 && overlap >= minH * 0.4)) {
                    target = r
                    break
                }
            }
            if (target == null) {
                rows.add(RowAccum(mutableListOf(item), item.x, item.y, item.x + item.w, item.y + item.h, item.h))
            } else {
                target.items.add(item)
                target.x = min(target.x, item.x)
                target.y = min(target.y, item.y)
                target.x2 = max(target.x2, item.x + item.w)
                target.y2 = max(target.y2, item.y + item.h)
                target.h = max(target.h, item.h)
            }
        }

        return rows.map { r ->
            r.items.sortBy { it.x }
            val hasWords = r.items.all { !it.words.isNullOrEmpty() }
            val joined = if (hasWords) {
                joinRowWords(r.items.flatMap { it.words!! }, r.h)
            } else {
                val isCjk = r.items.any { containsCjk(it.text) }
                r.items.joinToString(if (isCjk) "" else " ") { it.text }
            }
            OCRBoxLine(joined, r.x, r.y, r.x2 - r.x, r.h)
        }
    }

    fun cleanOcrText(lines: List<OCRBoxLine>): String {
        val arr = lines.filter { it.text.isNotBlank() }
        if (arr.isEmpty()) return ""
        // Merge same-row blocks BEFORE filtering short fragments so a lone "I" is preserved.
        val mergedRows = mergeSameRowLines(arr)
        val maxH = mergedRows.maxOfOrNull { max(1.0, it.h) } ?: 1.0
        val kept = mergedRows
            .filter { max(1.0, it.h) >= maxH * 0.45 }
            .filter { letterOrDigitRe.findAll(it.text).count() >= 2 || containsCjk(it.text) }
            .sortedBy { it.y }
        if (kept.isEmpty()) return ""

        val isCjk = kept.any { containsCjk(it.text) }
        var s = kept.joinToString(if (isCjk) "" else " ") { it.text.trim() }
        s = s.replace('|', 'I').replace('¦', 'I')
            .replace('‘', '\'').replace('’', '\'').replace('`', '\'').replace('´', '\'')
            .replace('“', '"').replace('”', '"').replace('„', '"')
        s = apostropheMisreadRe.replace(s, "$1'$2")
        s = spaceBeforeApostropheRe.replace(s, "'$1")
        s = wordSpaceApostropheRe.replace(s, "$1'$2")
        s = spaceBeforePunctRe.replace(s, "$1")
        s = punctNoSpaceAlphaRe.replace(s, "$1 ")
        // Period followed by a lowercase word becomes a comma
        s = periodBeforeLowerRe.replace(s, ",$1")
        s = leadingDecorRe.replace(s, "")
        s = trailingDecorRe.replace(s, "")
        s = multiSpaceRe.replace(s, " ").trim()
        // Common OCR confusions inside English words
        s = zeroBeforeLowerRe.replace(s, "O")
        s = zeroAfterLowerRe.replace(s, "o")
        s = lowerLBeforeImRe.replace(s, "I")
        return s
    }

    fun isPlausibleSubtitle(s: String, lang: String = "auto"): Boolean {
        val t = s.trim()
        if (t.isEmpty()) return false
        if (containsCjk(t)) return cjkRe.findAll(t).count() >= 2
        if (containsDevanagari(t)) return devanagariRe.findAll(t).count() >= 2
        val chars = t.replace(multiSpaceRe, "")
        if (chars.length < 3) return false
        val letters = letterRe.findAll(chars).count()
        if (letters < 3) return false
        if (letters.toDouble() / chars.length < 0.6) return false
        val words = t.split(multiSpaceRe).filter { word2LetterRe.containsMatchIn(it) }
        if (words.isEmpty()) return false
        if (shortLatinRe.matches(t)) return false
        if (lang == "en" || lang == "auto") {
            if (asciiOnlyRe.matches(t) && words.none { vowelRe.containsMatchIn(it) }) return false
            if (repeatedCharRe.containsMatchIn(chars)) return false
        }
        return true
    }

    fun normForCompare(s: String): String = nonAlphaNumRe.replace(s.lowercase(), "")

    fun levenshtein(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        var prev = IntArray(b.length + 1) { it }
        var cur = IntArray(b.length + 1)
        for (i in 1..a.length) {
            cur[0] = i
            val ca = a[i - 1]
            for (j in 1..b.length) {
                val cost = if (ca == b[j - 1]) 0 else 1
                cur[j] = min(min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + cost)
            }
            val tmp = prev; prev = cur; cur = tmp
        }
        return prev[b.length]
    }

    fun textSimilarity(a: String, b: String): Double {
        val x = normForCompare(a)
        val y = normForCompare(b)
        if (x.isEmpty() && y.isEmpty()) return 1.0
        if (x.isEmpty() || y.isEmpty()) return 0.0
        return 1.0 - levenshtein(x, y).toDouble() / max(x.length, y.length).toDouble()
    }

    /** Combines bottom-band and top-band cues (top cues kept only where bottom band is silent & non-logo). */
    fun mergeBandCues(bottom: List<OCRCue>, top: List<OCRCue>): List<OCRCue> {
        val out = ArrayList<OCRCue>(bottom.size + top.size)
        out.addAll(bottom)
        for (c in top) {
            if (c.end - c.start > 10.0) continue
            if (c.text.split(multiSpaceRe).size < 2 && !containsCjk(c.text)) continue
            val overlaps = bottom.any { b -> b.start < c.end - 0.1 && c.start < b.end - 0.1 }
            if (!overlaps) out.add(c.copy(isTop = true))
        }
        out.sortBy { it.start }
        return out
    }

    /** Snaps OCR cue boundaries to nearest image-subtitle packet times when available. */
    fun snapCuesToPackets(cues: List<OCRCue>, pkts: List<SubtitlePacketTime>, tol: Double = 0.35): List<OCRCue> {
        if (pkts.isEmpty()) return cues
        val times = pkts.map { it.t }
        fun nearest(t: Double): Double? {
            var best: Double? = null
            var bd = Double.POSITIVE_INFINITY
            for (x in times) {
                val d = abs(x - t)
                if (d < bd) { bd = d; best = x }
            }
            return if (bd <= tol) best else null
        }
        return cues.map { c ->
            val s = nearest(c.start)
            val sEff = s ?: c.start
            var e: Double? = null
            for (x in times) {
                if (x > sEff + 0.05 && abs(x - c.end) <= tol) { e = x; break }
            }
            if (e == null && s != null) {
                val pk = pkts.firstOrNull { it.t == s }
                if (pk != null && pk.dur > 0.2 && abs(s + pk.dur - c.end) <= 1.0) e = s + pk.dur
            }
            val rs = kotlin.math.round(sEff * 1000.0) / 1000.0
            val re = kotlin.math.round((e ?: c.end) * 1000.0) / 1000.0
            c.copy(start = rs, end = re)
        }
    }
}

/**
 * Turns frame-level OCR observations into timed cues, voting for the best OCR reading
 * and dropping static watermarks/logos lasting > [maxDur] (10 s).
 */
class OCRCueTracker(
    private val minDur: Double = 0.3,
    private val maxDur: Double = 10.0,
    private val mergeSim: Double = 0.72,
    private val sigThreshold: Double = 0.16,
    private val isTopBand: Boolean = false,
) {
    private class ActiveCue(
        val start: Double,
        var lastT: Double,
        val votes: MutableMap<String, Double>,
        var best: String,
        var sig: IntArray,
    )

    private var cur: ActiveCue? = null
    private var prevT: Double? = null
    private var junkSig: IntArray? = null
    private val staticJunkTexts = HashSet<String>()
    val cues = ArrayList<OCRCue>()

    val hasActiveCue: Boolean get() = cur != null

    fun sameAsCurrent(sig: IntArray): Boolean {
        val c = cur ?: return false
        return OCRCore.sigDiff(sig, c.sig) < sigThreshold
    }

    fun sameAsJunk(sig: IntArray): Boolean {
        val j = junkSig ?: return false
        return OCRCore.sigDiff(sig, j) < sigThreshold
    }

    fun gap(t: Double, junkSig: IntArray? = null) {
        cur?.let { finalize((it.lastT + t) / 2.0) }
        this.junkSig = junkSig
        prevT = t
    }

    fun extend(t: Double, sig: IntArray?) {
        val c = cur ?: return
        c.lastT = t
        if (sig != null) c.sig = sig
        prevT = t
        // Drop static logos / watermarks / channel bugs immediately once > maxDur (10 s)
        if (t - c.start > maxDur) {
            val norm = OCRCore.normForCompare(c.best)
            if (norm.isNotEmpty()) staticJunkTexts.add(norm)
            junkSig = c.sig
            cur = null
        }
    }

    fun text(t: Double, text: String, sig: IntArray, conf: Double = 1.0): Boolean {
        val norm = OCRCore.normForCompare(text)
        if (norm.isNotEmpty() && norm in staticJunkTexts) {
            gap(t, junkSig = sig)
            return false
        }
        junkSig = null
        val c = cur
        if (c != null && OCRCore.textSimilarity(text, c.best) >= mergeSim) {
            c.votes[text] = (c.votes[text] ?: 0.0) + conf
            c.best = bestOf(c.votes)
            c.lastT = t
            c.sig = sig
            prevT = t
            if (t - c.start > maxDur) {
                if (norm.isNotEmpty()) staticJunkTexts.add(norm)
                junkSig = sig
                cur = null
            }
            return false
        }
        if (c != null) {
            finalize(if (prevT != null) (c.lastT + t) / 2.0 else t)
        }
        val start = prevT?.let { (it + t) / 2.0 } ?: t
        cur = ActiveCue(start, t, hashMapOf(text to conf), text, sig)
        prevT = t
        return true
    }

    fun safeUntil(scannedT: Double): Double = cur?.let { it.start - 0.01 } ?: scannedT

    fun flush(tEnd: Double? = null) {
        cur?.let { finalize(tEnd ?: (it.lastT + 0.1)) }
    }

    fun reset() {
        cur = null
        prevT = null
        junkSig = null
        cues.clear()
    }

    private fun bestOf(votes: Map<String, Double>): String {
        var best = ""
        var bv = -1.0
        for ((txt, v) in votes) {
            if (v > bv || (v == bv && txt.length > best.length)) {
                best = txt
                bv = v
            }
        }
        return best
    }

    private fun finalize(end: Double) {
        val c = cur ?: return
        cur = null
        val dur = end - c.start
        if (dur > maxDur) {
            val norm = OCRCore.normForCompare(c.best)
            if (norm.isNotEmpty()) staticJunkTexts.add(norm)
            return
        }
        if (dur < minDur) return
        if (isTopBand) {
            val words = c.best.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
            if (words.size < 2 && !OCRCore.containsCjk(c.best)) return
        }
        val rs = kotlin.math.round(c.start * 1000.0) / 1000.0
        val re = kotlin.math.round(end * 1000.0) / 1000.0
        val cue = OCRCue(rs, re, c.best, isTopBand)
        val last = cues.lastOrNull()
        if (last != null && cue.start - last.end < 0.6 && OCRCore.textSimilarity(cue.text, last.text) >= mergeSim) {
            last.end = cue.end
            return
        }
        cues.add(cue)
    }
}
