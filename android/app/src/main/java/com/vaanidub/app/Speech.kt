package com.vaanidub.app

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.webkit.WebView
import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.OfflineTtsKokoroModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsVitsModelConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream
import kotlin.coroutines.coroutineContext
import kotlin.coroutines.resume

/** Small helpers for the JS files shipped in assets/js (shared with the iOS app). */
object Assets {
    private val jsCache = ConcurrentHashMap<String, String>()

    fun preloadAsync(context: Context) {
        val appCtx = context.applicationContext
        Executors.newSingleThreadExecutor().execute {
            for (name in listOf("fs-hook", "yt-hook", "tracks", "captions", "yt-page", "web-find", "web-capture", "hinglish")) {
                runCatching { js(appCtx, name) }
            }
        }
    }

    fun js(context: Context, name: String): String =
        jsCache.getOrPut(name) {
            context.assets.open("js/$name.js").bufferedReader().use { it.readText() }
        }

    /** window.webkit.messageHandlers shim -> Android JavascriptInterface "VDAndroid". */
    const val SHIM = """
        (function(){ if (window.webkit && window.webkit.messageHandlers) return;
          function h(name){ return { postMessage: function(m){ try { VDAndroid.post(name, JSON.stringify(m)); } catch(e){} } }; }
          window.webkit = { messageHandlers: { vd: h('vd'), vdweb: h('vdweb') } };
        })();
    """

    fun youtubeScript(context: Context): String {
        val sb = StringBuilder(SHIM)
        sb.append(js(context, "fs-hook")).append("\n")
        sb.append(js(context, "yt-hook")).append("\n")
        sb.append("var __vdMods = window.__vdMods || {}; window.__vdMods = __vdMods;\n")
        for (m in listOf("tracks", "captions")) {
            sb.append("__vdMods['$m'] = (function(){ var module = { exports: {} }; var exports = module.exports;\n")
            sb.append(js(context, m)).append("\n; return module.exports; })();\n")
        }
        sb.append("(function(){ function go(){ ").append(js(context, "yt-page")).append(" } ")
        sb.append("if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', go); else go(); })();")
        return sb.toString()
    }

    fun webScript(context: Context): String =
        SHIM + js(context, "fs-hook") + "\n" + js(context, "web-find") + "\n" + js(context, "web-capture")
}

/**
 * Runs the shared hinglish.js (same rules as Windows & iOS) in a hidden WebView:
 * formal Hindi -> everyday spoken Hindi with natural English words.
 */
@SuppressLint("SetJavaScriptEnabled")
object Hinglish {
    private var web: WebView? = null
    @Volatile private var ready = false
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()

    fun init(context: Context) {
        val appCtx = context.applicationContext
        io.execute {
            val jsText = runCatching { Assets.js(appCtx, "hinglish") }.getOrNull() ?: return@execute
            val src = "var module = { exports: {} }; var exports = module.exports;\n" +
                jsText +
                "\n; window.__toHinglish = module.exports.toHinglish; 'ok';"
            main.post {
                if (web != null) return@post
                runCatching {
                    val w = WebView(appCtx)
                    w.settings.javaScriptEnabled = true
                    w.loadDataWithBaseURL("about:blank", "<html></html>", "text/html", "utf-8", null)
                    w.postDelayed({
                        runCatching { w.evaluateJavascript(src) { ready = true } }
                    }, 250)
                    web = w
                }
            }
        }
    }

    suspend fun convert(hindi: String, english: String?): String {
        val w = web ?: return hindi
        if (!ready || hindi.isBlank()) return hindi
        val js = "window.__toHinglish ? window.__toHinglish(${JSONObject.quote(hindi)}, ${JSONObject.quote(english ?: "")}) : null"
        val out = withTimeoutOrNull(2500) {
            suspendCancellableCoroutine<String?> { cont ->
                main.post {
                    runCatching {
                        w.evaluateJavascript(js) { r -> if (cont.isActive) cont.resume(r) }
                    }.onFailure {
                        if (cont.isActive) cont.resume(null)
                    }
                }
            }
        } ?: return hindi
        if (out == "null" || out.length < 2) return hindi
        return runCatching { JSONObject("{\"v\":$out}").getString("v").ifBlank { hindi } }.getOrDefault(hindi)
    }
}

/** Shared Android Text-to-Speech engine (default before any offline voice pack is downloaded). */
object SystemTts {
    var tts: TextToSpeech? = null
        private set
    @Volatile var ready = false
        private set
    private val listeners = ConcurrentHashMap<String, (Boolean) -> Unit>()
    private val startListeners = ConcurrentHashMap<String, () -> Unit>()
    private val main = Handler(Looper.getMainLooper())

