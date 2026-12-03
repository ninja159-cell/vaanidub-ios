package com.vaanidub.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.Voice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** What the engine needs from a player (ExoPlayer for local files, WebView for YouTube/web). */
interface DubPlayback {
    fun setOriginalLevel(level: Float)
    fun setRate(rate: Float)
}

/**
 * Prefetch DubEngine modeled on docs/desktop-reference/scheduler.js + iOS DubEngine.swift:
 * - 40 s lookahead pre-synthesis on a background coroutine with PCM cache
 * - Playback gate (`isFirstUpcomingLineReady`) so the first line is ready before playback rolls
 * - 0.12 s speak lead so lines start within <= 0.2 s
 * - Urgency preemption on seek or imminent lines, zero double audio on seek
 * - Original audio ducking, ±1 s timing offset, display-only SDH tags, last-resort auto-slow
 * - Per-line pitch male/female speaker selection
 */
class DubEngine(private val context: Context) {
    companion object {
        const val LOOKAHEAD_WINDOW = 40.0
        const val SPEAK_LEAD = 0.12
        private const val MAX_LATE_TOL = 1.35
        // Video slow-down = VaaniDub for Windows `_adapt`: never speed the video up or skip ahead;
        // slow it just enough (>= 0.85x) for the voice to finish as the video reaches the next line.
        const val MIN_SLOW_FACTOR = 0.85
        // Speak at most 15 % faster (faster TTS slurs and drops words); the rest is absorbed by the video slow-down.
        const val MAX_SYNTH_SPEED = 1.15
    }

    private val _lines = MutableStateFlow<List<DubLine>>(emptyList())
    val lines: StateFlow<List<DubLine>> = _lines
    private val _current = MutableStateFlow<DubLine?>(null)
    val current: StateFlow<DubLine?> = _current
    private val _isSpeakingNow = MutableStateFlow(false)
    val isSpeakingNow: StateFlow<Boolean> = _isSpeakingNow
    private val _slowed = MutableStateFlow(false)
    val slowed: StateFlow<Boolean> = _slowed

    // Optional lag metrics ("डब लैग दिखाओ")
    private val _avgLagSeconds = MutableStateFlow(0.0)
    val avgLagSeconds: StateFlow<Double> = _avgLagSeconds
    private val _lastLagDeltaSeconds = MutableStateFlow(0.0)
    val lastLagDeltaSeconds: StateFlow<Double> = _lastLagDeltaSeconds
    private val _prefetchedReadyCount = MutableStateFlow(0)
    val prefetchedReadyCount: StateFlow<Int> = _prefetchedReadyCount
    private val _spokenLineCount = MutableStateFlow(0)
    val spokenLineCount: StateFlow<Int> = _spokenLineCount

    var playback: DubPlayback? = null
    var live: Boolean = false
    var autoSlow: Boolean = true

    var dubEnabled: Boolean = true
        set(value) {
            if (field == value) return
            field = value
            if (!value) {
                silence()
                _current.value = null
                _isSpeakingNow.value = false
                if (_slowed.value || slowFactor < 1.0) resetSlow()
                playback?.setOriginalLevel(1f)
            } else if (lastTime >= 0) {
                resync(lastTime)
                pumpPrefetch(lastTime)
            }
        }

    var language: DubLanguage = DubLanguage.HI
        set(value) {
            if (field != value) {
                field = value
                handleSettingsChange(resetMetrics = true)
            }
        }

    var voiceMode: VoiceMode = VoiceMode.NARRATOR
        set(value) {
            if (field != value) {
                field = value
                handleSettingsChange(resetMetrics = true)
            }
        }

    var originalLevel: Float = 0.25f
        set(value) {
            field = value.coerceIn(0f, 1f)
            if (_isSpeakingNow.value && dubEnabled) {
                playback?.setOriginalLevel(field)
            }
        }

    var voiceId: String = ""
        set(value) {
            if (field != value) {
                field = value
                handleSettingsChange(resetMetrics = true)
            }
        }

    var userSpeed: Float = 1.0f
        set(value) {
            val clamped = value.coerceIn(0.5f, 2.0f)
            if (abs(field - clamped) > 0.04f) {
                field = clamped
                handleSettingsChange(resetMetrics = false)
            }
        }

    /** User timing offset in seconds (-1.0..+1.0). Positive = dub speaks later. */
    var timingOffset: Double = 0.0
        set(value) {
            val clamped = value.coerceIn(-1.0, 1.0)
            if (abs(field - clamped) > 0.001) {
                field = clamped
                handleTimingOffsetChange()
            }
        }

    private data class CachedAudio(
        val lineId: Int,
        val samples: FloatArray,
        val sampleRate: Int,
        val factor: Double,
        val settingsKey: String,
    )

