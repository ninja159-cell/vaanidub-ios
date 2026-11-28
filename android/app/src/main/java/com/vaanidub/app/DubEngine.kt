package com.vaanidub.app

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

/** What the engine needs from a player (ExoPlayer for files, the YouTube page for YouTube). */
interface DubPlayback {
    fun setOriginalLevel(level: Float)
    fun setRate(rate: Float)
}

/** The Android text-to-speech engine (Google voices), shared by the whole app. */
object SystemTts {
    var tts: TextToSpeech? = null
        private set
    @Volatile var ready = false
        private set
    private val listeners = mutableMapOf<String, (Boolean) -> Unit>()
    private val startListeners = mutableMapOf<String, () -> Unit>()
    private val main = Handler(Looper.getMainLooper())

    fun init(context: Context) {
        if (tts != null) return
        tts = TextToSpeech(context.applicationContext) { status ->
            ready = status == TextToSpeech.SUCCESS
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(id: String?) { id?.let { k -> main.post { startListeners.remove(k)?.invoke() } } }
                override fun onDone(id: String?) { id?.let { k -> main.post { listeners.remove(k)?.invoke(true) } } }
                @Deprecated("Deprecated in Java")
                override fun onError(id: String?) { id?.let { k -> main.post { listeners.remove(k)?.invoke(false) } } }
                override fun onStop(id: String?, interrupted: Boolean) { id?.let { k -> main.post { listeners.remove(k)?.invoke(false) } } }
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

    /** Google voice names tell the gender for the common Hindi voices. */
    fun label(v: Voice): String {
        val n = v.name.lowercase()
        val gender = when {
            Regex("-x-(hid|hie|hic-?m|iom|iol)").containsMatchIn(n) || n.contains("male") && !n.contains("female") -> "पुरुष"
            Regex("-x-(hia|hic|cfn|sfg|tpf)").containsMatchIn(n) || n.contains("female") -> "महिला"
            else -> ""
        }
        val q = if (v.quality >= Voice.QUALITY_HIGH) "बढ़िया" else "सामान्य"
        return "Android · ${v.name.substringAfter("-x-").substringBefore("-")} · $q ${gender}".trim()
    }

    fun speak(text: String, voice: Voice?, lang: DubLanguage, rate: Float, pitch: Float, onStart: () -> Unit, onDone: (Boolean) -> Unit) {
        val t = tts
        if (t == null || !ready) { onDone(false); return }
        if (voice != null) t.voice = voice else t.language = lang.locale
        t.setSpeechRate(rate)
        t.setPitch(pitch)
        val id = "vd" + System.nanoTime()
        listeners[id] = onDone
        startListeners[id] = onStart
        t.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle(), id)
    }

    fun stop() { tts?.stop() }
}

/**
 * Speaks dub lines in time with a playing video: picks the line for the current time, fits its speed
 * into the gap, lowers the original audio while it talks and slows the video a little when behind.
 */
class DubEngine(private val context: Context) {
    private val _lines = MutableStateFlow<List<DubLine>>(emptyList())
    val lines: StateFlow<List<DubLine>> = _lines
    private val _current = MutableStateFlow<DubLine?>(null)
    val current: StateFlow<DubLine?> = _current
    private val _slowed = MutableStateFlow(false)
    val slowed: StateFlow<Boolean> = _slowed

    var playback: DubPlayback? = null
    var language = DubLanguage.HI
    var voiceMode = VoiceMode.NARRATOR
    var originalLevel = 0.25f
    var autoSlow = true
    var voiceId = ""
    /** Live mode: lines arrive a little after they were said; speak them as soon as they come. */
    var live = false

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val pcm = PcmPlayer()
    private val main = Handler(Looper.getMainLooper())
    private var busy = false
    private var token = 0
    private var next = 0
    private var lastTime = -1.0
    private var pausedByVideo = false
    private var restore: Runnable? = null

    // Auto-slow tuning (same as iOS): a gentler slowdown with a minimum dwell + catch-up margin and
    // no redundant rate changes, so the picture doesn't judder each time speed switches.
    private var slowedSince = 0.0
    private var lastRate = 1f
    private fun setRate(r: Float) {
        if (kotlin.math.abs(r - lastRate) < 0.001f) return
        lastRate = r
        playback?.setRate(r)
    }

    fun setLines(new: List<DubLine>) {
        _lines.value = new.sortedBy { it.start }
        resync(maxOf(lastTime, 0.0))
    }

    fun append(more: List<DubLine>) {
        if (more.isEmpty()) return
        _lines.value = (_lines.value + more).sortedBy { it.start }
        resync(maxOf(lastTime, 0.0), keepSpeaking = true)
    }

    fun stop() {
        silence()
        _current.value = null
        if (_slowed.value) { setRate(1f); _slowed.value = false }
        playback?.setOriginalLevel(1f)
    }

    fun release() { stop() }

    private fun silence() {
        token++
        busy = false
        pausedByVideo = false
        SystemTts.stop()
        pcm.stop()
    }