    fun init(context: Context) {
        if (tts != null) return
        tts = TextToSpeech(context.applicationContext) { status ->
            ready = status == TextToSpeech.SUCCESS
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(id: String?) {
                    id?.let { k -> main.post { startListeners.remove(k)?.invoke() } }
                }
                override fun onDone(id: String?) {
                    id?.let { k ->
                        startListeners.remove(k)
                        main.post { listeners.remove(k)?.invoke(true) }
                    }
                }
                @Deprecated("Deprecated in Java")
                override fun onError(id: String?) {
                    id?.let { k ->
                        startListeners.remove(k)
                        main.post { listeners.remove(k)?.invoke(false) }
                    }
                }
                override fun onError(utteranceId: String?, errorCode: Int) {
                    utteranceId?.let { k ->
                        startListeners.remove(k)
                        main.post { listeners.remove(k)?.invoke(false) }
                    }
                }
                override fun onStop(id: String?, interrupted: Boolean) {
                    id?.let { k ->
                        startListeners.remove(k)
                        main.post { listeners.remove(k)?.invoke(false) }
                    }
                }
            })
        }
    }

    fun voices(lang: DubLanguage): List<Voice> {
        val t = tts ?: return emptyList()
        if (!ready) return emptyList()
        return (runCatching { t.voices }.getOrNull() ?: emptySet())
            .filter { it.locale.language == lang.locale.language && !it.isNetworkConnectionRequired }
            .sortedWith(compareByDescending<Voice> { it.quality }.thenBy { it.name })
    }

    fun label(v: Voice): String {
        val n = v.name.lowercase()
        val gender = when {
            Regex("-x-(hid|hie|hic-?m|iom|iol|iob)").containsMatchIn(n) || ("male" in n && "female" !in n) -> "पुरुष"
            Regex("-x-(hia|hic|cfn|sfg|tpf|iog)").containsMatchIn(n) || "female" in n -> "महिला"
            else -> ""
        }
        val q = if (v.quality >= Voice.QUALITY_HIGH) "बढ़िया" else "सामान्य"
        val short = v.name.substringAfter("-x-").substringBefore("-")
        return "Android · $short · $q $gender".trim()
    }

    fun speak(
        text: String,
        voice: Voice?,
        lang: DubLanguage,
        rate: Float,
        pitch: Float,
        onStart: () -> Unit,
        onDone: (Boolean) -> Unit,
    ) {
        val t = tts
        if (t == null || !ready || text.isBlank()) {
            onDone(false)
            return
        }
        runCatching {
            if (voice != null) t.voice = voice else t.language = lang.locale
            t.setSpeechRate(rate.coerceIn(0.5f, 2.0f))
            t.setPitch(pitch.coerceIn(0.6f, 1.6f))
            val id = "vd" + System.nanoTime()
            listeners[id] = onDone
            startListeners[id] = onStart
            val rc = t.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle(), id)
            if (rc != TextToSpeech.SUCCESS) {
                listeners.remove(id)
                startListeners.remove(id)
                onDone(false)
            }
        }.onFailure {
            onDone(false)
        }
    }

    fun stop() {
        listeners.clear()
        startListeners.clear()
        runCatching { tts?.stop() }
    }
}

/** Catalog entry for downloadable offline voices from official sherpa-onnx tts-models release. */
data class VoiceCatalogEntry(
    val id: String,
    val title: String,
    val subtitle: String,
    val languages: Set<String>, // "hi", "en", "zh", "ja", "es", "fr", "de", "ru"
    val archiveName: String,
    val approxMb: Int,
    val isLarge: Boolean = false,
    val isKokoro: Boolean = false,
) {
    val downloadUrl: String
        get() = "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$archiveName"
}

object OfficialVoiceCatalog {
    val entries: List<VoiceCatalogEntry> = listOf(
        // Hindi Piper voices (official sherpa-onnx release; each archive includes its own espeak-ng-data)
        VoiceCatalogEntry(
            id = "pratham",
            title = "प्रथम (हिंदी · पुरुष)",
            subtitle = "सुझाया गया · साफ हिंदी कहानीकार (Piper)",
            languages = setOf("hi"),
            archiveName = "vits-piper-hi_IN-pratham-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "priyamvada",
            title = "प्रियम्वदा (हिंदी · महिला)",
            subtitle = "प्राकृतिक महिला आवाज़ (Piper)",
            languages = setOf("hi"),
            archiveName = "vits-piper-hi_IN-priyamvada-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "rohan",
            title = "रोहन (हिंदी · पुरुष, गहरी)",
            subtitle = "असली आदमी की आवाज़ (Piper)",
            languages = setOf("hi"),
            archiveName = "vits-piper-hi_IN-rohan-medium.tar.bz2",
            approxMb = 64,
        ),
        // English Piper voices (the open-licence ones of VaaniDub for Windows: Joe CC0, Alba CC BY 4.0)
        VoiceCatalogEntry(
            id = "en-joe",
            title = "जो (अंग्रेज़ी · अमेरिकी आदमी)",
            subtitle = "साफ़ अमेरिकी अंग्रेज़ी आवाज़ (Piper · CC0)",
            languages = setOf("en"),
            archiveName = "vits-piper-en_US-joe-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "en-alba",
            title = "एल्बा (अंग्रेज़ी · ब्रिटिश औरत)",
            subtitle = "प्राकृतिक ब्रिटिश अंग्रेज़ी आवाज़ (Piper · CC BY 4.0)",
            languages = setOf("en"),
            archiveName = "vits-piper-en_GB-alba-medium.tar.bz2",
            approxMb = 64,
        ),
        // Other languages from the Windows catalog
        VoiceCatalogEntry(
            id = "zh-huayan",
            title = "Huayan (中文 · चीनी)",
            subtitle = "Mandarin Chinese female (Piper)",
            languages = setOf("zh"),
            archiveName = "vits-piper-zh_CN-huayan-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "es-davefx",
            title = "Davefx (Español)",
            subtitle = "Spanish male (Piper)",
            languages = setOf("es"),
            archiveName = "vits-piper-es_ES-davefx-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "fr-siwis",
            title = "Siwis (Français)",
            subtitle = "French female (Piper)",
            languages = setOf("fr"),
            archiveName = "vits-piper-fr_FR-siwis-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "de-thorsten",
            title = "Thorsten (Deutsch)",
            subtitle = "German male (Piper)",
            languages = setOf("de"),
            archiveName = "vits-piper-de_DE-thorsten-medium.tar.bz2",
            approxMb = 64,
        ),
        VoiceCatalogEntry(
            id = "ru-ruslan",
            title = "Ruslan (Русский)",
            subtitle = "Russian male (Piper)",
            languages = setOf("ru"),
            archiveName = "vits-piper-ru_RU-ruslan-medium.tar.bz2",
            approxMb = 64,
        ),
        // Kokoro multi-language neural voice pack (Apache-2.0) — Hindi + English + Japanese + Chinese
        VoiceCatalogEntry(
            id = "kokoro",
            title = "कोकोरो मल्टी-लैंग (हिंदी + EN + JA + ZH)",
            subtitle = "बड़ा पैक (~334 MB) · स्टूडियो-जैसी न्यूरल आवाज़ें (Apache-2.0)",
            languages = setOf("hi", "en", "ja", "zh"),
            archiveName = "kokoro-multi-lang-v1_0.tar.bz2",
            approxMb = 334,
            isLarge = true,
            isKokoro = true,
        ),
    )