    private sealed class SynthEntry {
        data class Ready(val audio: CachedAudio) : SynthEntry()
        data object Failed : SynthEntry()
    }

    private sealed class Choice {
        data class Pack(val pack: VoicePack, val sid: Int) : Choice()
        data class Sys(val voice: Voice?, val pitch: Float) : Choice()
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val pcm = PcmPlayer()
    private val main = Handler(Looper.getMainLooper())
    private val audioFocus = DubAudioFocusHelper(
        context = context,
        onLoss = { transient -> handleAudioFocusLoss(transient) },
        onGain = { handleAudioFocusGain() },
        onRouteChanged = { handleAudioRecovery() },
    )

    /** Set by YouTube / web sessions: the dub must duck, never pause, the WebView's video. */
    var overWebVideo: Boolean
        get() = audioFocus.duckWebVideo
        set(v) { audioFocus.duckWebVideo = v }

    private val cache = HashMap<Int, SynthEntry>()
    private val lineById = HashMap<Int, DubLine>()
    private val playedIds = HashSet<Int>()
    private var synthGen = 0
    private var prefetchJob: Job? = null
    private var inFlightId: Int? = null
    private var inFlightUrgent = false
    private var secPerChar: Double? = null
    private var learnedCharsPerSec: Double? = null
    private var gateWaitStartedAtMs: Long? = null
    private var gatingLineId: Int? = null

    private var busy = false
    private var speakToken = 0
    private var speakJob: Job? = null
    private var next = 0
    private var lastRawTime = -1.0
    private var lastTime = -1.0
    private var lastTickWallMs = 0L
    private var lastPlayingState = false
    private var pausedByVideo = false
    private var pausedByFocusLoss = false
    private var restoreRunnable: Runnable? = null
    private var slowFactor = 1.0
    private var rateChangedMs = 0L
    private var okSinceMs = 0L
    private var lastRate = 1f
    private var voiceDur = 0.0
    private var voiceStartMs = 0L
    private var voicePausedAtMs = 0L
    private var voicePausedTotalMs = 0L
    private val lagSamples = ArrayDeque<Double>()

    // Resilience: periodic duck re-assertion (~1 s), throttled cache eviction, and 3 s silent-audio self-check
    private var lastEvictWallMs = 0L
    private var lastDuckAssertWallMs = 0L
    private var lastAudioScheduledWallMs = 0L
    private var firstUnheardLineWallMs = 0L
    private var lastSelfRecoveryWallMs = 0L

    private val speaking: Boolean get() = busy || pcm.playing

    private fun handleAudioFocusLoss(transient: Boolean) {
        if (overWebVideo && !transient) {
            // Our own WebView took focus to start its video: keep dubbing. The next line asks for
            // (duck-only) focus again, so the video is lowered, never paused.
            return
        }
        if (!transient) {
            pausedByFocusLoss = true
            silence()
            playback?.setOriginalLevel(1f)
            return
        }
        pausedByFocusLoss = true
        if (pcm.playing && !pcm.paused) {
            pcm.pause()
        } else if (busy && !pcm.playing) {
            val cur = _current.value
            silence()
            if (cur != null && cur.speakable && cur.end > lastTime + 0.3) {
                playedIds.remove(cur.id)
                if (lastTime >= 0) resync(lastTime)
            }
        }
    }

    private fun handleAudioFocusGain() {
        if (pausedByFocusLoss) {
            pausedByFocusLoss = false
            if (pcm.paused && lastPlayingState) {
                pcm.resume()
            }
        }
        handleAudioRecovery()
    }

    /** Recovers audio state after focus gain, route change, fullscreen switch, or rotation. */
    fun handleAudioRecovery() {
        if (!dubEnabled) return
        if (pausedByFocusLoss) {
            pausedByFocusLoss = false
        }
        val stuck = busy && !pcm.playing && speakJob == null
        if (stuck) {
            busy = false
            _isSpeakingNow.value = false
            _current.value = null
        }
        if (lastTime >= 0) {
            resync(lastTime, keepSpeaking = speaking)
            pumpPrefetch(lastTime)
        }
        reassertDuckNow()
    }

    fun reassertDuckNow() {
        lastDuckAssertWallMs = System.currentTimeMillis()
        if (dubEnabled && (speaking || _isSpeakingNow.value)) {
            playback?.setOriginalLevel(originalLevel)
        }
    }

    private fun triggerSelfRecovery() {
        val now = System.currentTimeMillis()
        if (now - lastSelfRecoveryWallMs < 4000L) return
        lastSelfRecoveryWallMs = now
        firstUnheardLineWallMs = 0L
        val cur = _current.value
        silence()
        audioFocus.request()
        if (lastTime >= 0) {
            if (cur != null && cur.speakable && cur.end > lastTime + 0.3) {
                playedIds.remove(cur.id)
            }
            _current.value = null
            resync(lastTime, keepSpeaking = false)
            pumpPrefetch(lastTime)
        }
        reassertDuckNow()
    }

