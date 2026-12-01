package com.vaanidub.app

/**
 * Text clean-up before Hindi TTS, so the voice says every word the way a person would:
 * digits become Hindi number words, symbols become words, sound tags and stray marks are removed.
 * Same rules as VaaniDub for Windows (src/tts-text.js) and iOS (HindiTTSText.swift).
 */
object HindiTtsText {
    private val ONES = listOf("शून्य", "एक", "दो", "तीन", "चार", "पाँच", "छह", "सात", "आठ", "नौ", "दस",
        "ग्यारह", "बारह", "तेरह", "चौदह", "पंद्रह", "सोलह", "सत्रह", "अठारह", "उन्नीस", "बीस",
        "इक्कीस", "बाईस", "तेईस", "चौबीस", "पच्चीस", "छब्बीस", "सत्ताईस", "अट्ठाईस", "उनतीस", "तीस",
        "इकतीस", "बत्तीस", "तैंतीस", "चौंतीस", "पैंतीस", "छत्तीस", "सैंतीस", "अड़तीस", "उनतालीस", "चालीस",
        "इकतालीस", "बयालीस", "तैंतालीस", "चवालीस", "पैंतालीस", "छियालीस", "सैंतालीस", "अड़तालीस", "उनचास", "पचास",
        "इक्यावन", "बावन", "तिरपन", "चौवन", "पचपन", "छप्पन", "सत्तावन", "अट्ठावन", "उनसठ", "साठ",
        "इकसठ", "बासठ", "तिरसठ", "चौंसठ", "पैंसठ", "छियासठ", "सड़सठ", "अड़सठ", "उनहत्तर", "सत्तर",
        "इकहत्तर", "बहत्तर", "तिहत्तर", "चौहत्तर", "पचहत्तर", "छिहत्तर", "सतहत्तर", "अठहत्तर", "उनासी", "अस्सी",
        "इक्यासी", "बयासी", "तिरासी", "चौरासी", "पचासी", "छियासी", "सत्तासी", "अट्ठासी", "नवासी", "नब्बे",
        "इक्यानबे", "बानबे", "तिरानबे", "चौरानबे", "पचानबे", "छियानबे", "सत्तानबे", "अट्ठानबे", "निन्यानबे")

    fun numberWords(value: Long): String {
        var n = if (value < 0) 0L else value
        if (n < 100) return ONES[n.toInt()]
        val out = mutableListOf<String>()
        for ((v, name) in listOf(10_000_000L to "करोड़", 100_000L to "लाख", 1000L to "हज़ार", 100L to "सौ")) {
            if (n >= v) {
                out += numberWords(n / v); out += name
                n %= v
            }
        }
        if (n > 0) out += ONES[n.toInt()]
        return out.joinToString(" ")
    }

    private fun digitString(s: String) = s.filter { it.isDigit() }.map { ONES[it - '0'] }.joinToString(" ")

    private fun numberToken(raw: String): String {
        val s = raw.replace(",", "")
        val m = Regex("^(\\d+)(?:\\.(\\d+))?$").find(s) ?: return raw
        val int = m.groupValues[1]
        var words = if (int.length > 9 || (int.length > 1 && int[0] == '0')) digitString(int) else numberWords(int.toLong())
        val dec = m.groupValues[2]
        if (dec.isNotEmpty()) words += " दशमलव " + digitString(dec)
        return words
    }

    fun hasDevanagari(s: String) = s.any { it in 'ऀ'..'ॿ' }

    fun clean(text: String): String {
        var t = text.map { if (it in '०'..'९') ('0' + (it - '०')) else it }.joinToString("")
        t = t.replace(Regex("\\[[^\\]]*\\]|\\([^)]*\\)|♪[^♪]*♪|[♪♫]"), " ")
        t = t.replace(Regex("^\\s*(?:>>|-|–|—)\\s*"), "")
        t = t.replace(Regex("\\s>>\\s"), " ")
        t = t.replace(Regex("(\\d)\\s*%"), "$1 प्रतिशत").replace("%", " प्रतिशत")
        t = t.replace(Regex("\\s*&\\s*"), " और ")
        t = t.replace(Regex("₹\\s*([\\d,.]+)"), "$1 रुपये")
        t = t.replace(Regex("\\$\\s*([\\d,.]+)"), "$1 डॉलर")
        t = t.replace(Regex("(\\d)\\s*[xX×]\\s*(\\d)"), "$1 गुणा $2")
        t = t.replace(Regex("(\\d)\\s*-\\s*(\\d)"), "$1 से $2")
        t = t.replace(Regex("(\\d)\\s*\\+"), "$1 से ज़्यादा")
        t = Regex("\\d[\\d,]*(?:\\.\\d+)?").replace(t) { m ->
            val tok = m.value
            if (tok.endsWith(",")) numberToken(tok.dropLast(1)) + "," else numberToken(tok)
        }
        t = t.replace(Regex("…|\\.{2,}"), ", ").replace(Regex("\\s[-–—]+\\s"), ", ")
        t = t.replace(Regex("[*_#~^|<>{}\"“”«»`]"), " ")
        t = t.replace("​", "").replace("﻿", "")
        t = t.replace(Regex("\\s+([,।!?.;])"), "$1").replace(Regex("([,।!?.;]){2,}"), "$1")
        return t.replace(Regex("\\s+"), " ").trim()
    }

    /** Splits a line into clauses: a VITS voice says short pieces far more reliably than one long sentence. */
    fun clauses(text: String): List<Pair<String, Double>> {
        val parts = mutableListOf<Pair<String, Double>>()
        val clause = StringBuilder()
        fun push(pause: Double) {
            val c = clause.toString().trim()
            if (c.isNotEmpty()) parts += c to pause
            clause.setLength(0)
        }
        for (ch in text) {
            clause.append(ch)
            if (ch in "।!?.") push(0.16)
            else if ((ch == ',' || ch == ';') && clause.length >= 30) push(0.08)
        }
        push(0.0)
        return if (parts.isEmpty()) listOf(text to 0.0) else parts
    }

    /** Removes leading silence (keeps 10 ms) and the silent tail (keeps 60 ms) so lines start on time. */
    fun trimSilence(samples: FloatArray, sampleRate: Int): FloatArray {
        if (samples.size <= 64 || sampleRate <= 0) return samples
        val thr = 0.012f
        var a = 0
        while (a < samples.size && kotlin.math.abs(samples[a]) < thr) a++
        if (a >= samples.size) return samples
        var b = samples.size - 1
        while (b > a && kotlin.math.abs(samples[b]) < thr) b--
        val start = (a - sampleRate / 100).coerceAtLeast(0)
        val end = (b + sampleRate * 6 / 100).coerceAtMost(samples.size - 1)
        return samples.copyOfRange(start, end + 1)
    }
}
