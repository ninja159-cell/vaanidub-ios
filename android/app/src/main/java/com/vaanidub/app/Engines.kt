package com.vaanidub.app

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.OfflineTtsModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsVitsModelConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream
import kotlin.coroutines.resume

/** Small helpers for the JS files shipped in assets/js (shared with the iPhone app). */
object Assets {
    fun js(context: Context, name: String): String =
        context.assets.open("js/$name.js").bufferedReader().use { it.readText() }

    /** window.webkit.messageHandlers shim → Android JavascriptInterface "VDAndroid". */
    const val SHIM = """
        (function(){ if (window.webkit && window.webkit.messageHandlers) return;
          function h(name){ return { postMessage: function(m){ try { VDAndroid.post(name, JSON.stringify(m)); } catch(e){} } }; }
          window.webkit = { messageHandlers: { vd: h('vd'), vdweb: h('vdweb') } };
        })();
    """

    fun youtubeScript(context: Context): String {
        val sb = StringBuilder(SHIM)
        sb.append(js(context, "yt-hook")).append("\n")
        sb.append("var __vdMods = window.__vdMods || {}; window.__vdMods = __vdMods;\n")
        for (m in listOf("tracks", "captions")) {
            sb.append("__vdMods['$m'] = (function(){ var module = { exports: {} }; var exports = module.exports;\n")
            sb.append(js(context, m)).append("\n; return module.exports; })();\n")
        }
        // the page part waits for the DOM itself
        sb.append("(function(){ function go(){ ").append(js(context, "yt-page")).append(" } ")
        sb.append("if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', go); else go(); })();")
        return sb.toString()
    }
}

/**
 * Runs the desktop app's hinglish.js (unchanged) in a hidden WebView:
 * formal Hindi -> the everyday Hindi people speak, with common English words.
 */
@SuppressLint("SetJavaScriptEnabled")
object Hinglish {
    private var web: WebView? = null
    private var ready = false
    private val main = Handler(Looper.getMainLooper())

    fun init(context: Context) {
        main.post {
            if (web != null) return@post
            val w = WebView(context.applicationContext)
            w.settings.javaScriptEnabled = true
            w.loadDataWithBaseURL("about:blank", "<html></html>", "text/html", "utf-8", null)
            val src = "var module = { exports: {} }; var exports = module.exports;\n" + Assets.js(context, "hinglish") +
                "\n; window.__toHinglish = module.exports.toHinglish; 'ok';"
            w.postDelayed({ w.evaluateJavascript(src) { ready = true } }, 300)
            web = w
        }
    }

    suspend fun convert(hindi: String, english: String?): String {
        val w = web ?: return hindi
        if (!ready) return hindi
        val js = "window.__toHinglish ? window.__toHinglish(${JSONObject.quote(hindi)}, ${JSONObject.quote(english ?: "")}) : null"
        val out = withTimeoutOrNull(3000) {
            suspendCancellableCoroutine<String?> { cont ->
                main.post { w.evaluateJavascript(js) { r -> if (cont.isActive) cont.resume(r) } }
            }
        } ?: return hindi
        if (out == "null" || out.length < 2) return hindi
        return try { JSONObject("{\"v\":$out}").getString("v").ifBlank { hindi } } catch (e: Exception) { hindi }
    }
}

/**
 * Offline Piper/VITS voices run with sherpa-onnx. Packs live in filesDir/voices/<name>/ (model .onnx +
 * tokens.txt) with espeak data in filesDir/voices/espeak-ng-data. They are imported from a zip in
 * Settings (or bundled later for the commercial voices). Without packs the Android voices are used.
 */
class VoicePack(val name: String, val dir: File, val dataDir: File, val model: File) {
    data class Speaker(val id: String, val sid: Int, val title: String)

    val speakers: List<Speaker> = titles(name).mapIndexed { i, t -> Speaker("pack:$name:$i", i, t) }
    private val exec = Executors.newSingleThreadExecutor()
    @Volatile private var tts: OfflineTts? = null
    @Volatile var failed = false
        private set

    companion object {
        fun titles(name: String): List<String> = when (name) {
            "vaani" -> listOf("वाणी · कहानीकार (आदमी)", "वाणी · गंभीर आदमी", "वाणी · जवान आदमी", "वाणी · औरत", "वाणी · लड़की")
            "vaanidub" -> listOf("VaaniDub · कहानीकार (आदमी)", "VaaniDub · गंभीर आदमी", "VaaniDub · जवान आदमी", "VaaniDub · औरत", "VaaniDub · लड़की")
            "rohan" -> listOf("रोहन · असली आदमी की आवाज़")
            "pratham" -> listOf("प्रथम · असली आदमी की आवाज़")
            else -> listOf(name)
        }
    }

    private fun engine(): OfflineTts? {
        tts?.let { return it }
        if (failed) return null
        return try {
            val cfg = OfflineTtsConfig(
                model = OfflineTtsModelConfig(
                    vits = OfflineTtsVitsModelConfig(
                        model = model.absolutePath,
                        tokens = File(dir, "tokens.txt").absolutePath,
                        dataDir = dataDir.absolutePath,
                        // Warmer, more conversational delivery (same as iOS): a touch more rhythm
                        // variation and a slightly quicker pace so it sounds like talking, not a story.
                        noiseScale = 0.70f,
                        noiseScaleW = 0.9f,
                        lengthScale = 0.94f,
                    ),
                    numThreads = 2,
                ),
            )
            OfflineTts(config = cfg).also { tts = it }
        } catch (t: Throwable) {
            failed = true
            null
        }
    }