    private val currentSettingsKey: String
        get() = "${language.code}|${voiceMode.id}|$voiceId|${"%.2f".format(userSpeed)}"

    private fun shiftedTime(rawT: Double): Double = max(0.0, rawT - timingOffset)

    private fun setRate(r: Float) {
        if (abs(r - lastRate) < 0.001f) return
        lastRate = r
        playback?.setRate(r)
    }

    fun setLines(new: List<DubLine>) {
        silence()
        _current.value = null
        _isSpeakingNow.value = false
        val sorted = new.sortedBy { it.start }
        _lines.value = sorted
        lineById.clear()
        for (l in sorted) lineById[l.id] = l
        playedIds.clear()
        cache.clear()
        cancelPrefetch()
        gateWaitStartedAtMs = null
        gatingLineId = null
        firstUnheardLineWallMs = 0L
        if (sorted.isEmpty()) resetLagStats()
        val anchor = max(lastTime, 0.0)
        if (anchor > 0.5) {
            for (l in sorted) {
                if (l.speakable && (l.end < anchor + 0.05 || (anchor - l.start > 1.0 && anchor - l.start > 0.5 * (l.end - l.start)))) {
                    playedIds.add(l.id)
                }
            }
        }
        resync(anchor)
        updateReadyCount()
        if (sorted.isNotEmpty() && dubEnabled) pumpPrefetch(anchor)
    }

    fun append(more: List<DubLine>) {
        if (more.isEmpty()) return
        val combined = (_lines.value + more).sortedBy { it.start }
        _lines.value = combined
        for (l in more) lineById[l.id] = l
        val anchor = max(lastTime, 0.0)
        resync(anchor, keepSpeaking = true)
        evictCache(anchor, force = true)
        if (dubEnabled) pumpPrefetch(anchor)
    }

    /** Immediately silences any active audio (zero double audio) and realigns prefetch queue. */
    fun seek(rawT: Double) {
        val clampedRaw = max(0.0, rawT)
        val clamped = shiftedTime(clampedRaw)
        lastRawTime = clampedRaw
        lastTime = clamped
        lastTickWallMs = System.currentTimeMillis()
        gateWaitStartedAtMs = null
        gatingLineId = null
        silence()
        _current.value = null
        _isSpeakingNow.value = false
        if (_slowed.value || slowFactor < 1.0) resetSlow()
        playback?.setOriginalLevel(1f)

        val l = _lines.value
        val fid = inFlightId
        if (fid != null) {
            val fl = l.firstOrNull { it.id == fid }
            if (fl == null || fl.end < clamped + 0.05 || fl.start > clamped + LOOKAHEAD_WINDOW || !inFlightUrgent) {
                cancelPrefetch()
            }
        }

        playedIds.clear()
        if (live) {
            for (x in l) if (x.speakable) playedIds.add(x.id)
        } else {
            for (x in l) {
                if (x.speakable && (x.end < clamped + 0.05 || (clamped - x.start > 1.0 && clamped - x.start > 0.5 * (x.end - x.start)))) {
                    playedIds.add(x.id)
                }
            }
        }
        resync(clamped)
        updateDisplayOnlyCaption(clamped)
        evictCache(clamped)
        if (dubEnabled) pumpPrefetch(clamped)
    }

    fun stop() {
        cancelPrefetch()
        silence()
        _current.value = null
        _isSpeakingNow.value = false
        gateWaitStartedAtMs = null
        gatingLineId = null
        if (_slowed.value || slowFactor < 1.0) resetSlow()
        playback?.setOriginalLevel(1f)
    }

    fun release() {
        stop()
        audioFocus.abandon()
        cache.clear()
        lineById.clear()
        playedIds.clear()
        updateReadyCount()
        scope.cancel()
    }

    private fun handleSettingsChange(resetMetrics: Boolean) {
        cancelPrefetch()
        cache.clear()
        if (resetMetrics) {
            learnedCharsPerSec = null
            secPerChar = null
        }
        gateWaitStartedAtMs = null
        gatingLineId = null
        updateReadyCount()
        if (_lines.value.isNotEmpty() && dubEnabled) {
            pumpPrefetch(max(lastTime, 0.0))
        }
    }

