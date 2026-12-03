package com.vaanidub.app

import android.content.Context
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.StatFs
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale

/** Languages the app can dub INTO. */
enum class DubLanguage(
    val code: String,
    val title: String,
    val hindiName: String,
    val charsPerSecond: Double,
) {
    HI("hi", "हिंदी", "हिंदी", 13.0),
    EN("en", "English", "अंग्रेज़ी", 15.0),
    JA("ja", "日本語", "जापानी", 7.5),
    ZH("zh", "中文", "चीनी", 5.0);

    /** tlang for YouTube auto-translated captions. */
    val ytCode: String get() = if (this == ZH) "zh-Hans" else code
    val locale: Locale
        get() = when (this) {
            HI -> Locale("hi", "IN")
            EN -> Locale.US
            JA -> Locale.JAPAN
            ZH -> Locale.SIMPLIFIED_CHINESE
        }

    companion object {
        fun of(code: String?) = entries.firstOrNull { it.code == code } ?: HI
    }
}

object LangUtil {
    private val aliases = mapOf(
        "eng" to "en", "english" to "en",
        "hin" to "hi", "hindi" to "hi", "हिंदी" to "hi", "हिन्दी" to "hi",
        "jpn" to "ja", "japanese" to "ja", "日本語" to "ja",
        "chi" to "zh", "zho" to "zh", "cmn" to "zh", "chinese" to "zh", "mandarin" to "zh", "中文" to "zh",
        "spa" to "es", "spanish" to "es", "español" to "es", "espanol" to "es",
        "fra" to "fr", "fre" to "fr", "french" to "fr", "français" to "fr",
        "deu" to "de", "ger" to "de", "german" to "de", "deutsch" to "de",
        "rus" to "ru", "russian" to "ru",
        "kor" to "ko", "korean" to "ko", "한국어" to "ko",
        "por" to "pt", "portuguese" to "pt",
        "ita" to "it", "italian" to "it",
        "ara" to "ar", "arabic" to "ar",
        "tur" to "tr", "turkish" to "tr",
        "ind" to "id", "indonesian" to "id",
        "vie" to "vi", "vietnamese" to "vi",
        "tha" to "th", "thai" to "th",
        "tam" to "ta", "tel" to "te", "ben" to "bn", "mar" to "mr", "urd" to "ur",
        "guj" to "gu", "kan" to "kn", "mal" to "ml", "pan" to "pa",
    )

    fun base(code: String?): String {
        val trimmed = code?.trim()?.lowercase() ?: return ""
        if (trimmed.isEmpty() || trimmed == "und" || trimmed == "auto" || trimmed == "unknown") return ""
        aliases[trimmed]?.let { return it }
        val token = trimmed.split('-', '_', '.', ' ', '(').firstOrNull()?.filter { it.isLetter() } ?: ""
        return aliases[token] ?: token
    }

    fun same(a: String?, b: String?): Boolean {
        val x = base(a)
        val y = base(b)
        return x.isNotEmpty() && x == y
    }

    fun inferFromText(text: String, fallback: String = "en"): String {
        for (ch in text) {
            val v = ch.code
            if (v in 0x0900..0x097F) return "hi"
            if (v in 0x3040..0x30FF) return "ja"
            if (v in 0xAC00..0xD7AF) return "ko"
            if (v in 0x0400..0x04FF) return "ru"
            if (v in 0x0600..0x06FF) return "ar"
        }
        for (ch in text) {
            if (ch.code in 0x4E00..0x9FFF) return "zh"
        }
        return fallback
    }

    fun displayName(code: String): String {
        val b = base(code)
        if (b.isEmpty()) return code
        return Locale(b).getDisplayLanguage(Locale("hi")).ifBlank { b }
    }
}

data class DubLine(
    val id: Int,
    val start: Double,
    val end: Double,
    val source: String,
    val text: String,
    val pitch: Double? = null,
    val speakable: Boolean = true,
)

enum class VoiceMode(val id: String, val title: String) {
    NARRATOR("narrator", "कहानीकार (एक आवाज़)"),
    PER_CHAR("perChar", "किरदार के हिसाब से");

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: NARRATOR
    }
}

