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
import kotlinx.coroutines.sync.withLock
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
    // Caption-based dub (the video's own subtitles).
    val usingCaptions = MutableStateFlow(false)
    private var capPrepared = false
    private var capTranslate = false
    private var capLang: String? = null
    private var lastCue = ""
    private var capId = 0
    private val capMutex = kotlinx.coroutines.sync.Mutex()
    private var capListener: androidx.media3.common.Player.Listener? = null

    private fun hasTextTrack(): Boolean =
        player.currentTracks.groups.any { it.type == androidx.media3.common.C.TRACK_TYPE_TEXT && it.isSupported }

    private fun startCaptionDub(): Boolean {
        if (!hasTextTrack()) return false
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(androidx.media3.common.C.TRACK_TYPE_TEXT, false)
            .setSelectUndeterminedTextLanguage(true)
            .build()
        val grp = player.currentTracks.groups.firstOrNull { it.type == androidx.media3.common.C.TRACK_TYPE_TEXT }
        capLang = grp?.mediaTrackGroup?.getFormat(0)?.language
        val l = object : androidx.media3.common.Player.Listener {
            override fun onCues(cueGroup: androidx.media3.common.text.CueGroup) {
                val text = cueGroup.cues.joinToString(" ") { it.text?.toString() ?: "" }.trim()
                if (text.isNotBlank()) scope.launch { speakCue(player.currentPosition / 1000.0, text) }
            }
        }
        capListener = l
        player.addListener(l)
        usingCaptions.value = true
        finished.value = true                 // cues drive it live; never gate playback
        processedUntil.value = Double.MAX_VALUE
        status.value = "सबटाइटल से डब हो रहा है…"
        return true
    }

    private suspend fun speakCue(t: Double, text: String) = capMutex.withLock {
        if (text == lastCue) return@withLock
        lastCue = text
        val src = capLang?.ifBlank { null } ?: "en"
        if (!capPrepared) {
            capPrepared = true
            capTranslate = !LangUtil.same(src, target.code) && translate.prepare(src, target) { status.value = it }
            status.value = "सबटाइटल से ${target.hindiName} डब चल रहा है"
        }
        var out = if (capTranslate) translate.translate(listOf(text)).firstOrNull() ?: text else text
        if (target == DubLanguage.HI && prefs.hinglish) out = Hinglish.convert(out, if (LangUtil.same(src, "en")) text else null)
        engine.append(listOf(DubLine(capId++, t, t + 3.0, text, out)))
    }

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
        // Prefer the video's own subtitles — instant dub, no listening. Wait briefly for the track list.
        repeat(15) { if (!hasTextTrack()) delay(150) }
        if (startCaptionDub()) return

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
            "audio" -> if (m.optBoolean("ok")) {
                engine.stop(); engine.setLines(emptyList())
                noCaptions.value = false; warning.value = null
                status.value = "YouTube की अपनी ${target.hindiName} आवाज़ चल रही है — अलग डब की ज़रूरत नहीं।"
            }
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
    /** receives the live-capture messages (pcm / tick / attached / capfail) */
    var onLive: ((JSONObject) -> Unit)? = null
    var web: WebView? = null
        private set
    val videos = MutableStateFlow<List<String>>(emptyList())
    val onlyStreams = MutableStateFlow(false)
    val picked = MutableStateFlow(false)
    val count = MutableStateFlow(0)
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
                if (o.optString("type") != "videos") { main.post { onLive?.invoke(o) }; return }
                val urls = o.optJSONArray("urls")?.let { a -> (0 until a.length()).map { a.getString(it) } } ?: emptyList()
                main.post {
                    videos.value = urls
                    onlyStreams.value = urls.isEmpty() && o.optBoolean("blob")
                    picked.value = o.optBoolean("picked")
                    count.value = o.optInt("count")
                }
            }
        }, "VDAndroid")
        val script = Assets.SHIM + Assets.js(context, "web-find") + "\n" + Assets.js(context, "web-capture")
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
        web = w
        return w
    }

    fun js(code: String) { web?.evaluateJavascript(code, null) }

    /** Let the person tap the exact video they want (instead of the app guessing). */
    fun pickVideo() { js("window.__vdPick && __vdPick()") }
    fun clearPick() { js("window.__vdClearPick && __vdClearPick()") }
}

/**
 * Live dub for any website (Instagram reels etc.): the page streams the playing video's sound
 * (16 kHz) into the app; VAD cuts it into sentences, Whisper writes them, ML Kit translates and the
 * voices speak them a moment after they were said — like a live interpreter. Nothing is saved.
 */
class LiveDubSession(context: Context, prefs: Prefs, private val finder: WebFinder) : DubSession(context, prefs) {
    val active = MutableStateFlow(false)
    private val translate = Translate()
    private var vad: com.k2fsa.sherpa.onnx.Vad? = null
    private var ready = false
    private var baseTime = -1.0          // video time at sample 0 of the current stream
    private var fed = 0L                 // samples fed since baseTime
    private var pending = FloatList()
    private var lastT = -1.0
    private var lastSrc = ""
    private var lang: String? = null
    private var doTranslate = false
    private var pivot = false
    private var nextId = 0
    private val queue = kotlinx.coroutines.channels.Channel<Triple<Double, Double, FloatArray>>(kotlinx.coroutines.channels.Channel.UNLIMITED)

    init {
        engine.live = true
        finder.onLive = { onMessage(it) }
        scope.launch { worker() }
    }