    fun byId(id: String): VoiceCatalogEntry? = entries.firstOrNull { it.id == id }
}

/**
 * Offline Piper/VITS and Kokoro voices run with sherpa-onnx 1.13.8.
 * Installed packs live in `filesDir/voices/<name>/`.
 */
class VoicePack(
    private val appContext: Context,
    val name: String,
    val dir: File,
    val dataDir: File,
    val model: File,
) {
    data class Speaker(
        val id: String,
        val sid: Int,
        val title: String,
        val langCode: String,
    )

    val isKokoro: Boolean = File(dir, "voices.bin").isFile
    val speakers: List<Speaker> = buildSpeakers(name, isKokoro)

    private val exec = Executors.newSingleThreadExecutor()
    private val engines = HashMap<String, OfflineTts>()
    @Volatile var failed = false
        private set

    private val crashKey = "voicepack.loading.$name"
    private val sp get() = appContext.getSharedPreferences("vaanidub", Context.MODE_PRIVATE)
    val crashedBefore: Boolean get() = sp.getBoolean(crashKey, false)
    val usable: Boolean get() = !failed && !crashedBefore

    fun resetCrashFlag() {
        sp.edit().putBoolean(crashKey, false).apply()
        failed = false
    }

    fun speakersFor(lang: DubLanguage): List<Speaker> =
        speakers.filter { it.langCode == lang.code || it.langCode == "*" }

    fun supports(lang: DubLanguage): Boolean = speakersFor(lang).isNotEmpty()

    companion object {
        // Kokoro multi-lang v1.0 speaker IDs from model metadata
        const val KOKORO_HF_ALPHA = 31
        const val KOKORO_HF_BETA = 32
        const val KOKORO_HM_OMEGA = 33
        const val KOKORO_HM_PSI = 34
        const val KOKORO_AF_HEART = 3
        const val KOKORO_AM_MICHAEL = 16
        const val KOKORO_JF_ALPHA = 37
        const val KOKORO_JM_KUMO = 41
        const val KOKORO_ZF_XIAOXIAO = 47
        const val KOKORO_ZM_YUNXI = 50

        /** Preserved titles for private vaani pack + official Piper & Kokoro packs. */
        fun titles(name: String): List<String> = when (name) {
            "vaani" -> listOf("वाणी · कहानीकार (आदमी)", "वाणी · गंभीर आदमी", "वाणी · जवान आदमी", "वाणी · औरत", "वाणी · लड़की")
            "vaanidub" -> listOf("VaaniDub · कहानीकार (आदमी)", "VaaniDub · गंभीर आदमी", "VaaniDub · जवान आदमी", "VaaniDub · औरत", "VaaniDub · लड़की")
            "rohan" -> listOf("रोहन · असली आदमी की आवाज़")
            "pratham" -> listOf("प्रथम · असली आदमी की आवाज़")
            "priyamvada" -> listOf("प्रियम्वदा · महिला आवाज़")
            "en-joe" -> listOf("जो · अंग्रेज़ी (अमेरिकी आदमी)")
            "en-alba" -> listOf("एल्बा · अंग्रेज़ी (ब्रिटिश औरत)")
            "en-lessac" -> listOf("Lessac · English Female")
            "en-ryan" -> listOf("Ryan · English Male")
            "zh-huayan" -> listOf("Huayan · 中文")
            "es-davefx" -> listOf("Davefx · Español")
            "fr-siwis" -> listOf("Siwis · Français")
            "de-thorsten" -> listOf("Thorsten · Deutsch")
            "ru-ruslan" -> listOf("Ruslan · Русский")
            else -> listOf(name)
        }

        private fun buildSpeakers(name: String, isKokoro: Boolean): List<Speaker> {
            if (isKokoro) {
                return listOf(
                    Speaker("pack:$name:$KOKORO_HM_OMEGA", KOKORO_HM_OMEGA, "कोकोरो · हिंदी (आदमी, गहरी)", "hi"),
                    Speaker("pack:$name:$KOKORO_HM_PSI", KOKORO_HM_PSI, "कोकोरो · हिंदी (आदमी, जवान)", "hi"),
                    Speaker("pack:$name:$KOKORO_HF_ALPHA", KOKORO_HF_ALPHA, "कोकोरो · हिंदी (औरत)", "hi"),
                    Speaker("pack:$name:$KOKORO_HF_BETA", KOKORO_HF_BETA, "कोकोरो · हिंदी (औरत 2)", "hi"),
                    Speaker("pack:$name:$KOKORO_AF_HEART", KOKORO_AF_HEART, "हार्ट · अंग्रेज़ी (अमेरिकी औरत)", "en"),
                    Speaker("pack:$name:$KOKORO_AM_MICHAEL", KOKORO_AM_MICHAEL, "माइकल · अंग्रेज़ी (अमेरिकी आदमी)", "en"),
                    Speaker("pack:$name:21", 21, "एम्मा · अंग्रेज़ी (ब्रिटिश औरत)", "en"),
                    Speaker("pack:$name:$KOKORO_JF_ALPHA", KOKORO_JF_ALPHA, "Kokoro · 日本語 (Female)", "ja"),
                    Speaker("pack:$name:$KOKORO_JM_KUMO", KOKORO_JM_KUMO, "Kokoro · 日本語 (Male)", "ja"),
                    Speaker("pack:$name:$KOKORO_ZF_XIAOXIAO", KOKORO_ZF_XIAOXIAO, "Kokoro · 中文 (Female)", "zh"),
                    Speaker("pack:$name:$KOKORO_ZM_YUNXI", KOKORO_ZM_YUNXI, "Kokoro · 中文 (Male)", "zh"),
                )
            }
            val lang = when {
                name in setOf("vaani", "vaanidub", "pratham", "priyamvada", "rohan") -> "hi"
                name.startsWith("en-") || name.contains("en_") -> "en"
                name.startsWith("zh-") || name.contains("zh_") -> "zh"
                name.startsWith("ja-") || name.contains("ja_") -> "ja"
                name.startsWith("es-") -> "es"
                name.startsWith("fr-") -> "fr"
                name.startsWith("de-") -> "de"
                name.startsWith("ru-") -> "ru"
                else -> "hi"
            }
            return titles(name).mapIndexed { idx, t -> Speaker("pack:$name:$idx", idx, t, lang) }
        }
    }

    private fun getOrCreateEngine(langCode: String): OfflineTts? {
        val key = if (isKokoro) langCode else "vits"
        engines[key]?.let { return it }
        if (!usable) return null
        return try {
            sp.edit().putBoolean(crashKey, true).commit()
            val tokens = File(dir, "tokens.txt").absolutePath
            val modelConfig = if (isKokoro) {
                val voicesBin = File(dir, "voices.bin").absolutePath
                val dict = File(dir, "dict").takeIf { it.isDirectory }?.absolutePath ?: ""
                val lexList = listOfNotNull(
                    File(dir, "lexicon-us-en.txt").takeIf { it.isFile }?.absolutePath,
                    if (langCode == "zh") File(dir, "lexicon-zh.txt").takeIf { it.isFile }?.absolutePath else null,
                ).joinToString(",")
                val kokoro = OfflineTtsKokoroModelConfig(
                    model = model.absolutePath,
                    voices = voicesBin,
                    tokens = tokens,
                    dataDir = dataDir.absolutePath,
                    lexicon = lexList,
                    lang = langCode,
                    dictDir = dict,
                    lengthScale = 1.0f,
                )
                OfflineTtsModelConfig(kokoro = kokoro, numThreads = 2)
            } else {
                val vits = OfflineTtsVitsModelConfig(
                    model = model.absolutePath,
                    tokens = tokens,
                    dataDir = dataDir.absolutePath,
                    noiseScale = 0.6f,
                    noiseScaleW = 0.75f,
                    lengthScale = 1.0f,
                )
                OfflineTtsModelConfig(vits = vits, numThreads = 2)
            }
            val t = OfflineTts(config = OfflineTtsConfig(model = modelConfig))
            sp.edit().putBoolean(crashKey, false).apply()
            engines[key] = t
            t
        } catch (_: Throwable) {
            sp.edit().putBoolean(crashKey, false).apply()
            failed = true
            null
        }
    }

    fun warmUp(langCode: String = "hi") {
        exec.execute { getOrCreateEngine(langCode) }
    }

    data class SynthResult(val samples: FloatArray, val sampleRate: Int, val computeSeconds: Double)

    suspend fun synthesizeWithMetrics(
        text: String,
        sid: Int,
        speed: Float,
        langCode: String = "hi",
    ): SynthResult? = suspendCancellableCoroutine { cont ->
        exec.execute {
            if (!cont.isActive) return@execute
            val result = try {
                val eng = getOrCreateEngine(langCode) ?: return@execute if (cont.isActive) cont.resume(null) else Unit
                val t0 = System.nanoTime()
                val sp = speed.coerceIn(0.75f, 1.8f)
                val said = if (HindiTtsText.hasDevanagari(text)) HindiTtsText.clean(text).ifEmpty { text } else text
                var outSamples = FloatArray(0)
                var rate = 22050
                if (isKokoro) {
                    val audio = eng.generate(said, sid, sp)
                    outSamples = audio.samples
                    rate = audio.sampleRate
                } else {
                    // Piper/VITS: clause by clause (like VaaniDub for Windows) - long sentences make VITS skip words
                    val chunks = mutableListOf<FloatArray>()
                    for ((part, pause) in HindiTtsText.clauses(said)) {
                        val audio = eng.generate(part, sid, sp)
                        rate = audio.sampleRate
                        val piece = HindiTtsText.trimSilence(audio.samples, rate)
                        if (piece.isEmpty()) continue
                        chunks += piece
                        if (pause > 0) chunks += FloatArray((rate * pause).toInt())
                    }
                    val total = chunks.sumOf { it.size }
                    outSamples = FloatArray(total)
                    var off = 0
                    for (c in chunks) { c.copyInto(outSamples, off); off += c.size }
                }
                val elapsed = ((System.nanoTime() - t0) / 1e9).coerceAtLeast(0.001)
                if (outSamples.isEmpty()) null else SynthResult(outSamples, rate, elapsed)
            } catch (_: Throwable) {
                null
            }
            if (cont.isActive) cont.resume(result)
        }
    }

    suspend fun synthesize(text: String, sid: Int, speed: Float, langCode: String = "hi"): Pair<FloatArray, Int>? =
        synthesizeWithMetrics(text, sid, speed, langCode)?.let { it.samples to it.sampleRate }

    fun release() {
        exec.execute {
            for (e in engines.values) runCatching { e.release() }
            engines.clear()
        }
    }
}