    private fun handleTimingOffsetChange() {
        if (lastRawTime < 0) return
        val eff = shiftedTime(lastRawTime)
        lastTime = eff
        playedIds.clear()
        val curId = _current.value?.id
        for (l in _lines.value) {
            if (!l.speakable) continue
            if (l.id == curId && _isSpeakingNow.value) {
                playedIds.add(l.id)
            } else if (l.end < eff + 0.05 || (eff - l.start > 1.0 && eff - l.start > 0.5 * (l.end - l.start))) {
                playedIds.add(l.id)
            }
        }
        resync(eff, keepSpeaking = _isSpeakingNow.value)
        if (!_isSpeakingNow.value) updateDisplayOnlyCaption(eff)
        if (dubEnabled) pumpPrefetch(eff)
    }

    private fun resetLagStats() {
        lagSamples.clear()
        _avgLagSeconds.value = 0.0
        _lastLagDeltaSeconds.value = 0.0
        _spokenLineCount.value = 0
        _prefetchedReadyCount.value = 0
    }

    /** Returns true once the first upcoming line's neural audio is cached (gates playback start). */
    fun isFirstUpcomingLineReady(rawT: Double, window: Double = 32.0): Boolean {
        if (!dubEnabled) return true
        val clamped = shiftedTime(max(0.0, rawT))
        if (lastTime < 0) {
            lastRawTime = max(0.0, rawT)
            lastTime = clamped
        }
        evictCache(clamped)
        val upcoming = _lines.value.firstOrNull { l ->
            l.speakable && l.id !in playedIds && l.end > clamped + 0.2 && l.start > clamped - 2.5 && l.start <= clamped + window
        } ?: run {
            gateWaitStartedAtMs = null
            gatingLineId = null
            pumpPrefetch(clamped)
            return true
        }

        return when (val c = choose(upcoming)) {
            is Choice.Sys -> {
                gateWaitStartedAtMs = null
                gatingLineId = null
                true
            }
            is Choice.Pack -> {
                if (!c.pack.usable) {
                    gateWaitStartedAtMs = null; gatingLineId = null; return true
                }
                val entry = cache[upcoming.id]
                if ((entry is SynthEntry.Ready && entry.audio.settingsKey == currentSettingsKey) || entry is SynthEntry.Failed) {
                    gateWaitStartedAtMs = null; gatingLineId = null; return true
                }
                val now = System.currentTimeMillis()
                if (gatingLineId != upcoming.id || gateWaitStartedAtMs == null) {
                    gatingLineId = upcoming.id
                    gateWaitStartedAtMs = now
                }
                if (inFlightId != null && inFlightId != upcoming.id && !inFlightUrgent) {
                    cancelPrefetch()
                }
                pumpPrefetch(clamped, forceUrgentId = upcoming.id)
                (now - (gateWaitStartedAtMs ?: now)) > 12_000L
            }
        }
    }

    private fun silence() {
        speakToken++
        speakJob?.cancel()
        speakJob = null
        restoreRunnable?.let { main.removeCallbacks(it) }
        restoreRunnable = null
        busy = false
        _isSpeakingNow.value = false
        pausedByVideo = false
        SystemTts.stop()
        pcm.stop()
    }

    private fun resync(t: Double, keepSpeaking: Boolean = false) {
        if (!keepSpeaking) { silence(); _current.value = null }
        val l = _lines.value
        next = l.indexOfFirst { it.speakable && it.id !in playedIds && it.end > t + 0.25 && it.start > t - 2.5 }
            .let { if (it < 0) l.size else it }
        if (keepSpeaking && _isSpeakingNow.value) {
            _current.value?.let { cur ->
                val i = l.indexOfFirst { it.id == cur.id }
                if (i >= 0) next = max(next, i + 1)
            }
        }
    }

    private fun updateDisplayOnlyCaption(t: Double) {
        if (speaking) return
        val tagLine = _lines.value.firstOrNull { !it.speakable && it.start <= t + 0.05 && it.end >= t }
        if (tagLine != null) {
            if (_current.value?.id != tagLine.id) _current.value = tagLine
        } else if (_current.value?.speakable == false) {
            _current.value = null
        }
    }

