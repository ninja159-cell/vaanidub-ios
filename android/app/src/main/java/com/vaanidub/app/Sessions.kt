package com.vaanidub.app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.exoplayer.ExoPlayer
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Shared bits of a dub session. */
abstract class DubSession(val context: Context, val prefs: Prefs) : DubPlayback {
    val engine = DubEngine(context)
    val status = MutableStateFlow("")
    val warning = MutableStateFlow<String?>(null)
    protected val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    protected val target = prefs.target

    init {
        engine.playback = this
        engine.language = prefs.target
        engine.voiceMode = prefs.voiceMode
        engine.originalLevel = prefs.origVolume
        engine.autoSlow = prefs.autoSlow
        engine.voiceId = prefs.voiceId(prefs.target)
        if (prefs.target == DubLanguage.HI) {
            (VoiceLibrary.resolve(context, engine.voiceId) ?: VoiceLibrary.defaultNarrator(context))?.first?.warmUp()
        }
    }

    open fun close() { engine.release(); scope.cancel() }
}

/**
 * A video file: decode audio -> VAD + Whisper (on device) -> ML Kit translation -> Hinglish
 * -> voices in time with ExoPlayer. Playback starts as soon as the first lines are ready.
 */
class LocalDubSession(context: Context, prefs: Prefs, val path: String) : DubSession(context, prefs) {
    val player: ExoPlayer = ExoPlayer.Builder(context).build().apply {
        setMediaItem(MediaItem.fromUri(android.net.Uri.fromFile(File(path))))
        prepare()
    }
    val processedUntil = MutableStateFlow(0.0)
    val duration = MutableStateFlow(0.0)
    val finished = MutableStateFlow(false)
    val sourceLanguage = MutableStateFlow<String?>(null)
    private var waiting = true
    private var userPaused = false
    private var rate = 1f
    private val translate = Translate()
    private var work: Job? = null

    fun start() {
        scope.launch { clock() }
        work = scope.launch { runCatching { pipeline() }.onFailure {
            if (it !is kotlinx.coroutines.CancellationException) { warning.value = it.message ?: it.toString(); finished.value = true; status.value = "" }
        } }
    }

    private suspend fun clock() {
        while (scope.isActive) {
            val t = player.currentPosition / 1000.0
            val playing = player.isPlaying
            if (!finished.value && playing && t > processedUntil.value - 0.5) { player.pause(); waiting = true }
            if (waiting && (finished.value || processedUntil.value > t + 6)) {
                waiting = false
                if (!userPaused) player.play()
            }
            engine.tick(t, player.isPlaying)
            delay(100)
        }
    }

    fun userPlayPause(play: Boolean) { userPaused = !play }

    override fun setOriginalLevel(level: Float) { player.volume = level }
    override fun setRate(rate: Float) { this.rate = rate; player.playbackParameters = PlaybackParameters(rate) }