object VoiceLibrary {
    private val narratorOrderHi = listOf("vaani", "vaanidub", "pratham", "rohan", "priyamvada", "kokoro")
    private val narratorOrderEn = listOf("en-joe", "en-alba", "kokoro")
    private val narratorOrderZh = listOf("zh-huayan", "kokoro")
    private val narratorOrderJa = listOf("kokoro")
    @Volatile private var cache: List<VoicePack>? = null

    fun root(context: Context): File = File(context.filesDir, "voices")

    fun isInstalled(context: Context, packId: String): Boolean {
        val dir = File(root(context), packId)
        if (!dir.isDirectory) return false
        val hasModel = dir.listFiles()?.any { it.isFile && it.extension.equals("onnx", true) } == true
        val hasTokens = File(dir, "tokens.txt").isFile
        val hasData = File(dir, "espeak-ng-data").isDirectory || File(root(context), "espeak-ng-data").isDirectory
        return hasModel && hasTokens && hasData
    }

    fun installedSizeBytes(context: Context, packId: String): Long {
        val dir = File(root(context), packId)
        if (!dir.exists()) return 0L
        return dir.walkTopDown().filter { it.isFile }.sumOf { it.length() }
    }

    fun packs(context: Context): List<VoicePack> {
        cache?.let { return it }
        val appCtx = context.applicationContext
        val root = root(appCtx)
        val shared = File(root, "espeak-ng-data")
        val out = (root.listFiles() ?: emptyArray())
            .filter { it.isDirectory && it.name != "espeak-ng-data" && !it.name.startsWith(".") }
            .mapNotNull { dir ->
                val model = dir.listFiles()
                    ?.sortedBy { it.name }
                    ?.firstOrNull { it.isFile && it.extension.equals("onnx", true) && !it.name.startsWith("._") }
                    ?: return@mapNotNull null
                if (!File(dir, "tokens.txt").isFile) return@mapNotNull null
                val own = File(dir, "espeak-ng-data")
                val data = if (own.isDirectory) own else shared
                if (!data.isDirectory) return@mapNotNull null
                VoicePack(appCtx, dir.name.lowercase(), dir, data, model)
            }
            .sortedBy { p ->
                val i = narratorOrderHi.indexOf(p.name)
                if (i >= 0) i else 99
            }
        cache = out
        return out
    }