    /** Call ~10x/sec with raw video time. Prefetch continues even while paused. */
    fun tick(rawT: Double, playing: Boolean) {
        val nowMs = System.currentTimeMillis()
        if (!live && lastRawTime >= 0 && (rawT < lastRawTime - 0.6 || rawT > lastRawTime + 2.5)) {
            seek(rawT)
            lastPlayingState = playing
            return
        }

        val t = shiftedTime(rawT)
        lastRawTime = rawT
        lastTime = t
        lastTickWallMs = nowMs
        lastPlayingState = playing

        if (!dubEnabled) {
            if (playing) updateDisplayOnlyCaption(t)
            return
        }

        evictCache(t)
        pumpPrefetch(t)

        if (!playing) {
            if (pcm.playing && !pcm.paused) {
                pcm.pause()
                pausedByVideo = true
                voicePausedAtMs = System.currentTimeMillis()
            } else if (busy && !pcm.playing) {
                // Android SystemTts cannot pause mid-utterance; stop immediately so it never talks over paused video.
                val curLine = _current.value
                silence()
                if (curLine != null && curLine.speakable && curLine.end > t + 0.3) {
                    playedIds.remove(curLine.id)
                    resync(t)
                }
            }
            updateDisplayOnlyCaption(t)
            return
        }
        if (pausedByVideo) {
            pcm.resume()
            if (voicePausedAtMs > 0L) { voicePausedTotalMs += System.currentTimeMillis() - voicePausedAtMs; voicePausedAtMs = 0L }
            pausedByVideo = false
            reassertDuckNow()
        }
        if (pausedByFocusLoss) {
            return
        }

        // Re-assert original-audio ducking every ~1 s while dubbing so WebView/YouTube cannot unmute
        if (speaking && nowMs - lastDuckAssertWallMs >= 1000L) {
            lastDuckAssertWallMs = nowMs
            playback?.setOriginalLevel(originalLevel)
        }

        // Self-check: if captions advance while playing but no audio buffer was scheduled for > 3 s, recover automatically
        if (firstUnheardLineWallMs > 0L && nowMs - firstUnheardLineWallMs > 3000L && lastAudioScheduledWallMs < firstUnheardLineWallMs) {
            triggerSelfRecovery()
            return
        }

        val l = _lines.value
        while (next < l.size && !speaking) {
            val cand = l[next]
            val tooLate = if (live) t > max(cand.end + 6.0, cand.start + 8.0) else (cand.end < t - 0.35 || t > deadline(cand))
            if (!cand.speakable || cand.id in playedIds || tooLate) {
                if (cand.speakable) {
                    playedIds.add(cand.id)
                    cache.remove(cand.id)
                }
                next++
            } else {
                break
            }
        }
        updateReadyCount()

        if (next < l.size && l[next].speakable && l[next].start <= t + SPEAK_LEAD) {
            if (!speaking) {
                val line = l[next]
                next++
                speak(line, t)
            }
        } else if (!speaking) {
            updateDisplayOnlyCaption(t)
        }

        adaptVideoRate(t)
    }

    private fun resetSlow() {
        slowFactor = 1.0
        _slowed.value = false
        okSinceMs = 0L
        rateChangedMs = System.currentTimeMillis()
        setRate(1f)
    }

    private fun applySlowFactor(f: Double) {
        val v = Math.round(f.coerceIn(0.5, 1.0) * 100) / 100.0
        if (abs(v - slowFactor) < 0.001) return
        slowFactor = v
        _slowed.value = v < 1.0
        rateChangedMs = System.currentTimeMillis()
        setRate(v.toFloat())
    }

    /** Seconds of the current line's voice still to be heard. */
    private fun voiceRemaining(): Double {
        if (voiceStartMs <= 0L) return 0.0
        val now = System.currentTimeMillis()
        var el = now - voiceStartMs - voicePausedTotalMs
        if (voicePausedAtMs > 0L) el -= now - voicePausedAtMs
        return max(0.0, voiceDur - el / 1000.0)
    }

    private fun adaptVideoRate(t: Double) {
        if (!autoSlow || live) {
            if (slowFactor < 1.0) resetSlow()
            return
        }
        val now = System.currentTimeMillis()
        val l = _lines.value
        var nextLine: DubLine? = null
        var i = next
        while (i < l.size) {
            val c = l[i]
            if (c.speakable && c.id !in playedIds) { nextLine = c; break }
            i++
        }
        val vr = max(0.25f, userSpeed).toDouble()
        var target = 1.0
        if (speaking && nextLine != null) {
            val left = voiceRemaining()
            if (left > 0.25) target = (nextLine.start - t) / (left * vr)
        } else if (!speaking && nextLine != null && cache.containsKey(nextLine.id) && cache[nextLine.id] !is SynthEntry.Ready &&
            t > nextLine.start - 0.1 && t < deadline(nextLine)) {
            target = MIN_SLOW_FACTOR
        }
        target = target.coerceIn(MIN_SLOW_FACTOR, 1.0)
        if (rateChangedMs > 0L && now - rateChangedMs < 250L) return
        if (target < slowFactor - 0.01) {
            okSinceMs = 0L
            applySlowFactor(max(target, slowFactor - 0.05))
        } else if (target > slowFactor + 0.04 || (target >= 1.0 && slowFactor < 1.0)) {
            if (okSinceMs == 0L) okSinceMs = now
            if (now - okSinceMs > 1500L) applySlowFactor(min(target, slowFactor + 0.03))
        } else {
            okSinceMs = 0L
        }
    }