enum class WhisperModel(val id: String, val title: String, val approxBytes: Long) {
    TINY("tiny", "सबसे हल्का (≈100 MB, सबसे तेज़)", 110L * 1024 * 1024),
    BASE("base", "अच्छा (≈160 MB) – सुझाया गया", 175L * 1024 * 1024),
    SMALL("small", "सबसे अच्छा (≈380 MB, धीमा)", 400L * 1024 * 1024);

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: BASE
    }
}

enum class SubtitleSourceChoice(val id: String, val title: String, val shortTitle: String) {
    AUTO("auto", "ऑटो", "ऑटो"),
    TEXT_SUBTITLES("textSubtitles", "ऐप-YouTube सबटाइटल", "सबटाइटल"),
    SCREEN_OCR("screenOCR", "स्क्रीन पर लिखे सबटाइटल", "स्क्रीन"),
    WHISPER("whisper", "आवाज़ से (Whisper)", "आवाज़");

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: AUTO
    }
}

enum class ActiveSubtitleSource(val badgeText: String, val shortName: String) {
    NONE("", "—"),
    TEXT_SUBTITLES("स्रोत: सबटाइटल", "सबटाइटल"),
    YOUTUBE_CC("स्रोत: YouTube CC", "YouTube CC"),
    SCREEN_OCR("स्रोत: स्क्रीन", "स्क्रीन (OCR)"),
    WHISPER("स्रोत: आवाज़", "आवाज़ (Whisper)"),
}

data class SubtitleTrackOption(
    val id: String,
    val title: String,
    val language: String?,
    val isImageTrack: Boolean = false,
    val groupIndex: Int = -1,
    val trackIndex: Int = -1,
)

data class AudioTrackOption(
    val id: String,
    val title: String,
    val language: String?,
    val groupIndex: Int,
    val trackIndex: Int,
    val selected: Boolean,
)

enum class CaptionDisplayMode(val id: String, val title: String) {
    TRANSLATED("translated", "अनुवाद"),
    ORIGINAL("original", "मूल"),
    BOTH("both", "दोनों"),
    OFF("off", "बंद");

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: TRANSLATED
    }
}

enum class CaptionStyle(
    val id: String,
    val title: String,
    val primarySp: Float,
    val secondarySp: Float,
    val bgAlpha: Float,
    val highContrast: Boolean,
) {
    STANDARD("standard", "सामान्य", 17.5f, 13.5f, 0.76f, false),
    LARGE("large", "बड़ा टेक्स्ट", 21.5f, 16.0f, 0.80f, false),
    HIGH_CONTRAST("contrast", "तेज़ कॉन्ट्रास्ट (पीला)", 19.0f, 14.5f, 0.90f, true);

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: STANDARD
    }
}

enum class OCRLanguageOption(val id: String, val title: String, val shortTitle: String) {
    AUTO("auto", "ऑटो (Auto)", "ऑटो"),
    EN("en", "अंग्रेज़ी (English)", "EN"),
    HI("hi", "हिंदी (Hindi)", "हिंदी"),
    JA("ja", "जापानी (日本語)", "日本語"),
    ZH("zh", "चीनी (中文)", "中文"),
    KO("ko", "कोरियाई (한국어)", "한국어"),
    ES("es", "स्पैनिश (Español)", "ES"),
    FR("fr", "फ्रेंच (Français)", "FR"),
    DE("de", "जर्मन (Deutsch)", "DE"),
    RU("ru", "रूसी (Русский)", "RU");

    val plausibilityCode: String
        get() = when (this) {
            AUTO -> "auto"
            EN -> "en"
            else -> id
        }

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: AUTO
    }
}

object MediaFormat {
    val videoExtensions = setOf(
        "mp4", "m4v", "mov", "qt", "3gp", "3g2", "mkv", "mk3d", "webm",
        "avi", "divx", "ts", "mts", "m2ts", "flv", "f4v", "wmv", "asf",
        "ogv", "mpg", "mpeg", "mpe", "vob",
    )
    val audioExtensions = setOf(
        "mp3", "m4a", "wav", "aac", "flac", "opus", "ogg", "wma", "mka",
    )
    val allExtensions = videoExtensions + audioExtensions

    fun isPlayableName(name: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase()
        return ext in allExtensions
    }
}