    fun usablePacks(context: Context, lang: DubLanguage): List<VoicePack> =
        packs(context).filter { it.usable && it.supports(lang) }

    /** Offline voices can read Hindi and English text, so for those two any voice may be chosen. */
    fun crossLanguage(lang: DubLanguage) = lang == DubLanguage.HI || lang == DubLanguage.EN

    /** The speakers offered for a dub in [lang] (who speaks, separate from what language is spoken). */
    fun choiceSpeakers(p: VoicePack, lang: DubLanguage): List<VoicePack.Speaker> =
        if (crossLanguage(lang)) p.speakers.filter { it.langCode == "hi" || it.langCode == "en" || it.langCode == "*" }
        else p.speakersFor(lang)

    fun choicePacks(context: Context, lang: DubLanguage): List<VoicePack> =
        packs(context).filter { it.usable && choiceSpeakers(it, lang).isNotEmpty() }

    fun hasHindiPacks(context: Context): Boolean = usablePacks(context, DubLanguage.HI).isNotEmpty()

    @Synchronized
    fun invalidate() {
        cache?.forEach { it.release() }
        cache = null
    }

    fun deletePack(context: Context, packId: String) {
        invalidate()
        File(root(context), packId).deleteRecursively()
    }

    private fun pack(context: Context, name: String): VoicePack? =
        packs(context).firstOrNull { it.name == name && it.usable }

    fun resolve(context: Context, id: String?): Pair<VoicePack, Int>? {
        val p = id?.split(':') ?: return null
        if (p.size != 3 || p[0] != "pack") return null
        val pk = pack(context, p[1]) ?: return null
        return pk to (p[2].toIntOrNull() ?: 0)
    }

    fun defaultNarrator(context: Context, lang: DubLanguage = DubLanguage.HI): Pair<VoicePack, Int>? {
        val order = when (lang) {
            DubLanguage.HI -> narratorOrderHi
            DubLanguage.EN -> narratorOrderEn
            DubLanguage.ZH -> narratorOrderZh
            DubLanguage.JA -> narratorOrderJa
        }
        for (n in order) {
            val pk = pack(context, n) ?: continue
            val sp = pk.speakersFor(lang).firstOrNull() ?: continue
            return pk to sp.sid
        }
        val any = usablePacks(context, lang).firstOrNull() ?: return null
        val sp = any.speakersFor(lang).firstOrNull() ?: return null
        return any to sp.sid
    }