    private fun deadline(line: DubLine): Double = max(line.end + 0.85, line.start + MAX_LATE_TOL)

    private fun estimatedVideoTimeNow(): Double {
        if (lastTime < 0) return 0.0
        if (!lastPlayingState || lastTickWallMs <= 0L) return lastTime
        val dt = ((System.currentTimeMillis() - lastTickWallMs) / 1000.0).coerceIn(0.0, 0.5)
        return lastTime + dt * (lastRate * max(0.25f, userSpeed)).toDouble()
    }

    private fun recordAudioStartLag(line: DubLine) {
        val delta = estimatedVideoTimeNow() - line.start
        val lag = max(0.0, delta)
        _lastLagDeltaSeconds.value = delta
        lagSamples.addLast(lag)
        while (lagSamples.size > 30) lagSamples.removeFirst()
        _avgLagSeconds.value = lagSamples.average()
        _spokenLineCount.value = _spokenLineCount.value + 1
    }

    private fun cancelPrefetch() {
        synthGen++
        prefetchJob?.cancel()
        prefetchJob = null
        inFlightId = null
        inFlightUrgent = false
    }

    private fun evictCache(t: Double, force: Boolean = false) {
        if (cache.isEmpty()) return
        val nowMs = System.currentTimeMillis()
        if (!force && nowMs - lastEvictWallMs < 1000L) return
        lastEvictWallMs = nowMs
        val curId = _current.value?.id
        var changed = false
        val it = cache.keys.iterator()
        while (it.hasNext()) {
            val id = it.next()
            if (id == curId && _isSpeakingNow.value) continue
            val line = lineById[id]
            if (id in playedIds || line == null || line.end < t - 1.0 || line.start > t + LOOKAHEAD_WINDOW + 6.0) {
                it.remove()
                changed = true
            }
        }
        if (changed) updateReadyCount()
    }

    private fun updateReadyCount() {
        val key = currentSettingsKey
        var c = 0
        for (entry in cache.values) {
            if (entry is SynthEntry.Ready && entry.audio.settingsKey == key && entry.audio.lineId !in playedIds) c++
        }
        if (_prefetchedReadyCount.value != c) _prefetchedReadyCount.value = c
    }

    private fun computeSpeedFactor(line: DubLine): Double {
        val following = _lines.value.firstOrNull { it.speakable && it.start > line.start + 0.05 }
        val until = following?.start ?: (line.end + 0.8)
        val rawSlot = if (live) max(0.8, line.end - line.start + 0.3) else max(0.8, until - line.start)
        val scaledSlot = max(0.65, rawSlot / max(0.5, userSpeed.toDouble()))
        val cps = learnedCharsPerSec ?: language.charsPerSecond
        val estimate = line.text.length / max(3.0, cps)
        return (estimate / (scaledSlot * 0.95)).coerceIn(1.0, MAX_SYNTH_SPEED)
    }

    private fun isLineUrgent(line: DubLine, t: Double, forceUrgentId: Int?): Boolean {
        if (forceUrgentId == line.id || gatingLineId == line.id) return true
        val lead = line.start - t
        val spc = secPerChar
        return if (spc != null) {
            lead < max(1, line.text.length) * spc * max(0.75, userSpeed.toDouble()) * 1.2
        } else {
            lead < 3.0
        }
    }