    private suspend fun pipeline() {
        val model = prefs.model
        status.value = if (Asr.isDownloaded(context, model)) "वीडियो की आवाज़ निकाल रहा हूँ…" else "मॉडल तैयार हो रहा है…"
        val modelJob = scope.launch { Asr.ensure(context, model) { status.value = it } }
        val samples = AudioDecode.decode16k(path)
        duration.value = samples.size / 16000.0
        modelJob.join()
        status.value = "बोली ढूँढ रहा हूँ…"
        val segs = Asr.segments(samples)
        if (segs.isEmpty()) { warning.value = "इस वीडियो में बोली नहीं मिली।"; finished.value = true; status.value = ""; return }

        var lang: String? = null
        var doTranslate = false
        var pivot = false
        var id = 0
        val batch = ArrayList<Heard>()
        suspend fun flush(upTo: Int) {
            if (batch.isEmpty()) { processedUntil.value = upTo / 16000.0; return }
            var texts = batch.map { it.text }
            if (doTranslate) texts = translate.translate(texts)
            if (target == DubLanguage.HI && prefs.hinglish) {
                val english = pivot || LangUtil.same(lang, "en")
                texts = texts.mapIndexed { i, t -> Hinglish.convert(t, if (english) batch[i].text else null) }
            }
            val lines = batch.mapIndexed { i, h ->
                DubLine(id++, h.start, h.end, h.text, texts[i],
                    if (prefs.voiceMode == VoiceMode.PER_CHAR) AudioDecode.medianPitch(samples, h.samplesFrom, h.samplesTo) else null)
            }.filter { it.text.isNotBlank() }
            engine.append(lines)
            batch.clear()
            processedUntil.value = upTo / 16000.0
        }

        for ((n, s) in segs.withIndex()) {
            status.value = "सुन रहा हूँ और अनुवाद कर रहा हूँ… ${clock(s.first / 16000.0)} / ${clock(duration.value)}"
            val piece = samples.copyOfRange(s.first, minOf(s.second, samples.size))
            var (text, l) = Asr.transcribe(context, model, piece, pivot)
            if (lang == null && text.isNotBlank()) {
                lang = l.ifBlank { "en" }
                sourceLanguage.value = lang
                if (!LangUtil.same(lang, target.code)) {
                    doTranslate = translate.prepare(lang, target) { status.value = it }
                    if (!doTranslate) {
                        // ML Kit can't translate this language: Whisper turns it into English first
                        pivot = true
                        doTranslate = target != DubLanguage.EN && translate.prepare("en", target) { status.value = it }
                        warning.value = "${LangUtil.displayName(lang)} से सीधा अनुवाद नहीं होता, पहले English में बदल रहा हूँ।"
                        text = Asr.transcribe(context, model, piece, true).first
                    }
                }
            }
            if (text.isNotBlank()) batch.add(Heard(s.first / 16000.0, s.second / 16000.0, text, s.first, s.second))
            // hand lines over in small groups so playback can start early
            if (batch.size >= (if (n < 4) 1 else 4)) flush(s.second)
        }
        flush(samples.size)
        finished.value = true
        status.value = ""
    }

    override fun close() {
        work?.cancel()
        translate.close()
        player.release()
        super.close()
    }

    companion object {
        fun clock(t: Double): String {
            val s = t.toInt()
            return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
        }
    }
}

/** A YouTube video on m.youtube.com in a WebView, dubbed from its captions. */
@SuppressLint("SetJavaScriptEnabled")
class YouTubeDubSession(context: Context, prefs: Prefs, private var videoId: String) : DubSession(context, prefs) {
    val noCaptions = MutableStateFlow(false)
    private var web: WebView? = null
    private val main = Handler(Looper.getMainLooper())
    private val translate = Translate()
    private var started = false