    fun warmUp() { exec.execute { engine() } }

    suspend fun synthesize(text: String, sid: Int, speed: Float): Pair<FloatArray, Int>? =
        suspendCancellableCoroutine { cont ->
            exec.execute {
                val r = try {
                    engine()?.generate(text, sid, speed)?.let { if (it.samples.isEmpty()) null else it.samples to it.sampleRate }
                } catch (t: Throwable) { null }
                if (cont.isActive) cont.resume(r)
            }
        }
}

object VoiceLibrary {
    private val narratorOrder = listOf("vaanidub", "rohan", "pratham", "vaani")
    @Volatile private var cache: List<VoicePack>? = null

    fun root(context: Context) = File(context.filesDir, "voices")

    fun packs(context: Context): List<VoicePack> {
        cache?.let { return it }
        val root = root(context)
        val shared = File(root, "espeak-ng-data")
        val out = (root.listFiles() ?: emptyArray()).filter { it.isDirectory && it.name != "espeak-ng-data" }.mapNotNull { dir ->
            val model = dir.listFiles()?.firstOrNull { it.extension.equals("onnx", true) } ?: return@mapNotNull null
            if (!File(dir, "tokens.txt").exists()) return@mapNotNull null
            val own = File(dir, "espeak-ng-data")
            val data = if (own.exists()) own else shared
            if (!data.exists()) return@mapNotNull null
            VoicePack(dir.name.lowercase(), dir, data, model)
        }.sortedBy { narratorOrder.indexOf(it.name).let { i -> if (i < 0) 99 else i } }
        cache = out
        return out
    }

    fun invalidate() { cache = null }

    private fun pack(context: Context, name: String) = packs(context).firstOrNull { it.name == name && !it.failed }

    fun resolve(context: Context, id: String?): Pair<VoicePack, Int>? {
        val p = id?.split(':') ?: return null
        if (p.size != 3 || p[0] != "pack") return null
        val pk = pack(context, p[1]) ?: return null
        return pk to (p[2].toIntOrNull() ?: 0)
    }

    fun defaultNarrator(context: Context): Pair<VoicePack, Int>? {
        for (n in narratorOrder) pack(context, n)?.let { return it to 0 }
        return packs(context).firstOrNull { !it.failed }?.let { it to 0 }
    }

    fun forPitch(context: Context, f0: Double): Pair<VoicePack, Int>? {
        fun p(n: String) = pack(context, n)
        return when {
            f0 < 110 -> p("vaanidub")?.let { it to 1 } ?: p("rohan")?.let { it to 0 } ?: p("vaani")?.let { it to 1 }
            f0 < 165 -> p("vaanidub")?.let { it to 2 } ?: p("pratham")?.let { it to 0 } ?: p("vaani")?.let { it to 2 }
            f0 < 260 -> p("vaanidub")?.let { it to 3 } ?: p("vaani")?.let { it to 3 }
            else -> p("vaanidub")?.let { it to 4 } ?: p("vaani")?.let { it to 4 }
        }
    }

    /** Imports a zip holding voices/... (or <pack>/... + espeak-ng-data/...) into filesDir/voices. */
    suspend fun importZip(context: Context, uri: android.net.Uri): Result<Int> = withContext(Dispatchers.IO) {
        runCatching {
            val root = root(context).apply { mkdirs() }
            var count = 0
            context.contentResolver.openInputStream(uri)!!.use { input ->
                ZipInputStream(input.buffered()).use { zip ->
                    while (true) {
                        val e = zip.nextEntry ?: break
                        var name = e.name.replace('\\', '/').trimStart('/')
                        if (name.startsWith("voices/")) name = name.removePrefix("voices/")
                        if (e.isDirectory || name.isBlank() || name.contains("..")) continue
                        val f = File(root, name)
                        f.parentFile?.mkdirs()
                        f.outputStream().use { zip.copyTo(it) }
                        count++
                    }
                }
            }
            invalidate()
            count
        }
    }
}

/** Plays synthesized mono float audio. */
class PcmPlayer {
    private var track: AudioTrack? = null
    @Volatile var playing = false
        private set
    private var generation = 0

    fun play(samples: FloatArray, sampleRate: Int, onDone: () -> Unit) {
        stop()
        val gen = ++generation
        val t = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                .setSampleRate(sampleRate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(samples.size * 4)
            .build()
        t.write(samples, 0, samples.size, AudioTrack.WRITE_BLOCKING)
        t.notificationMarkerPosition = samples.size - 1
        t.setPlaybackPositionUpdateListener(object : AudioTrack.OnPlaybackPositionUpdateListener {
            override fun onMarkerReached(track: AudioTrack?) {
                if (gen == generation) { playing = false; onDone() }
            }
            override fun onPeriodicNotification(track: AudioTrack?) {}
        }, Handler(Looper.getMainLooper()))
        track = t
        playing = true
        t.play()
    }

    fun pause() { track?.let { if (it.playState == AudioTrack.PLAYSTATE_PLAYING) it.pause() } }
    fun resume() { track?.let { if (it.playState == AudioTrack.PLAYSTATE_PAUSED) it.play() } }

    fun stop() {
        generation++
        playing = false
        track?.let { runCatching { it.stop() }; it.release() }
        track = null
    }
}