enum class AppTab(val id: String, val title: String) {
    HOME("home", "होम"),
    VIDEOS("videos", "मेरी वीडियो"),
    WEB("web", "वेब"),
    SETTINGS("settings", "सेटिंग");

    companion object {
        fun of(id: String?) = entries.firstOrNull { it.id == id } ?: HOME
    }
}

sealed class Route {
    data object Home : Route()
    data class Local(val source: String, val title: String = "") : Route()
    data class YouTube(val id: String) : Route()
    data class Web(val url: String) : Route()
    data class Download(val url: String, val suggestedName: String? = null) : Route()
}

data class WatchProgressEntry(
    val source: String,
    val title: String,
    val positionSec: Double,
    val durationSec: Double,
    val updatedMs: Long,
) {
    val fraction: Float
        get() = if (durationSec > 1.0) (positionSec / durationSec).toFloat().coerceIn(0f, 1f) else 0f
}

/** App settings, saved in SharedPreferences and observable from Compose. */
class Prefs(context: Context) {
    private val sp: SharedPreferences = context.getSharedPreferences("vaanidub", Context.MODE_PRIVATE)

    var target by mutableStateOf(DubLanguage.of(sp.getString("target", "hi")))
        private set
    var model by mutableStateOf(WhisperModel.of(sp.getString("model", "base")))
        private set
    var voiceMode by mutableStateOf(VoiceMode.of(sp.getString("voiceMode", "narrator")))
        private set
    var hinglish by mutableStateOf(sp.getBoolean("hinglish", true))
        private set
    var origVolume by mutableFloatStateOf(sp.getFloat("origVolume", 0.25f))
        private set
    var autoSlow by mutableStateOf(sp.getBoolean("autoSlow", true))
        private set
    var captionMode by mutableStateOf(CaptionDisplayMode.of(sp.getString("captionMode", "translated")))
        private set
    var captionStyle by mutableStateOf(CaptionStyle.of(sp.getString("captionStyle", "standard")))
        private set
    var ocrLanguage by mutableStateOf(OCRLanguageOption.of(sp.getString("ocrLanguage", "auto")))
        private set
    var dubOffset by mutableFloatStateOf(sp.getFloat("dubOffset", 0f).coerceIn(-1f, 1f))
        private set
    var showDubLag by mutableStateOf(sp.getBoolean("showDubLag", false))
        private set
    var ytMuteWhileSpeaking by mutableStateOf(sp.getBoolean("ytMuteWhileSpeaking", false))
        private set
    var voiceCardDismissed by mutableStateOf(sp.getBoolean("voiceCardDismissed", false))
        private set
    /** Playback speed every new video starts at (Home "स्पीड" pill). */
    var videoSpeed by mutableFloatStateOf(sp.getFloat("videoSpeed", 1f))
        private set
    var voiceVersion by mutableIntStateOf(0)
        private set
    var libraryVersion by mutableIntStateOf(0)
        private set

    fun changeTarget(v: DubLanguage) { target = v; sp.edit().putString("target", v.code).apply() }
    fun changeModel(v: WhisperModel) { model = v; sp.edit().putString("model", v.id).apply() }
    fun changeVoiceMode(v: VoiceMode) { voiceMode = v; sp.edit().putString("voiceMode", v.id).apply() }
    fun changeHinglish(v: Boolean) { hinglish = v; sp.edit().putBoolean("hinglish", v).apply() }
    fun changeOrigVolume(v: Float) {
        val c = v.coerceIn(0f, 1f)
        origVolume = c
        sp.edit().putFloat("origVolume", c).apply()
    }
    fun changeAutoSlow(v: Boolean) { autoSlow = v; sp.edit().putBoolean("autoSlow", v).apply() }
    fun changeCaptionMode(v: CaptionDisplayMode) { captionMode = v; sp.edit().putString("captionMode", v.id).apply() }
    fun changeCaptionStyle(v: CaptionStyle) { captionStyle = v; sp.edit().putString("captionStyle", v.id).apply() }
    fun changeOcrLanguage(v: OCRLanguageOption) { ocrLanguage = v; sp.edit().putString("ocrLanguage", v.id).apply() }
    fun changeDubOffset(v: Float) {
        val c = (kotlin.math.round(v.coerceIn(-1f, 1f) * 10f) / 10f)
        dubOffset = c
        sp.edit().putFloat("dubOffset", c).apply()
    }
    fun changeShowDubLag(v: Boolean) { showDubLag = v; sp.edit().putBoolean("showDubLag", v).apply() }
    fun changeYtMuteWhileSpeaking(v: Boolean) { ytMuteWhileSpeaking = v; sp.edit().putBoolean("ytMuteWhileSpeaking", v).apply() }
    fun cycleVideoSpeed() {
        val steps = listOf(1f, 1.25f, 1.5f, 0.75f)
        val next = steps[(steps.indexOf(videoSpeed).coerceAtLeast(0) + 1) % steps.size]
        videoSpeed = next
        sp.edit().putFloat("videoSpeed", next).apply()
    }
    fun dismissVoiceCard() { voiceCardDismissed = true; sp.edit().putBoolean("voiceCardDismissed", true).apply() }