    fun makeWebView(): WebView {
        val w = WebView(context)
        w.settings.javaScriptEnabled = true
        w.settings.domStorageEnabled = true
        w.settings.mediaPlaybackRequiresUserGesture = false
        w.webChromeClient = WebChromeClient()
        val script = Assets.youtubeScript(context)
        w.addJavascriptInterface(Bridge(), "VDAndroid")
        val earlyScript = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
        if (earlyScript) WebViewCompat.addDocumentStartJavaScript(w, script, setOf("*"))
        w.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val s = request.url.scheme ?: return false
                return s != "http" && s != "https"
            }
            override fun onPageFinished(view: WebView, url: String?) {
                if (!earlyScript) view.evaluateJavascript(script, null)
            }
        }
        status.value = "YouTube खुल रहा है…"
        w.loadUrl("https://m.youtube.com/watch?v=$videoId")
        web = w
        return w
    }

    inner class Bridge {
        @JavascriptInterface
        fun post(channel: String, json: String) {
            if (channel != "vd") return
            main.post { onMessage(runCatching { JSONObject(json) }.getOrNull() ?: return@post) }
        }
    }

    fun restart() {
        engine.stop(); engine.setLines(emptyList())
        noCaptions.value = false; warning.value = null
        js("window.__vd && __vd.start('${target.ytCode}')")
    }

    private fun js(code: String) { web?.evaluateJavascript(code, null) }

    override fun setOriginalLevel(level: Float) { js("window.__vd && __vd.setVolume($level)") }
    override fun setRate(rate: Float) { js("window.__vd && __vd.setRate($rate)") }

    private fun onMessage(m: JSONObject) {
        when (m.optString("type")) {
            "ready" -> if (!started) { started = true; restart() }
            "status" -> status.value = m.optString("text")
            "video" -> m.optString("videoId").takeIf { it.isNotBlank() && it != videoId }?.let { videoId = it; restart() }
            "tick" -> engine.tick(m.optDouble("t", 0.0), m.optBoolean("playing") && !m.optBoolean("ad"))
            "cues" -> scope.launch { handleCues(m) }
        }
    }

    private data class Chunk(val start: Double, val end: Double, val text: String)

    private fun chunks(a: JSONArray?): List<Chunk> = (0 until (a?.length() ?: 0)).mapNotNull { i ->
        val o = a!!.optJSONObject(i) ?: return@mapNotNull null
        Chunk(o.optDouble("start"), o.optDouble("end"), o.optString("text"))
    }

    private suspend fun handleCues(m: JSONObject) {
        if (m.optBoolean("none")) { noCaptions.value = true; status.value = ""; return }
        val srcLang = m.optString("srcLang")
        val translated = m.optBoolean("translated")
        val lines = chunks(m.optJSONArray("chunks"))
        val src = chunks(m.optJSONArray("srcChunks"))
        var texts = lines.map { it.text }
        if (!translated && !LangUtil.same(srcLang, target.code)) {
            status.value = "फोन पर अनुवाद कर रहा हूँ…"
            if (translate.prepare(srcLang, target) { status.value = it }) texts = translate.translate(texts)
            else warning.value = "इस भाषा का अनुवाद उपलब्ध नहीं — मूल भाषा में बोल रहा हूँ।"
        }
        if (target == DubLanguage.HI && prefs.hinglish) {
            val english = LangUtil.same(srcLang, "en")
            texts = texts.mapIndexed { i, t ->
                val l = lines[i]
                val en = if (english) src.filter { it.end > l.start + 0.05 && it.start < l.end - 0.05 }.joinToString(" ") { it.text } else null
                Hinglish.convert(t, en)
            }
        }
        engine.setLines(lines.mapIndexed { i, c -> DubLine(i, c.start, c.end, src.getOrNull(i)?.text ?: "", texts[i]) })
        status.value = ""
    }

    override fun close() {
        js("window.__vd && __vd.stop()")
        web?.destroy(); web = null
        translate.close()
        super.close()
    }
}

/** Any other site: browse it and offer to dub videos that have a real file address. */
@SuppressLint("SetJavaScriptEnabled")
class WebFinder(private val context: Context, val start: String) {
    val videos = MutableStateFlow<List<String>>(emptyList())
    val onlyStreams = MutableStateFlow(false)
    val youtubeId = MutableStateFlow<String?>(null)
    private val main = Handler(Looper.getMainLooper())

    fun makeWebView(): WebView {
        val w = WebView(context)
        w.settings.javaScriptEnabled = true
        w.settings.domStorageEnabled = true
        w.settings.mediaPlaybackRequiresUserGesture = false
        w.webChromeClient = WebChromeClient()
        w.addJavascriptInterface(object {
            @JavascriptInterface
            fun post(channel: String, json: String) {
                if (channel != "vdweb") return
                val o = runCatching { JSONObject(json) }.getOrNull() ?: return
                val urls = o.optJSONArray("urls")?.let { a -> (0 until a.length()).map { a.getString(it) } } ?: emptyList()
                main.post { videos.value = urls; onlyStreams.value = urls.isEmpty() && o.optBoolean("blob") }
            }
        }, "VDAndroid")
        val script = Assets.SHIM + Assets.js(context, "web-find")
        w.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val url = request.url.toString()
                LinkRouter.youtubeId(url)?.let { youtubeId.value = it; return true }
                val s = request.url.scheme ?: return false
                return s != "http" && s != "https"
            }
            override fun onPageFinished(view: WebView, url: String?) { view.evaluateJavascript(script, null) }
        }
        w.loadUrl(start)
        return w
    }
}