    private fun pumpPrefetch(t: Double, forceUrgentId: Int? = null) {
        if (!dubEnabled) return
        val key = currentSettingsKey
        val l = _lines.value
        val curId = _current.value?.id

        if (inFlightId != null && !inFlightUrgent) {
            val hasUrgent = l.any { x ->
                x.speakable && x.id !in playedIds && x.id != inFlightId && x.id != curId &&
                    x.end > t - 0.2 && x.start < t + LOOKAHEAD_WINDOW &&
                    isLineUrgent(x, t, forceUrgentId) &&
                    cache[x.id].let { it !is SynthEntry.Failed && !(it is SynthEntry.Ready && it.audio.settingsKey == key) } &&
                    (choose(x) as? Choice.Pack)?.pack?.usable == true
            }
            if (hasUrgent) cancelPrefetch()
        }

        if (inFlightId != null) return

        var chosenLine: DubLine? = null
        var chosenPack: VoicePack? = null
        var chosenSid = 0
        var chosenUrgent = false

        for (x in l) {
            if (!x.speakable) continue
            if (x.id in playedIds || (x.id == curId && _isSpeakingNow.value)) continue
            if (x.end <= t - 0.25) continue
            if (x.start >= t + LOOKAHEAD_WINDOW) break

            val existing = cache[x.id]
            if (existing is SynthEntry.Failed) continue
            if (existing is SynthEntry.Ready && existing.audio.settingsKey == key) continue

            val choice = choose(x) as? Choice.Pack ?: continue
            if (!choice.pack.usable) continue

            val gatingThis = (gatingLineId == x.id || forceUrgentId == x.id)
            if (lastPlayingState && !gatingThis && !live) {
                val spc = secPerChar
                if (spc != null) {
                    val readyAt = t + max(1, x.text.length) * spc * max(0.75, userSpeed.toDouble())
                    if (readyAt > deadline(x) - 0.25) continue
                }
            }

            val urgent = isLineUrgent(x, t, forceUrgentId)
            if (urgent) {
                chosenLine = x; chosenPack = choice.pack; chosenSid = choice.sid; chosenUrgent = true
                break
            }
            if (chosenLine == null) {
                chosenLine = x; chosenPack = choice.pack; chosenSid = choice.sid; chosenUrgent = false
            }
        }

        val line = chosenLine ?: return
        val pack = chosenPack ?: return
        val factor = computeSpeedFactor(line)
        val gen = synthGen
        inFlightId = line.id
        inFlightUrgent = chosenUrgent

        prefetchJob = scope.launch {
            val res = pack.synthesizeWithMetrics(line.text, chosenSid, factor.toFloat(), language.code)
            if (gen != synthGen) return@launch
            inFlightId = null
            inFlightUrgent = false
            prefetchJob = null

            if (res != null) {
                val chars = max(1, line.text.length)
                val spc = res.computeSeconds / chars
                secPerChar = secPerChar?.let { it * 0.6 + spc * 0.4 } ?: spc
                val dur = if (res.sampleRate > 0) res.samples.size.toDouble() / res.sampleRate else 0.0
                if (dur > 0.05 && factor > 0) {
                    val cps = (chars / dur) / factor
                    learnedCharsPerSec = learnedCharsPerSec?.let { it * 0.7 + cps * 0.3 } ?: cps
                }
                cache[line.id] = SynthEntry.Ready(CachedAudio(line.id, res.samples, res.sampleRate, factor, key))
            } else {
                cache[line.id] = SynthEntry.Failed
            }
            updateReadyCount()
            evictCache(max(lastTime, 0.0))
            pumpPrefetch(max(lastTime, 0.0))
        }
    }

    private fun choose(line: DubLine): Choice {
        val sys = SystemTts.voices(language)
        val preferredSys = voiceId.removePrefix("sys:").takeIf { voiceId.startsWith("sys:") }
            ?.let { n -> sys.firstOrNull { it.name == n } }
        // the chosen voice speaks the chosen language, whatever language the voice itself is
        val chosenPack = VoiceLibrary.resolve(context, voiceId)
        val packsOk = VoiceLibrary.usablePacks(context, language).isNotEmpty() || chosenPack != null
        val f0 = line.pitch
        // a voice the user picked always speaks; "अपने-आप" lets pitch pick man / woman per line
        chosenPack?.let { return Choice.Pack(it.first, it.second) }

        if (voiceMode == VoiceMode.PER_CHAR && f0 != null) {
            if (packsOk) VoiceLibrary.forPitch(context, language, f0)?.let { return Choice.Pack(it.first, it.second) }
            val male = sys.firstOrNull { SystemTts.label(it).endsWith("पुरुष") }
            val female = sys.firstOrNull { SystemTts.label(it).endsWith("महिला") }
            val fallback = preferredSys ?: female ?: male ?: sys.firstOrNull()
            return when {
                f0 < 110 -> Choice.Sys(male ?: fallback, if (male != null) 0.9f else 0.75f)
                f0 < 165 -> Choice.Sys(male ?: fallback, if (male != null) 1.05f else 0.88f)
                f0 < 260 -> Choice.Sys(female ?: fallback, if (female != null) 1.0f else 1.25f)
                else -> Choice.Sys(female ?: fallback, if (female != null) 1.25f else 1.4f)
            }
        }
        if (packsOk) {
            chosenPack?.let { return Choice.Pack(it.first, it.second) }
            if (preferredSys == null) {
                VoiceLibrary.defaultNarrator(context, language)?.let { return Choice.Pack(it.first, it.second) }
            }
        }
        return Choice.Sys(preferredSys ?: sys.firstOrNull(), 1.0f)
    }