    /**
     * Chosen voice. The language (what is said) and the voice (who says it) are separate: an
     * offline voice ("pack:<name>:<sid>") is ONE choice for Hindi and English dubs alike, so a
     * Hindi dub can be spoken by an English voice and the other way round. Phone (system) voices
     * stay per language ("sys:<voice name>", "" = automatic).
     */
    fun voiceId(lang: DubLanguage): String {
        val audio = sp.getString("voice.audio", "") ?: ""
        if (audio.isNotEmpty() && crossLanguageOk(lang)) return audio
        return sp.getString("voice.${lang.code}", "") ?: ""
    }
    fun setVoiceId(lang: DubLanguage, id: String) {
        val e = sp.edit()
        if (id.startsWith("pack:")) {
            e.putString("voice.audio", id)
        } else {
            if (crossLanguageOk(lang)) e.putString("voice.audio", "")
            e.putString("voice.${lang.code}", id)
        }
        e.apply()
        voiceVersion++
    }
    /** Offline voices can read Hindi and English text (tested), not Japanese/Chinese. */
    private fun crossLanguageOk(lang: DubLanguage) = lang == DubLanguage.HI || lang == DubLanguage.EN
    fun bumpVoiceVersion() { voiceVersion++ }
    fun bumpLibraryVersion() { libraryVersion++ }

    // --- SAF folder URIs picked by user for मेरी वीडियो ---
    fun safFolders(): List<String> =
        (sp.getStringSet("safFolders", emptySet()) ?: emptySet()).sorted()

    fun addSafFolder(treeUri: String) {
        val next = (sp.getStringSet("safFolders", emptySet()) ?: emptySet()).toMutableSet()
        next.add(treeUri)
        sp.edit().putStringSet("safFolders", next).apply()
        libraryVersion++
    }

    fun removeSafFolder(treeUri: String) {
        val next = (sp.getStringSet("safFolders", emptySet()) ?: emptySet()).toMutableSet()
        next.remove(treeUri)
        sp.edit().putStringSet("safFolders", next).apply()
        libraryVersion++
    }

    // --- Hidden / removed library entries ("Delete from library" NEVER deletes user's file) ---
    fun removedLibraryIds(): Set<String> =
        sp.getStringSet("removedLibraryIds", emptySet()) ?: emptySet()

    fun hideLibraryEntry(id: String) {
        val next = removedLibraryIds().toMutableSet()
        next.add(id)
        sp.edit().putStringSet("removedLibraryIds", next).apply()
        libraryVersion++
    }

    fun unhideLibraryEntry(id: String) {
        val cur = removedLibraryIds()
        if (id !in cur) return
        val next = cur.toMutableSet().apply { remove(id) }
        sp.edit().putStringSet("removedLibraryIds", next).apply()
        libraryVersion++
    }

    // --- Resume watch progress ---
    fun saveWatchProgress(source: String, title: String, posSec: Double, durSec: Double) {
        if (source.isBlank() || posSec < 2.0) return
        val map = loadProgressMap().toMutableMap()
        if (durSec > 10.0 && posSec >= durSec - 5.0) {
            map.remove(source)
        } else {
            map[source] = WatchProgressEntry(source, title, posSec, durSec, System.currentTimeMillis())
        }
        // Keep last 40 entries
        val trimmed = map.values.sortedByDescending { it.updatedMs }.take(40)
        val arr = JSONArray()
        for (e in trimmed) {
            arr.put(JSONObject().apply {
                put("s", e.source)
                put("t", e.title)
                put("p", e.positionSec)
                put("d", e.durationSec)
                put("u", e.updatedMs)
            })
        }
        sp.edit().putString("watchProgress", arr.toString()).apply()
        libraryVersion++
    }

