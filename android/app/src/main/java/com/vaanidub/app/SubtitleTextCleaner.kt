package com.vaanidub.app

/**
 * Result of cleaning a raw subtitle cue for both on-screen display and TTS/translation.
 * Tag-only SDH lines (e.g. `[MUSIC]`, `(laughs)`, `♪ lyrics ♪`) have non-empty [displayText]
 * and empty [speechText], so they appear in captions without being translated or dubbed.
 */
data class CleanedSubtitle(
    val displayText: String,
    val speechText: String,
) {
    val isTagOnly: Boolean get() = displayText.isNotEmpty() && speechText.isEmpty()
    val isEmpty: Boolean get() = displayText.isEmpty()
}

/** Metadata parsed from an ASS/SSA `[Script Info]` and `[V4+ Styles]` header. */
data class ASSMetadata(
    val playResY: Double = 288.0,
    val hasExplicitPlayResY: Boolean = false,
    val topStyles: Set<String> = emptySet(),
) {
    companion object {
        fun parse(headerText: String): ASSMetadata {
            var playResY = 288.0
            var hasExplicit = false
            val topStyles = mutableSetOf<String>()

            val lines = headerText.replace("\r\n", "\n").replace("\r", "\n").split('\n')
            var inStyles = false
            var nameCol = 0
            var alignCol = -1
            var isV4Plus = true

            for (rawLine in lines) {
                val line = rawLine.trim()
                if (line.isEmpty() || line.startsWith(";")) continue
                if (line.startsWith("[") && line.endsWith("]")) {
                    val sec = line.lowercase()
                    inStyles = sec.contains("styles")
                    isV4Plus = sec.contains("v4+")
                    continue
                }
                if (line.lowercase().startsWith("playresy:")) {
                    val v = line.substring("playresy:".length).trim().toDoubleOrNull()
                    if (v != null && v > 0) {
                        playResY = v
                        hasExplicit = true
                    }
                    continue
                }
                if (inStyles) {
                    val low = line.lowercase()
                    if (low.startsWith("format:")) {
                        val cols = line.substring("format:".length).split(',').map { it.trim().lowercase() }
                        cols.indexOf("name").takeIf { it >= 0 }?.let { nameCol = it }
                        cols.indexOf("alignment").takeIf { it >= 0 }?.let { alignCol = it }
                    } else if (low.startsWith("style:")) {
                        val fields = line.substring("style:".length).split(',').map { it.trim() }
                        if (nameCol < fields.size) {
                            val styleName = fields[nameCol].lowercase()
                            if (alignCol in fields.indices) {
                                val align = fields[alignCol].toIntOrNull()
                                if (align != null) {
                                    // ASS v4+: numpad 7/8/9 are top; legacy SSA v4: 5/6/7 are top.
                                    val isTop = if (isV4Plus) align in 7..9 else align in 5..7
                                    if (isTop) topStyles.add(styleName)
                                }
                            }
                        }
                    }
                }
            }
            return ASSMetadata(playResY, hasExplicit, topStyles)
        }
    }
}

/**
 * Unified ASS & SDH subtitle text cleanup used across all subtitle sources
 * (sidecar SRT/VTT/ASS, MKV tracks, Media3 text tracks, YouTube CC, web captions, and OCR).
 */
object SubtitleTextCleaner {
    private val vectorDrawingRe = Regex("""\{[^}]*\\p[1-9]""")
    private val assOverrideBlockRe = Regex("""\{([^}]*)\}""")
    private val topAlignNumpadRe = Regex("""\\an[789](?!\d)""")
    private val topAlignLegacyRe = Regex("""\\a[567](?!\d)""")
    private val posOrMoveRe = Regex("""\\(?:pos|move)\(\s*([+-]?\d+(?:\.\d+)?)\s*,\s*([+-]?\d+(?:\.\d+)?)""")
    private val htmlTagRe = Regex("""<[^>]+>""")
    private val bracketTagRe = Regex("""\[[^\]]*\]""")
    private val parenTagRe = Regex("""\([^)]*\)""")
    private val lyricSpanRe = Regex("""[♪♫][^♪♫]*[♪♫]""")
    private val musicSymbolRe = Regex("""[♪♫]+""")
    private val leadingLyricLineRe = Regex("""^\s*[♪♫].*$""")
    private val leadingDashRe = Regex("""^(?:>>\s*)?(?:[-–—]\s*)?""")
    private val allCapsSpeakerRe = Regex("""^[A-Z][A-Z0-9 .'\-]{0,24}:\s*""")
    private val titleSpeakerRe = Regex("""^(?:[A-Z][a-z]{1,15}\.?\s+){0,2}[A-Z][a-z]{1,15}:\s*""")
    private val multiSpaceRe = Regex("""\s+""")
    private val skipStyleTokens = setOf("top", "op", "ed", "song", "songs", "note", "notes", "kara", "typeset", "ts")