    /** Per-line pitch-based male/female voice selection. */
    fun forPitch(context: Context, lang: DubLanguage, f0: Double): Pair<VoicePack, Int>? {
        fun p(n: String) = pack(context, n)
        if (lang == DubLanguage.HI) {
            return when {
                f0 < 110 -> p("rohan")?.let { it to 0 }
                    ?: p("vaani")?.let { it to 1 }
                    ?: p("kokoro")?.let { it to VoicePack.KOKORO_HM_OMEGA }
                    ?: p("pratham")?.let { it to 0 }
                f0 < 165 -> p("pratham")?.let { it to 0 }
                    ?: p("vaani")?.let { it to 2 }
                    ?: p("kokoro")?.let { it to VoicePack.KOKORO_HM_PSI }
                    ?: p("rohan")?.let { it to 0 }
                f0 < 260 -> p("priyamvada")?.let { it to 0 }
                    ?: p("vaani")?.let { it to 3 }
                    ?: p("kokoro")?.let { it to VoicePack.KOKORO_HF_ALPHA }
                else -> p("priyamvada")?.let { it to 0 }
                    ?: p("vaani")?.let { it to 4 }
                    ?: p("kokoro")?.let { it to VoicePack.KOKORO_HF_BETA }
            }
        }
        if (lang == DubLanguage.EN) {
            return if (f0 < 165) {
                p("en-joe")?.let { it to 0 } ?: p("kokoro")?.let { it to VoicePack.KOKORO_AM_MICHAEL }
            } else {
                p("en-alba")?.let { it to 0 } ?: p("kokoro")?.let { it to VoicePack.KOKORO_AF_HEART }
            }
        }
        if (lang == DubLanguage.JA) {
            return p("kokoro")?.let { it to if (f0 < 165) VoicePack.KOKORO_JM_KUMO else VoicePack.KOKORO_JF_ALPHA }
        }
        if (lang == DubLanguage.ZH) {
            return if (f0 < 165) {
                p("kokoro")?.let { it to VoicePack.KOKORO_ZM_YUNXI } ?: p("zh-huayan")?.let { it to 0 }
            } else {
                p("zh-huayan")?.let { it to 0 } ?: p("kokoro")?.let { it to VoicePack.KOKORO_ZF_XIAOXIAO }
            }
        }
        return null
    }

    /** Imports a private .zip pack (e.g., owner's 5-speaker vaani pack) into filesDir/voices/. */
    suspend fun importZip(context: Context, uri: Uri): Result<Int> = withContext(Dispatchers.IO) {
        runCatching {
            val root = root(context).apply { mkdirs() }
            val rootCanon = root.canonicalPath + File.separator
            var count = 0
            context.contentResolver.openInputStream(uri)?.use { input ->
                ZipInputStream(input.buffered()).use { zip ->
                    while (true) {
                        coroutineContext.ensureActive()
                        val e = zip.nextEntry ?: break
                        var name = e.name.replace('\\', '/').trimStart('/')
                        if (name.startsWith("voices/")) name = name.removePrefix("voices/")
                        if (e.isDirectory || name.isBlank() || name.contains("..")) continue
                        val f = File(root, name)
                        if (!f.canonicalPath.startsWith(rootCanon)) continue
                        f.parentFile?.mkdirs()
                        f.outputStream().use { zip.copyTo(it) }
                        count++
                    }
                }
            } ?: error("फाइल नहीं खुल सकी")
            invalidate()
            count
        }
    }
}

data class VoiceDownloadState(
    val packId: String,
    val progress: Float, // 0..1, or -1 if extracting
    val statusText: String,
)

/**
 * Manages downloading and extracting official sherpa-onnx voice packs (.tar.bz2)
 * with low-storage checks, progress updates, and cancellation.
 */
object VoiceDownloader {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val jobs = ConcurrentHashMap<String, Job>()
    private val _active = MutableStateFlow<Map<String, VoiceDownloadState>>(emptyMap())
    val active: StateFlow<Map<String, VoiceDownloadState>> = _active
    private val _lastError = MutableStateFlow<String?>(null)
    val lastError: StateFlow<String?> = _lastError

    fun clearError() { _lastError.value = null }

    fun isDownloading(packId: String): Boolean = _active.value.containsKey(packId)

    fun cancel(packId: String) {
        jobs.remove(packId)?.cancel()
        _active.value = _active.value - packId
    }

