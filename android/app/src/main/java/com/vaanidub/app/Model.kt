package com.vaanidub.app

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.Locale

/** Languages the app can dub INTO. */
enum class DubLanguage(val code: String, val title: String, val hindiName: String, val charsPerSecond: Double) {
    HI("hi", "हिंदी", "हिंदी", 13.0),
    EN("en", "English", "अंग्रेज़ी", 15.0),
    JA("ja", "日本語", "जापानी", 7.5),
    ZH("zh", "中文", "चीनी", 5.0);

    /** tlang for YouTube auto-translated captions */
    val ytCode: String get() = if (this == ZH) "zh-Hans" else code
    val locale: Locale get() = when (this) {
        HI -> Locale("hi", "IN"); EN -> Locale.US; JA -> Locale.JAPAN; ZH -> Locale.SIMPLIFIED_CHINESE
    }

    companion object {
        fun of(code: String?) = entries.firstOrNull { it.code == code } ?: HI
    }
}

object LangUtil {
    fun base(code: String?): String =
        code?.lowercase()?.split('-', '_', '.')?.firstOrNull()?.filter { it.isLetter() } ?: ""

    fun same(a: String?, b: String?): Boolean {
        val x = base(a); val y = base(b)
        return x.isNotEmpty() && x == y
    }

    fun displayName(code: String): String =
        Locale(base(code)).getDisplayLanguage(Locale("hi")).ifBlank { code }
}

data class DubLine(
    val id: Int,
    val start: Double,
    val end: Double,
    val source: String,
    val text: String,
    val pitch: Double? = null,
)

enum class VoiceMode(val title: String) {
    NARRATOR("कहानीकार (एक आवाज़)"),
    PER_CHAR("किरदार के हिसाब से"),
}

enum class WhisperModel(val id: String, val title: String) {
    TINY("tiny", "सबसे हल्का (≈100 MB, सबसे तेज़)"),
    BASE("base", "अच्छा (≈160 MB) – सुझाया गया"),
    SMALL("small", "सबसे अच्छा (≈380 MB, धीमा)"),
}

sealed class Route {
    data object Home : Route()
    data class Local(val path: String) : Route()
    data class YouTube(val id: String) : Route()
    data class Web(val url: String) : Route()
    data class Download(val url: String) : Route()
    data object Settings : Route()
}

/** App settings, saved in SharedPreferences and observable from Compose. */
class Prefs(context: Context) {
    private val sp: SharedPreferences = context.getSharedPreferences("vaanidub", Context.MODE_PRIVATE)

    var target by mutableStateOf(DubLanguage.of(sp.getString("target", "hi")))
        private set
    var model by mutableStateOf(WhisperModel.entries.firstOrNull { it.id == sp.getString("model", "base") } ?: WhisperModel.BASE)
        private set
    var voiceMode by mutableStateOf(if (sp.getString("voiceMode", "") == "perChar") VoiceMode.PER_CHAR else VoiceMode.NARRATOR)
        private set
    var hinglish by mutableStateOf(sp.getBoolean("hinglish", true))
        private set
    var origVolume by mutableStateOf(sp.getFloat("origVolume", 0.25f))
        private set
    var autoSlow by mutableStateOf(sp.getBoolean("autoSlow", true))
        private set

    fun changeTarget(v: DubLanguage) { target = v; sp.edit().putString("target", v.code).apply() }
    fun changeModel(v: WhisperModel) { model = v; sp.edit().putString("model", v.id).apply() }
    fun changeVoiceMode(v: VoiceMode) { voiceMode = v; sp.edit().putString("voiceMode", if (v == VoiceMode.PER_CHAR) "perChar" else "narrator").apply() }
    fun changeHinglish(v: Boolean) { hinglish = v; sp.edit().putBoolean("hinglish", v).apply() }
    fun changeOrigVolume(v: Float) { origVolume = v; sp.edit().putFloat("origVolume", v).apply() }
    fun changeAutoSlow(v: Boolean) { autoSlow = v; sp.edit().putBoolean("autoSlow", v).apply() }

    /** chosen voice per language: "" = automatic, "pack:<name>:<sid>" or "sys:<voice name>" */
    fun voiceId(lang: DubLanguage): String = sp.getString("voice.${lang.code}", "") ?: ""
    fun setVoiceId(lang: DubLanguage, id: String) { sp.edit().putString("voice.${lang.code}", id).apply(); voiceVersion++ }
    var voiceVersion by mutableStateOf(0)
        private set
}

object LinkRouter {
    private val mediaExt = setOf("mp4", "m4v", "mov", "m4a", "mp3", "wav", "aac", "3gp", "mkv", "webm")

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
        val u = try { android.net.Uri.parse(url) } catch (e: Exception) { return null }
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
        val ext = android.net.Uri.parse(url).lastPathSegment?.substringAfterLast('.', "")?.lowercase() ?: ""
        return if (ext in mediaExt) Route.Download(url) else Route.Web(url)
    }
}