    fun isSignOrTopStyle(style: String, metadata: ASSMetadata? = null): Boolean {
        val lower = style.trim().lowercase()
        if (lower.isEmpty()) return false
        if (metadata != null && lower in metadata.topStyles) return true
        if ("sign" in lower || "title" in lower || "karaoke" in lower ||
            "watermark" in lower || "logo" in lower || "credit" in lower
        ) return true
        val tokens = lower.split(Regex("[^a-z0-9]+")).filter { it.isNotEmpty() }
        return tokens.any { it in skipStyleTokens }
    }

    fun isASSVectorDrawing(raw: String): Boolean = vectorDrawingRe.containsMatchIn(raw)

    fun hasASSTopPositioning(raw: String, metadata: ASSMetadata? = null): Boolean {
        for (block in assOverrideBlockRe.findAll(raw)) {
            val content = block.groupValues[1]
            if (topAlignNumpadRe.containsMatchIn(content)) return true
            if (topAlignLegacyRe.containsMatchIn(content)) return true
            for (pm in posOrMoveRe.findAll(content)) {
                val y = pm.groupValues[2].toDoubleOrNull() ?: continue
                val resY = when {
                    metadata != null && metadata.hasExplicitPlayResY && metadata.playResY > 0 -> metadata.playResY
                    y > 720 -> 1080.0
                    y > 288 -> 720.0
                    else -> 288.0
                }
                if (y >= 0 && (y / resY) < 0.35) return true
            }
        }
        return false
    }

    /** Cleans an ASS/SSA dialogue payload. Returns null for vector drawings, signs, titles, or top-positioned lines. */
    fun cleanASS(rawText: String, style: String? = null, metadata: ASSMetadata? = null): CleanedSubtitle? {
        if (style != null && isSignOrTopStyle(style, metadata)) return null
        if (isASSVectorDrawing(rawText)) return null
        if (hasASSTopPositioning(rawText, metadata)) return null
        var s = rawText.trim { it.isWhitespace() || it == '\u0000' }
        s = assOverrideBlockRe.replace(s, "")
        s = s.replace("\\N", "\n").replace("\\n", "\n").replace("\\h", " ")
        s = htmlTagRe.replace(s, "")
        return cleanSDH(s)
    }

    /** Cleans an SRT, VTT, or plain text subtitle payload (strips ASS/HTML tags and performs SDH cleanup). */
    fun cleanSRTorVTT(raw: String): CleanedSubtitle? {
        var s = raw.trim { it.isWhitespace() || it == '\u0000' }
        if (isASSVectorDrawing(s)) return null
        s = decodeHtmlEntities(s)
        s = assOverrideBlockRe.replace(s, "")
        s = s.replace("\\N", "\n").replace("\\n", "\n").replace("\\h", " ")
        s = htmlTagRe.replace(s, " ")
        return cleanSDH(s)
    }

    /** Cleans SDH tags (`[MUSIC]`, `(laughs)`, speaker labels `JOHN:`, and `♪` lyrics) before translation/TTS. */
    fun cleanSDH(raw: String): CleanedSubtitle? {
        val normalized = raw.replace("\r\n", "\n").replace("\r", "\n")
        val rawLines = normalized.split('\n').map { collapseSpaces(it) }.filter { it.isNotEmpty() }
        if (rawLines.isEmpty()) return null
        val displayText = collapseSpaces(rawLines.joinToString(" "))
        if (displayText.isEmpty()) return null

        val speechLines = ArrayList<String>(rawLines.size)
        for (line in rawLines) {
            var part = lyricSpanRe.replace(line, " ")
            if (leadingLyricLineRe.matches(part)) continue
            part = musicSymbolRe.replace(part, " ")
            part = bracketTagRe.replace(part, " ")
            part = parenTagRe.replace(part, " ")
            part = collapseSpaces(part)

            repeat(2) {
                val before = part
                part = leadingDashRe.replace(part, "")
                part = allCapsSpeakerRe.replace(part, "")
                part = titleSpeakerRe.replace(part, "")
                part = bracketTagRe.replace(part, " ")
                part = parenTagRe.replace(part, " ")
                part = collapseSpaces(part)
                if (part == before) return@repeat
            }

            part = part.trim { it.isWhitespace() || it == '-' || it == '–' || it == '—' || it == ':' || it == '>' }
            part = collapseSpaces(part)
            if (part.isNotEmpty()) speechLines.add(part)
        }

        var speechText = collapseSpaces(speechLines.joinToString(" "))
        if (!speechText.any { it.isLetterOrDigit() }) {
            speechText = ""
        }
        return CleanedSubtitle(displayText = displayText, speechText = speechText)
    }

    fun decodeHtmlEntities(s: String): String {
        if ('&' !in s) return s
        return s.replace("&nbsp;", " ", ignoreCase = true)
            .replace("&quot;", "\"", ignoreCase = true)
            .replace("&#39;", "'")
            .replace("&apos;", "'", ignoreCase = true)
            .replace("&lt;", "<", ignoreCase = true)
            .replace("&gt;", ">", ignoreCase = true)
            .replace("&amp;", "&", ignoreCase = true)
    }

    private fun collapseSpaces(s: String): String = multiSpaceRe.replace(s, " ").trim()
}