    fun start(context: Context, entry: VoiceCatalogEntry, prefs: Prefs) {
        if (jobs.containsKey(entry.id)) return
        val appCtx = context.applicationContext
        _lastError.value = null

        val job = scope.launch {
            val root = VoiceLibrary.root(appCtx).apply { mkdirs() }
            val archive = File(appCtx.cacheDir, "${entry.id}.tar.bz2.part")
            val stageDir = File(root, ".stage-${entry.id}")
            val finalDir = File(root, entry.id)

            try {
                if (!SystemInfo.hasNetwork(appCtx)) {
                    error("इंटरनेट कनेक्शन नहीं है। वाई-फ़ाई या मोबाइल डेटा चालू करें।")
                }
                val needBytes = entry.approxMb.toLong() * 1024L * 1024L * 22L / 10L
                val avail = SystemInfo.availableBytes(root)
                if (avail < needBytes) {
                    error("फोन में स्टोरेज कम है (कम से कम ${SystemInfo.formatBytes(needBytes)} खाली जगह चाहिए)।")
                }

                updateState(entry.id, 0f, "डाउनलोड शुरू हो रहा है…")
                downloadFile(entry.downloadUrl, archive) { done, total ->
                    val frac = if (total > 0) (done.toFloat() / total.toFloat()).coerceIn(0f, 0.99f) else 0f
                    val pct = (frac * 100).toInt()
                    updateState(entry.id, frac, "डाउनलोड हो रहा है… $pct% (${SystemInfo.formatBytes(done)})")
                }

                coroutineContext.ensureActive()
                updateState(entry.id, -1f, "आवाज़ पैक खुल रहा है…")
                stageDir.deleteRecursively()
                stageDir.mkdirs()
                extractTarBz2StrippingTop(archive, stageDir)
                archive.delete()

                val hasOnnx = stageDir.listFiles()?.any { it.isFile && it.extension.equals("onnx", true) } == true
                if (!hasOnnx || !File(stageDir, "tokens.txt").isFile) {
                    error("डाउनलोड की गई आवाज़ फाइल अधूरी निकली।")
                }

                VoiceLibrary.invalidate()
                finalDir.deleteRecursively()
                if (!stageDir.renameTo(finalDir)) {
                    stageDir.copyRecursively(finalDir, overwrite = true)
                    stageDir.deleteRecursively()
                }
                VoiceLibrary.invalidate()
                prefs.bumpVoiceVersion()
            } catch (e: CancellationException) {
                archive.delete()
                stageDir.deleteRecursively()
                throw e
            } catch (t: Throwable) {
                archive.delete()
                stageDir.deleteRecursively()
                val msg = if (t.message?.contains("ENOSPC", true) == true) {
                    "फोन की स्टोरेज भर गई — डाउनलोड रद्द किया गया।"
                } else {
                    t.message ?: "डाउनलोड नहीं हो पाया।"
                }
                _lastError.value = "${entry.title}: $msg"
            } finally {
                jobs.remove(entry.id)
                _active.value = _active.value - entry.id
            }
        }
        jobs[entry.id] = job
    }

    private fun updateState(id: String, progress: Float, text: String) {
        _active.value = _active.value + (id to VoiceDownloadState(id, progress, text))
    }

    private suspend fun downloadFile(url: String, dest: File, onProgress: (Long, Long) -> Unit) {
        var conn = openWithRedirects(url)
        try {
            if (conn.responseCode != 200) error("डाउनलोड नहीं हुआ (HTTP ${conn.responseCode})")
            val total = conn.contentLengthLong
            conn.inputStream.use { input ->
                dest.outputStream().use { out ->
                    val buf = ByteArray(1 shl 16)
                    var done = 0L
                    var lastReport = 0L
                    while (true) {
                        coroutineContext.ensureActive()
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        done += n
                        val now = System.currentTimeMillis()
                        if (now - lastReport > 200) {
                            lastReport = now
                            onProgress(done, total)
                        }
                    }
                    onProgress(done, total)
                }
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun openWithRedirects(startUrl: String): HttpURLConnection {
        var url = startUrl
        var conn = URL(url).openConnection() as HttpURLConnection
        conn.instanceFollowRedirects = true
        conn.connectTimeout = 20_000
        conn.readTimeout = 60_000
        conn.setRequestProperty("User-Agent", "VaaniDub-Android/${BuildConfig.VERSION_NAME}")
        var hops = 0
        while (conn.responseCode in 300..399 && hops++ < 6) {
            val loc = conn.getHeaderField("Location") ?: break
            conn.disconnect()
            url = URL(URL(url), loc).toString()
            conn = URL(url).openConnection() as HttpURLConnection
            conn.instanceFollowRedirects = true
            conn.connectTimeout = 20_000
            conn.readTimeout = 60_000
            conn.setRequestProperty("User-Agent", "VaaniDub-Android/${BuildConfig.VERSION_NAME}")
        }
        return conn
    }

    private suspend fun extractTarBz2StrippingTop(archive: File, destDir: File) {
        val destCanon = destDir.canonicalPath + File.separator
        TarArchiveInputStream(BZip2CompressorInputStream(archive.inputStream().buffered())).use { tar ->
            while (true) {
                coroutineContext.ensureActive()
                val e = tar.nextEntry ?: break
                var name = e.name.replace('\\', '/').trimStart('/')
                if (name.startsWith("./")) name = name.removePrefix("./")
                val slash = name.indexOf('/')
                if (slash <= 0) continue
                val rel = name.substring(slash + 1)
                if (rel.isBlank() || rel.contains("..")) continue
                val target = File(destDir, rel)
                if (!target.canonicalPath.startsWith(destCanon)) continue
                if (e.isDirectory) {
                    target.mkdirs()
                } else {
                    target.parentFile?.mkdirs()
                    target.outputStream().use { tar.copyTo(it) }
                }
            }
        }
    }
}

/** Manages Android AudioFocus (API 26+) and noisy-audio route disconnects for dub audio. */
class DubAudioFocusHelper(
    context: Context,
    private val onLoss: (transient: Boolean) -> Unit,
    private val onGain: () -> Unit,
    private val onRouteChanged: () -> Unit,
) {
    private val appCtx = context.applicationContext
    private val audioManager = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val main = Handler(Looper.getMainLooper())
    private var focusRequest: AudioFocusRequest? = null
    private var focusRequestDucks = false
    private var hasFocus = false
    private var receiverRegistered = false

    /**
     * True while the dub plays over a WebView video (YouTube / web pages). A full AUDIOFOCUS_GAIN
     * from us makes the WebView's own media session lose focus and PAUSE the video — the dub then
     * stops too and nothing is ever heard. Asking for a transient, may-duck focus instead makes
     * the WebView only lower its volume (which is the ducking we want anyway).
     */
    var duckWebVideo: Boolean = false

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        main.post {
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS -> {
                    hasFocus = false
                    onLoss(false)
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                    onLoss(true)
                }
                AudioManager.AUDIOFOCUS_GAIN -> {
                    hasFocus = true
                    onGain()
                }
            }
        }
    }

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                main.post { onRouteChanged() }
            }
        }
    }

    fun request(): Boolean {
        val am = audioManager ?: return true
        registerReceiverIfNeeded()
        if (hasFocus && focusRequestDucks == duckWebVideo) return true
        if (focusRequest != null && focusRequestDucks != duckWebVideo) {
            focusRequest?.let { old -> runCatching { am.abandonAudioFocusRequest(old) } }
            focusRequest = null
            hasFocus = false
        }
        val gainType = if (duckWebVideo) AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK else AudioManager.AUDIOFOCUS_GAIN
        focusRequestDucks = duckWebVideo
        val req = focusRequest ?: AudioFocusRequest.Builder(gainType)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAcceptsDelayedFocusGain(true)
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener(focusListener, main)
            .build()
            .also { focusRequest = it }
        val rc = runCatching { am.requestAudioFocus(req) }.getOrDefault(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        hasFocus = (rc == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        return hasFocus
    }

    fun abandon() {
        hasFocus = false
        focusRequest?.let { req ->
            runCatching { audioManager?.abandonAudioFocusRequest(req) }
        }
        unregisterReceiver()
    }

    private fun registerReceiverIfNeeded() {
        if (receiverRegistered) return
        receiverRegistered = true
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                appCtx.registerReceiver(noisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                appCtx.registerReceiver(noisyReceiver, filter)
            }
        }
    }

    private fun unregisterReceiver() {
        if (!receiverRegistered) return
        receiverRegistered = false
        runCatching { appCtx.unregisterReceiver(noisyReceiver) }
    }
}