    private fun resync(t: Double, keepSpeaking: Boolean = false) {
        if (!keepSpeaking) { silence(); _current.value = null }
        val l = _lines.value
        next = l.indexOfFirst { it.end > t + 0.2 && it.start > t - 1.0 }.let { if (it < 0) l.size else it }
        if (keepSpeaking) _current.value?.let { cur ->
            val i = l.indexOfFirst { it.id == cur.id }
            if (i >= 0) next = maxOf(next, i + 1)
        }
    }

    /** Call ~10× a second with the video time. */
    fun tick(t: Double, playing: Boolean) {
        val l = _lines.value
        try {
            if (!playing) {
                if (pcm.playing) { pcm.pause(); pausedByVideo = true }
                return
            }
            if (pausedByVideo) { pcm.resume(); pausedByVideo = false }
            if (!live && lastTime >= 0 && (t < lastTime - 0.6 || t > lastTime + 2.5)) { stop(); resync(t) }
            val late = if (live) 8.0 else 0.4
            while (next < l.size && l[next].end < t - late && !busy) next++
            if (next < l.size && l[next].start <= t + 0.1) {
                if (!busy) { speak(l[next], t); next++ }
                else if (autoSlow && t - l[next].start > 0.7 && !_slowed.value) {
                    setRate(0.93f); _slowed.value = true; slowedSince = t
                }
            }
            // Return to normal speed only once comfortably caught up AND after a short hold, so the
            // rate doesn't flicker between slow and normal (which is what looked like stutter).
            if (_slowed.value) {
                val caughtUp = !busy || next >= l.size || l[next].start > t + 0.5
                if (caughtUp && t - slowedSince > 0.5) { setRate(1f); _slowed.value = false }
            }
        } finally { lastTime = t }
    }

    private sealed class Choice {
        data class Pack(val pack: VoicePack, val sid: Int) : Choice()
        data class Sys(val voice: Voice?, val pitch: Float) : Choice()
    }

    private fun choose(line: DubLine): Choice {
        val sys = SystemTts.voices(language)
        val preferredSys = voiceId.removePrefix("sys:").takeIf { voiceId.startsWith("sys:") }
            ?.let { n -> sys.firstOrNull { it.name == n } }
        val packsOK = language == DubLanguage.HI && VoiceLibrary.packs(context).isNotEmpty()
        val f0 = line.pitch
        if (voiceMode == VoiceMode.PER_CHAR && f0 != null) {
            if (packsOK) VoiceLibrary.forPitch(context, f0)?.let { return Choice.Pack(it.first, it.second) }
            val male = sys.firstOrNull { SystemTts.label(it).endsWith("पुरुष") }
            val female = sys.firstOrNull { SystemTts.label(it).endsWith("महिला") }
            return when {
                f0 < 110 -> Choice.Sys(male ?: preferredSys, if (male != null) 0.9f else 0.75f)
                f0 < 165 -> Choice.Sys(male ?: preferredSys, if (male != null) 1.05f else 0.88f)
                f0 < 260 -> Choice.Sys(female ?: preferredSys, 1.0f)
                else -> Choice.Sys(female ?: preferredSys, 1.3f)
            }
        }
        if (packsOK) {
            VoiceLibrary.resolve(context, voiceId)?.let { return Choice.Pack(it.first, it.second) }
            if (preferredSys == null) VoiceLibrary.defaultNarrator(context)?.let { return Choice.Pack(it.first, it.second) }
        }
        return Choice.Sys(preferredSys ?: sys.firstOrNull(), 1.0f)
    }

    private fun speak(line: DubLine, t: Double) {
        val following = _lines.value.firstOrNull { it.start > line.start + 0.05 }
        val until = following?.start ?: (line.end + 0.8)
        val available = if (live) maxOf(0.8, line.end - line.start + 0.3) else maxOf(0.8, until - maxOf(t, line.start))
        val estimate = line.text.length / language.charsPerSecond
        val factor = (estimate / available).coerceIn(1.0, 1.45).toFloat()
        _current.value = line
        busy = true
        val my = ++token
        when (val c = choose(line)) {
            is Choice.Pack -> scope.launch {
                val audio = c.pack.synthesize(line.text, c.sid, factor)
                if (my != token) return@launch
                if (audio == null) { speakSystem(line, null, 1f, factor, my); return@launch }
                started()
                pcm.play(audio.first, audio.second) { if (my == token) finished() }
                if (pausedByVideo) pcm.pause()
            }
            is Choice.Sys -> speakSystem(line, c.voice, c.pitch, factor, my)
        }
    }

    private fun speakSystem(line: DubLine, voice: Voice?, pitch: Float, factor: Float, my: Int) {
        SystemTts.speak(line.text, voice, language, factor, pitch,
            onStart = { if (my == token) started() },
            onDone = { if (my == token) finished() })
    }

    private fun started() {
        restore?.let { main.removeCallbacks(it) }
        playback?.setOriginalLevel(originalLevel)
    }

    private fun finished() {
        busy = false
        _current.value = null
        restore?.let { main.removeCallbacks(it) }
        val r = Runnable { if (!busy) playback?.setOriginalLevel(1f) }
        restore = r
        main.postDelayed(r, 350)
    }
}