    fun clearWatchProgress(source: String) {
        val map = loadProgressMap().toMutableMap()
        if (map.remove(source) != null) {
            val arr = JSONArray()
            for (e in map.values) {
                arr.put(JSONObject().apply {
                    put("s", e.source); put("t", e.title); put("p", e.positionSec)
                    put("d", e.durationSec); put("u", e.updatedMs)
                })
            }
            sp.edit().putString("watchProgress", arr.toString()).apply()
            libraryVersion++
        }
    }

    fun watchProgress(source: String): WatchProgressEntry? = loadProgressMap()[source]

    fun allWatchProgress(): List<WatchProgressEntry> =
        loadProgressMap().values.sortedByDescending { it.updatedMs }

    private fun loadProgressMap(): Map<String, WatchProgressEntry> {
        val raw = sp.getString("watchProgress", null) ?: return emptyMap()
        return runCatching {
            val arr = JSONArray(raw)
            val out = LinkedHashMap<String, WatchProgressEntry>(arr.length())
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val s = o.optString("s")
                if (s.isNotBlank()) {
                    out[s] = WatchProgressEntry(
                        source = s,
                        title = o.optString("t"),
                        positionSec = o.optDouble("p", 0.0),
                        durationSec = o.optDouble("d", 0.0),
                        updatedMs = o.optLong("u", 0L),
                    )
                }
            }
            out
        }.getOrDefault(emptyMap())
    }
}

object LinkRouter {
    private val mediaExt = setOf("mp4", "m4v", "mov", "m4a", "mp3", "wav", "aac", "3gp", "mkv", "webm", "avi", "ts")

    fun firstUrl(text: String): String? {
        val m = Regex("""https?://\S+""").find(text) ?: return null
        return m.value.trimEnd('.', ',', ')', ']', '"', '\'')
    }

    fun normalize(text: String): String? {
        val t = text.trim()
        firstUrl(t)?.let { return it }
        if (t.isEmpty() || t.contains(' ')) return null
        return "https://$t"
    }

    fun youtubeId(url: String): String? {
        val u = try { Uri.parse(url) } catch (_: Exception) { return null }
        val host = u.host?.lowercase() ?: return null
        if (host.endsWith("youtu.be")) return u.pathSegments.firstOrNull()?.takeIf { it.isNotBlank() }
        if (!host.contains("youtube.com") && !host.contains("youtube-nocookie.com")) return null
        u.getQueryParameter("v")?.takeIf { it.isNotBlank() }?.let { return it }
        val seg = u.pathSegments
        val i = seg.indexOfFirst { it in setOf("shorts", "live", "embed", "v") }
        return if (i >= 0 && i + 1 < seg.size) seg[i + 1] else null
    }

    fun route(url: String): Route {
        youtubeId(url)?.let { return Route.YouTube(it) }
        val ext = Uri.parse(url).lastPathSegment?.substringAfterLast('.', "")?.lowercase() ?: ""
        return if (ext in mediaExt) Route.Download(url) else Route.Web(url)
    }
}

object SystemInfo {
    fun hasNetwork(context: Context): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    fun availableBytes(dir: File): Long = runCatching {
        dir.mkdirs()
        StatFs(dir.absolutePath).availableBytes
    }.getOrDefault(Long.MAX_VALUE)

    fun formatBytes(bytes: Long): String {
        if (bytes < 1024) return "$bytes B"
        val kb = bytes / 1024.0
        if (kb < 1024) return "%.0f KB".format(Locale.US, kb)
        val mb = kb / 1024.0
        if (mb < 1024) return "%.1f MB".format(Locale.US, mb)
        return "%.2f GB".format(Locale.US, mb / 1024.0)
    }

    fun formatClock(sec: Double): String {
        val s = sec.toInt().coerceAtLeast(0)
        return if (s >= 3600) "%d:%02d:%02d".format(Locale.US, s / 3600, (s / 60) % 60, s % 60)
        else "%d:%02d".format(Locale.US, s / 60, s % 60)
    }
}