/** Plays synthesized mono float PCM audio through AudioTrack with zero double-audio guarantee and stall watchdog. */
class PcmPlayer {
    private var track: AudioTrack? = null
    @Volatile var playing = false
        private set
    @Volatile var paused = false
        private set
    @Volatile var lastBufferScheduledAtMs = 0L
        private set
    @Volatile private var generation = 0
    private val main = Handler(Looper.getMainLooper())
    private var watchdogRunnable: Runnable? = null

    fun play(samples: FloatArray, sampleRate: Int, onDone: () -> Unit): Boolean {
        stop()
        if (samples.isEmpty() || sampleRate <= 0) {
            onDone()
            return false
        }
        val gen = ++generation
        val t = runCatching {
            AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(samples.size * 4)
                .build()
        }.getOrNull() ?: run {
            onDone()
            return false
        }

        val written = t.write(samples, 0, samples.size, AudioTrack.WRITE_BLOCKING)
        if (written <= 0) {
            runCatching { t.release() }
            onDone()
            return false
        }
        t.notificationMarkerPosition = (written - 1).coerceAtLeast(1)
        t.setPlaybackPositionUpdateListener(object : AudioTrack.OnPlaybackPositionUpdateListener {
            override fun onMarkerReached(track: AudioTrack?) {
                if (gen == generation) {
                    clearWatchdog()
                    playing = false
                    paused = false
                    onDone()
                }
            }
            override fun onPeriodicNotification(track: AudioTrack?) {}
        }, main)

        track = t
        playing = true
        paused = false
        val startedOk = runCatching { t.play(); true }.getOrDefault(false)
        if (!startedOk) {
            stop()
            onDone()
            return false
        }
        lastBufferScheduledAtMs = System.currentTimeMillis()

        // Stall watchdog in case AudioTrack marker callback is dropped after route/focus change
        val expectedMs = ((samples.size.toDouble() / sampleRate.toDouble()) * 1000.0).toLong().coerceAtLeast(500L)
        val wd = Runnable {
            if (gen == generation && playing && !paused) {
                playing = false
                stop()
                onDone()
            }
        }
        watchdogRunnable = wd
        main.postDelayed(wd, expectedMs + 2500L)
        return true
    }

    private fun clearWatchdog() {
        watchdogRunnable?.let { main.removeCallbacks(it) }
        watchdogRunnable = null
    }

    fun pause() {
        track?.let {
            if (it.playState == AudioTrack.PLAYSTATE_PLAYING) {
                runCatching { it.pause() }
                paused = true
            }
        }
    }

    fun resume() {
        track?.let {
            if (it.playState == AudioTrack.PLAYSTATE_PAUSED) {
                runCatching { it.play() }
                paused = false
            }
        }
    }

    fun stop() {
        generation++
        clearWatchdog()
        playing = false
        paused = false
        track?.let {
            runCatching { it.pause() }
            runCatching { it.flush() }
            runCatching { it.stop() }
            runCatching { it.release() }
        }
        track = null
    }
}