    private fun speak(line: DubLine, t: Double) {
        if (!line.speakable || !dubEnabled) return
        playedIds.add(line.id)
        val factor = computeSpeedFactor(line).toFloat()
        speakJob?.cancel()
        speakJob = null
        _current.value = line
        busy = true
        _isSpeakingNow.value = true
        val my = ++speakToken

        when (val c = choose(line)) {
            is Choice.Pack -> {
                val cached = cache[line.id]
                if (cached is SynthEntry.Ready && cached.audio.settingsKey == currentSettingsKey) {
                    cache.remove(line.id)
                    updateReadyCount()
                    playPcm(cached.audio.samples, cached.audio.sampleRate, line, my)
                    pumpPrefetch(t)
                    return
                }
                if (cached is SynthEntry.Failed) {
                    cache.remove(line.id)
                    speakSystem(line, SystemTts.voices(language).firstOrNull(), 1f, factor, my)
                    pumpPrefetch(t)
                    return
                }
                speakJob = scope.launch {
                    var ready: Pair<FloatArray, Int>? = null
                    if (inFlightId == line.id && prefetchJob != null) {
                        prefetchJob?.join()
                        if (my != speakToken) return@launch
                        val e = cache.remove(line.id)
                        if (e is SynthEntry.Ready) {
                            updateReadyCount()
                            ready = e.audio.samples to e.audio.sampleRate
                        }
                    } else {
                        if (inFlightId != null) cancelPrefetch()
                        val res = c.pack.synthesizeWithMetrics(line.text, c.sid, factor, language.code)
                        if (my != speakToken) return@launch
                        if (res != null) {
                            val spc = res.computeSeconds / max(1, line.text.length)
                            secPerChar = secPerChar?.let { it * 0.6 + spc * 0.4 } ?: spc
                            ready = res.samples to res.sampleRate
                        }
                    }
                    if (my != speakToken) return@launch
                    speakJob = null

                    val nowT = estimatedVideoTimeNow()
                    val l = _lines.value
                    if (!live && nowT > deadline(line) + 0.6 && next < l.size && nowT >= l[next].start) {
                        busy = false
                        _isSpeakingNow.value = false
                        _current.value = null
                        pumpPrefetch(nowT)
                        return@launch
                    }

                    val audio = ready
                    if (audio == null) {
                        speakSystem(line, SystemTts.voices(language).firstOrNull(), 1f, factor, my)
                    } else {
                        playPcm(audio.first, audio.second, line, my)
                    }
                    pumpPrefetch(nowT)
                }
            }
            is Choice.Sys -> speakSystem(line, c.voice, c.pitch, factor, my)
        }
    }

    private fun playPcm(rawSamples: FloatArray, sampleRate: Int, line: DubLine, my: Int) {
        audioFocus.request()
        val samples = HindiTtsText.trimSilence(rawSamples, sampleRate)
        val ok = pcm.play(samples, sampleRate) {
            if (my == speakToken) finished()
        }
        if (ok) {
            voiceDur = if (sampleRate > 0) samples.size.toDouble() / sampleRate else 0.0
            voiceStartMs = System.currentTimeMillis()
            voicePausedTotalMs = 0L
            voicePausedAtMs = 0L
            recordAudioStartLag(line)
            started()
            if (pausedByVideo) { pcm.pause(); voicePausedAtMs = System.currentTimeMillis() }
        } else if (firstUnheardLineWallMs == 0L) {
            firstUnheardLineWallMs = System.currentTimeMillis()
        }
    }

    private fun speakSystem(line: DubLine, voice: Voice?, pitch: Float, factor: Float, my: Int) {
        audioFocus.request()
        voiceDur = line.text.length / max(3.0, learnedCharsPerSec ?: language.charsPerSecond) / max(1f, factor)
        voiceStartMs = System.currentTimeMillis()
        voicePausedTotalMs = 0L
        voicePausedAtMs = 0L
        if (firstUnheardLineWallMs == 0L) {
            firstUnheardLineWallMs = System.currentTimeMillis()
        }
        SystemTts.speak(
            text = if (HindiTtsText.hasDevanagari(line.text)) HindiTtsText.clean(line.text).ifEmpty { line.text } else line.text,
            voice = voice,
            lang = language,
            rate = factor,
            pitch = pitch,
            onStart = {
                if (my == speakToken) {
                    recordAudioStartLag(line)
                    started()
                }
            },
            onDone = {
                if (my == speakToken) finished()
            },
        )
    }

    private fun started() {
        restoreRunnable?.let { main.removeCallbacks(it) }
        restoreRunnable = null
        lastAudioScheduledWallMs = System.currentTimeMillis()
        lastDuckAssertWallMs = lastAudioScheduledWallMs
        firstUnheardLineWallMs = 0L
        playback?.setOriginalLevel(originalLevel)
    }

    private fun finished() {
        voiceStartMs = 0L
        busy = false
        _isSpeakingNow.value = false
        _current.value = null
        if (lastTime >= 0) updateDisplayOnlyCaption(lastTime)
        restoreRunnable?.let { main.removeCallbacks(it) }
        val r = Runnable {
            if (!speaking) playback?.setOriginalLevel(1f)
        }
        restoreRunnable = r
        main.postDelayed(r, 350)
    }
}