    fun start() {
        if (active.value) return
        active.value = true
        status.value = "वीडियो चलाइए…"
        // Begin capturing now: if the video has subtitles we dub from them instantly. The speech
        // model loads in the background only for videos that have no captions.
        finder.js("window.__vdCap && __vdCap.start()")
        syncPanel()
        scope.launch {
            runCatching {
                Asr.ensure(context, prefs.model) { if (!capPrepared) status.value = it }
                vad = Asr.newVad()
                ready = true
            }.onFailure { if (!capPrepared) warning.value = it.message }
        }
    }

    fun stop() {
        active.value = false
        capPrepared = false; capLang = null
        finder.js("window.__vdCap && __vdCap.stop(); window.__vdCap && __vdCap.setGain(1)")
        engine.stop()
        status.value = ""
        syncPanel()
    }

    override fun setOriginalLevel(level: Float) { finder.js("window.__vdCap && __vdCap.setGain($level)") }
    override fun setRate(rate: Float) { finder.js("window.__vdCap && __vdCap.setRate($rate)") }

    private fun resetStream() {
        vad?.reset(); pending = FloatList(); baseTime = -1.0; fed = 0
        engine.setLines(emptyList())
    }

    private var capLang: String? = null
    private var capPrepared = false
    private var capTranslate = false
    private val capMutex = kotlinx.coroutines.sync.Mutex()

    private fun onMessage(m: JSONObject) {
        when (m.optString("type")) {
            "tick" -> {
                val t = m.optDouble("t", 0.0)
                val src = m.optString("src")
                // another reel / a jump back: start over
                if ((lastSrc.isNotEmpty() && src != lastSrc) || (lastT >= 0 && t < lastT - 2.0)) resetStream()
                lastSrc = src; lastT = t
                if (active.value) engine.tick(t, m.optBoolean("playing"))
            }
            // the video has its own subtitles — dub straight from them, no listening needed
            "capmode" -> { capLang = m.optString("lang").ifBlank { null }; if (active.value) status.value = "सबटाइटल से डब हो रहा है…" }
            "cue" -> if (active.value) scope.launch { speakCue(m.optDouble("start"), m.optDouble("end"), m.optString("text"), m.optString("lang")) }
            "capfail" -> warning.value = "इस साइट की आवाज़ नहीं पकड़ पाया: " + m.optString("message")
            "pcm" -> if (active.value && ready) feed(m.optDouble("t", 0.0), m.optString("data"))
            "panel" -> when (m.optString("action")) {
                "toggle" -> { if (active.value) stop() else start() }
                "pick" -> finder.pickVideo()
            }
        }
    }

    private suspend fun speakCue(start: Double, end: Double, text: String, lang0: String) = capMutex.withLock {
        if (text.isBlank()) return@withLock
        val src = lang0.ifBlank { capLang ?: "en" }
        if (!capPrepared) {
            capPrepared = true
            capTranslate = !LangUtil.same(src, target.code) && translate.prepare(src, target) { status.value = it }
            status.value = "सबटाइटल से ${target.hindiName} डब चल रहा है"
        }
        var out = if (capTranslate) translate.translate(listOf(text)).firstOrNull() ?: text else text
        if (target == DubLanguage.HI && prefs.hinglish) out = Hinglish.convert(out, if (LangUtil.same(src, "en")) text else null)
        engine.append(listOf(DubLine(nextId++, start, end, text, out)))
    }

    private fun syncPanel() { finder.js("window.__vdPanelSet && __vdPanelSet({on:${active.value}})") }

    private fun feed(tEnd: Double, b64: String) {
        val bytes = android.util.Base64.decode(b64, android.util.Base64.DEFAULT)
        val sb = java.nio.ByteBuffer.wrap(bytes).order(java.nio.ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val n = sb.remaining()
        val chunk = FloatArray(n) { sb.get(it) / 32768f }
        if (baseTime < 0) baseTime = tEnd - n / 16000.0
        for (x in chunk) pending.add(x)
        val v = vad ?: return
        val all = pending.toArray()
        var i = 0
        while (i + 512 <= all.size) {
            v.acceptWaveform(all.copyOfRange(i, i + 512))
            i += 512
        }
        pending = FloatList().also { p -> for (k in i until all.size) p.add(all[k]) }
        fed += i
        while (!v.empty()) {
            val seg = v.front(); v.pop()
            val start = baseTime + seg.start / 16000.0
            queue.trySend(Triple(start, start + seg.samples.size / 16000.0, seg.samples))
        }
    }

    private suspend fun worker() {
        for ((start, end, samples) in queue) {
            if (!active.value) continue
            runCatching {
                var (text, l) = Asr.transcribe(context, prefs.model, samples, pivot)
                if (text.isBlank()) return@runCatching
                if (lang == null) {
                    lang = l.ifBlank { "en" }
                    if (!LangUtil.same(lang, target.code)) {
                        doTranslate = translate.prepare(lang!!, target) { status.value = it }
                        if (!doTranslate) {
                            pivot = true
                            doTranslate = target != DubLanguage.EN && translate.prepare("en", target) { status.value = it }
                            text = Asr.transcribe(context, prefs.model, samples, true).first
                        }
                    }
                    status.value = "लाइव डब चल रहा है (${LangUtil.displayName(lang!!)} → ${target.hindiName})"
                }
                var out = if (doTranslate) translate.translate(listOf(text)).first() else text
                if (target == DubLanguage.HI && prefs.hinglish) out = Hinglish.convert(out, if (pivot || LangUtil.same(lang, "en")) text else null)
                engine.append(listOf(DubLine(nextId++, start, end, text, out,
                    if (prefs.voiceMode == VoiceMode.PER_CHAR) AudioDecode.medianPitch(samples, 0, samples.size) else null)))
            }
        }
    }

    override fun close() {
        stop()
        queue.close()
        vad?.release()
        translate.close()
        super.close()
    }
}
