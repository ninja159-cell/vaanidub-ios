package com.vaanidub.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.RectF
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.text.CueGroup
import androidx.media3.exoplayer.ExoPlayer
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.abs
import kotlin.math.max

/** Shared base for Local, YouTube, and Web dub sessions. */
abstract class DubSession(val context: Context, val prefs: Prefs) : DubPlayback {
    val engine = DubEngine(context)
    val status = MutableStateFlow("")
    val warning = MutableStateFlow<String?>(null)
    val dubEnabled = MutableStateFlow(true)
    val userSpeed = MutableStateFlow(prefs.videoSpeed.coerceIn(0.5f, 2f))
    val sourceChoice = MutableStateFlow(SubtitleSourceChoice.AUTO)
    val activeSource = MutableStateFlow(ActiveSubtitleSource.NONE)
    val availableTracks = MutableStateFlow<List<SubtitleTrackOption>>(emptyList())
    val selectedTrackId = MutableStateFlow<String?>(null)
    val showScreenHint = MutableStateFlow(false)
    val sourceLanguage = MutableStateFlow<String?>(null)
    val waitingForDub = MutableStateFlow(false)

    // Video clock for the app's own fullscreen controls (play/pause, ±10 s, seek bar)
    val transportTime = MutableStateFlow(0.0)
    val transportDuration = MutableStateFlow(0.0)
    val transportPlaying = MutableStateFlow(false)
    val transportAd = MutableStateFlow(false)
    val transportQualities = MutableStateFlow<List<String>>(emptyList())

    protected fun updateTransport(t: Double, d: Double, playing: Boolean, ad: Boolean) {
        if (kotlin.math.abs(t - transportTime.value) >= 0.1) transportTime.value = t
        if (d > 0 && kotlin.math.abs(d - transportDuration.value) >= 0.5) transportDuration.value = d
        if (transportPlaying.value != playing) transportPlaying.value = playing
        if (transportAd.value != ad) transportAd.value = ad
    }

    open fun transportToggle() {}
    open fun transportSeekBy(seconds: Double) {}
    open fun transportSeekTo(seconds: Double) {}
    open fun transportLoadQualities() {}
    open fun transportSetQuality(q: String) {}

    protected val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    protected var target: DubLanguage = prefs.target
    protected var screenHintDismissed = false

    init {
        syncEngineFromPrefs()
    }

    fun syncEngineFromPrefs() {
        target = prefs.target
        engine.playback = this
        engine.language = prefs.target
        engine.voiceMode = prefs.voiceMode
        engine.originalLevel = prefs.origVolume
        engine.autoSlow = prefs.autoSlow
        engine.voiceId = prefs.voiceId(prefs.target)
        engine.timingOffset = prefs.dubOffset.toDouble()
        engine.userSpeed = userSpeed.value
        engine.dubEnabled = dubEnabled.value
        // warm the chosen voice in the chosen LANGUAGE (an English voice can read a Hindi dub)
        (VoiceLibrary.resolve(context, engine.voiceId)
            ?: if (VoiceLibrary.usablePacks(context, prefs.target).isNotEmpty()) VoiceLibrary.defaultNarrator(context, prefs.target) else null)
            ?.first?.warmUp(prefs.target.code)
    }

    open fun toggleDub(enabled: Boolean) {
        dubEnabled.value = enabled
        engine.dubEnabled = enabled
        if (!enabled) {
            setOriginalLevel(1f)
            waitingForDub.value = false
        }
    }

    open fun setUserPlaybackSpeed(speed: Float) {
        val c = speed.coerceIn(0.5f, 2.0f)
        userSpeed.value = c
        engine.userSpeed = c
        applyCombinedRate(1f)
    }

    protected open fun applyCombinedRate(engineFactor: Float) {
        setRate(engineFactor)
    }

    fun dismissScreenHint() {
        screenHintDismissed = true
        showScreenHint.value = false
    }

    abstract fun selectSource(choice: SubtitleSourceChoice)
    abstract fun selectTrack(trackId: String)
    abstract fun selectOcrLanguage(lang: OCRLanguageOption)
    abstract fun changeTargetLanguage(lang: DubLanguage)

    // After the translation model is downloaded again from the on-screen notice, start the dub over.
    private val modelReady: () -> Unit = { scope.launch(Dispatchers.Main) { onTranslationModelReady() } }
    init { ModelNotice.addReadyListener(modelReady) }
    protected open fun onTranslationModelReady() {
        warning.value = "अनुवाद मॉडल तैयार है — डब के लिए वीडियो दोबारा खोलें।"
    }

    open fun close() {
        ModelNotice.removeReadyListener(modelReady)
        engine.release()
        scope.cancel()
    }
}

/**
 * Universal local media session (Media3 ExoPlayer):
 * - MP4/MKV/WebM/AVI/MOV, multiple audio & subtitle tracks, resume position, speed, seek
 * - Source priority: 1 (text subs: sidecar SRT/VTT/ASS + MKV EBML + Media3 text) > 2 (on-screen OCR + PGS bitmap) > 3 (Whisper)
 * - Hint pill when both 1 & 2 exist
 * - Prefetch scheduler with playback gating until first line is ready
 */
class LocalDubSession(
    context: Context,
    prefs: Prefs,
    val source: String,
    val displayTitle: String,
    private val startFromZero: Boolean = false,
) : DubSession(context, prefs) {

    val player: ExoPlayer = ExoPlayer.Builder(context).build().apply {
        if (prefs.videoSpeed != 1f) playbackParameters = PlaybackParameters(prefs.videoSpeed.coerceIn(0.5f, 2f))
        val uri = if (source.startsWith("content://") || source.startsWith("file://")) {
            Uri.parse(source)
        } else {
            Uri.fromFile(File(source))
        }
        setMediaItem(MediaItem.fromUri(uri))
        prepare()
    }

    val audioTracks = MutableStateFlow<List<AudioTrackOption>>(emptyList())
    val isPlaying = MutableStateFlow(false)
    val positionSec = MutableStateFlow(0.0)
    val durationSec = MutableStateFlow(0.0)
    val processedUntil = MutableStateFlow(0.0)
    val finished = MutableStateFlow(false)

    private val translate = Translate()
    private val ocrAnchor = OCRScanAnchor()
    private val pgsMutex = Mutex()
    private val cueMutex = Mutex()

    private var pipelineJob: Job? = null
    private var bgProbeJob: Job? = null
    private var clockJob: Job? = null
    private var pipelineGen = 0

    private var engineRateFactor = 1f
    private var userPaused = false
    private var resumedFromSaved = false
    private var lastSavedPos = -10.0
    private var nextLineId = 0

    // Live cue mode flags (used for Media3 MP4 text tracks or Media3 PGS/VobSub bitmap cues)
    private var liveMedia3TextMode = false
    private var liveMedia3PgsMode = false
    private var liveCueLang: String? = null
    private var liveCuePrepared = false
    private var liveCueTranslate = false
    private var lastCueText = ""
    private var codecFallbackAttempted = false

    private val playerListener = object : Player.Listener {
        override fun onTracksChanged(tracks: Tracks) {
            refreshMedia3Tracks(tracks)
        }

        override fun onIsPlayingChanged(playing: Boolean) {
            isPlaying.value = playing
            if (!playing) saveProgressNow()
        }

        override fun onPositionDiscontinuity(
            oldPosition: Player.PositionInfo,
            newPosition: Player.PositionInfo,
            reason: Int,
        ) {
            if (reason == Player.DISCONTINUITY_REASON_SEEK || reason == Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT) {
                val sec = (newPosition.positionMs / 1000.0).coerceAtLeast(0.0)
                positionSec.value = sec
                engine.seek(sec)
                ocrAnchor.requestSeek(sec)
            }
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            if (playbackState == Player.STATE_READY) {
                val dur = player.duration
                if (dur > 0 && dur != C.TIME_UNSET) {
                    durationSec.value = dur / 1000.0
                }
                if (!resumedFromSaved) {
                    resumedFromSaved = true
                    if (!startFromZero) {
                        prefs.watchProgress(source)?.let { saved ->
                            if (saved.positionSec > 3.0 && (durationSec.value <= 0 || saved.positionSec < durationSec.value - 8.0)) {
                                player.seekTo((saved.positionSec * 1000.0).toLong())
                                engine.seek(saved.positionSec)
                                ocrAnchor.requestSeek(saved.positionSec)
                            }
                        }
                    }
                }
                refreshMedia3Tracks(player.currentTracks)
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            val isAudioCodecIssue = error.errorCode == PlaybackException.ERROR_CODE_DECODER_INIT_FAILED ||
                error.errorCode == PlaybackException.ERROR_CODE_DECODING_FAILED ||
                (error.message ?: "").contains("audio", ignoreCase = true) ||
                hasUnsupportedAudioTrack(player.currentTracks)

            if (isAudioCodecIssue && !codecFallbackAttempted) {
                codecFallbackAttempted = true
                warning.value = "इस वीडियो का ऑडियो फॉर्मैट (AC3/E-AC3/DTS) इस फोन पर समर्थित नहीं है — वीडियो और हिंदी डब बिना मूल ऑडियो के चल रहे हैं, या दूसरा ऑडियो ट्रैक चुनें।"
                val pos = player.currentPosition.coerceAtLeast(0L)
                player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                    .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true)
                    .build()
                player.prepare()
                if (pos > 0L) player.seekTo(pos)
                if (!userPaused) player.play()
            } else {
                warning.value = "यह वीडियो चलाने में दिक्कत आई: ${error.errorCodeName}"
            }
        }

        override fun onCues(cueGroup: CueGroup) {
            if (cueGroup.cues.isEmpty()) return
            val posSec = player.currentPosition / 1000.0

            // 1. PGS / VobSub bitmap cues -> OCR bitmap directly for exact timing!
            if (liveMedia3PgsMode && dubEnabled.value) {
                val bmp = cueGroup.cues.firstNotNullOfOrNull { it.bitmap }
                if (bmp != null) {
                    val copy = bmp.copy(Bitmap.Config.ARGB_8888, false) ?: return
                    val myGen = pipelineGen
                    scope.launch {
                        try {
                            handlePgsBitmapCue(myGen, posSec, copy)
                        } finally {
                            copy.recycle()
                        }
                    }
                    return
                }
            }

            // 2. Fallback Media3 live text cues (e.g. MP4 tx3g / content:// embedded text tracks)
            if (liveMedia3TextMode && dubEnabled.value) {
                val raw = cueGroup.cues.mapNotNull { it.text?.toString() }.joinToString("\n").trim()
                if (raw.isNotEmpty()) {
                    val myGen = pipelineGen
                    scope.launch { handleLiveTextCue(myGen, posSec, raw) }
                }
            }
        }
    }

    init {
        player.addListener(playerListener)
    }

    fun start() {
        clockJob?.cancel()
        clockJob = scope.launch { clockLoop() }
        launchPipeline()
    }

    fun playPauseToggle() {
        if (player.isPlaying) {
            userPaused = true
            waitingForDub.value = false
            player.pause()
        } else {
            userPaused = false
            player.play()
        }
    }

    fun seekTo(sec: Double) {
        val dur = durationSec.value
        val clamped = if (dur > 0) sec.coerceIn(0.0, dur) else max(0.0, sec)
        player.seekTo((clamped * 1000.0).toLong())
        positionSec.value = clamped
        engine.seek(clamped)
        ocrAnchor.requestSeek(clamped)
    }

    fun seekBy(deltaSec: Double) {
        seekTo(player.currentPosition / 1000.0 + deltaSec)
    }

    fun restartFromBeginning() {
        prefs.clearWatchProgress(source)
        seekTo(0.0)
        if (!player.isPlaying) {
            userPaused = false
            player.play()
        }
    }

    fun selectAudioTrack(option: AudioTrackOption) {
        val groups = player.currentTracks.groups
        if (option.groupIndex !in groups.indices) return
        val grp = groups[option.groupIndex]
        val builder = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            .addOverride(TrackSelectionOverride(grp.mediaTrackGroup, listOf(option.trackIndex)))
        player.trackSelectionParameters = builder.build()
    }

    override fun selectSource(choice: SubtitleSourceChoice) {
        if (sourceChoice.value == choice && choice != SubtitleSourceChoice.AUTO) return
        sourceChoice.value = choice
        if (choice == SubtitleSourceChoice.SCREEN_OCR) showScreenHint.value = false
        launchPipeline()
    }

    override fun selectTrack(trackId: String) {
        if (selectedTrackId.value == trackId) return
        selectedTrackId.value = trackId
        val chosen = availableTracks.value.firstOrNull { it.id == trackId }
        if (chosen?.isImageTrack == true) {
            sourceChoice.value = SubtitleSourceChoice.SCREEN_OCR
        } else {
            sourceChoice.value = SubtitleSourceChoice.TEXT_SUBTITLES
        }
        launchPipeline()
    }

    override fun selectOcrLanguage(lang: OCRLanguageOption) {
        prefs.changeOcrLanguage(lang)
        if (activeSource.value == ActiveSubtitleSource.SCREEN_OCR || sourceChoice.value == SubtitleSourceChoice.SCREEN_OCR) {
            launchPipeline()
        }
    }

    override fun changeTargetLanguage(lang: DubLanguage) {
        if (prefs.target == lang) return
        prefs.changeTarget(lang)
        syncEngineFromPrefs()
        launchPipeline()
    }

    override fun setOriginalLevel(level: Float) {
        player.volume = level.coerceIn(0f, 1f)
    }

    override fun setRate(rate: Float) {
        engineRateFactor = rate.coerceIn(0.5f, 1.5f)
        val combined = (userSpeed.value * engineRateFactor).coerceIn(0.4f, 2.5f)
        player.playbackParameters = PlaybackParameters(combined)
    }

    override fun applyCombinedRate(engineFactor: Float) {
        setRate(engineFactor)
    }

    fun pauseForBackground() {
        saveProgressNow()
        if (player.isPlaying) player.pause()
        engine.stop()
    }

    private fun saveProgressNow() {
        val pos = player.currentPosition / 1000.0
        val dur = durationSec.value
        if (pos > 2.0) {
            lastSavedPos = pos
            prefs.saveWatchProgress(source, displayTitle, pos, dur)
        }
    }

    private fun hasUnsupportedAudioTrack(tracks: Tracks): Boolean {
        for (g in tracks.groups) {
            if (g.type == C.TRACK_TYPE_AUDIO && !g.isSupported) return true
        }
        return false
    }

    private fun refreshMedia3Tracks(tracks: Tracks) {
        val audios = ArrayList<AudioTrackOption>()
        for ((gi, g) in tracks.groups.withIndex()) {
            if (g.type != C.TRACK_TYPE_AUDIO) continue
            for (ti in 0 until g.length) {
                val fmt = g.getTrackFormat(ti)
                val lang = fmt.language?.takeIf { it.isNotBlank() && it != "und" }
                val langLabel = lang?.let { LangUtil.displayName(it) } ?: "ऑडियो ${audios.size + 1}"
                val extra = listOfNotNull(
                    fmt.label?.takeIf { it.isNotBlank() },
                    if (!g.isTrackSupported(ti)) "असमर्थित" else null,
                ).joinToString(" · ")
                val title = if (extra.isNotEmpty()) "$langLabel ($extra)" else langLabel
                audios.add(
                    AudioTrackOption(
                        id = "aud:$gi:$ti",
                        title = title,
                        language = lang,
                        groupIndex = gi,
                        trackIndex = ti,
                        selected = g.isTrackSelected(ti),
                    )
                )
            }
        }
        audioTracks.value = audios
    }

    private fun collectMedia3TextTracks(): Pair<List<SubtitleTrackOption>, List<SubtitleTrackOption>> {
        val text = ArrayList<SubtitleTrackOption>()
        val img = ArrayList<SubtitleTrackOption>()
        for ((gi, g) in player.currentTracks.groups.withIndex()) {
            if (g.type != C.TRACK_TYPE_TEXT) continue
            for (ti in 0 until g.length) {
                val fmt = g.getTrackFormat(ti)
                val mime = (fmt.sampleMimeType ?: "").lowercase()
                val isImg = "pgs" in mime || "vobsub" in mime || "dvbsubs" in mime || "bitmap" in mime
                val lang = SubtitleExtractor.normalizeIso(fmt.language)
                val langLabel = lang?.let { LangUtil.displayName(it) } ?: "ट्रैक ${gi + 1}"
                val label = fmt.label?.takeIf { it.isNotBlank() }
                val title = if (label != null) "$langLabel ($label)" else langLabel
                val opt = SubtitleTrackOption(
                    id = if (isImg) "m3-img:$gi:$ti" else "m3-txt:$gi:$ti",
                    title = title,
                    language = lang,
                    isImageTrack = isImg,
                    groupIndex = gi,
                    trackIndex = ti,
                )
                if (isImg) img.add(opt) else text.add(opt)
            }
        }
        return text to img
    }

    private suspend fun clockLoop() {
        while (scope.isActive) {
            val pos = player.currentPosition / 1000.0
            positionSec.value = pos
            ocrAnchor.updatePlayhead(pos)
            val dur = player.duration
            if (dur > 0 && dur != C.TIME_UNSET) durationSec.value = dur / 1000.0

            val playing = player.isPlaying
            val active = activeSource.value

            // Gate playback until initial lines & first neural audio are ready (never late!)
            if (dubEnabled.value && active != ActiveSubtitleSource.NONE) {
                val linesReady = engine.lines.value.isNotEmpty()
                val firstAudioReady = if (linesReady) engine.isFirstUpcomingLineReady(pos) else false
                val needPipelineBuffer = !finished.value && pos > processedUntil.value - 0.6
                val shouldHold = (needPipelineBuffer || (linesReady && !firstAudioReady)) && !liveMedia3TextMode && !liveMedia3PgsMode

                if (shouldHold) {
                    if (playing) player.pause()
                    waitingForDub.value = true
                } else if (waitingForDub.value) {
                    val enoughAhead = finished.value || processedUntil.value > pos + 4.0 || linesReady
                    if (enoughAhead && firstAudioReady) {
                        waitingForDub.value = false
                        if (!userPaused) player.play()
                    }
                }
            } else if (waitingForDub.value) {
                waitingForDub.value = false
                if (!userPaused && !playing) player.play()
            }

            engine.tick(pos, player.isPlaying)

            if (playing && abs(pos - lastSavedPos) >= 3.0) {
                saveProgressNow()
            }
            delay(100)
        }
    }

    private fun launchPipeline() {
        pipelineGen++
        val myGen = pipelineGen
        pipelineJob?.cancel()
        bgProbeJob?.cancel()
        engine.stop()
        engine.setLines(emptyList())
        engine.live = false
        liveMedia3TextMode = false
        liveMedia3PgsMode = false
        liveCuePrepared = false
        liveCueTranslate = false
        lastCueText = ""
        nextLineId = 0
        processedUntil.value = 0.0
        finished.value = false
        warning.value = null
        showScreenHint.value = false
        waitingForDub.value = false
        syncEngineFromPrefs()

        pipelineJob = scope.launch {
            try {
                runPipeline(myGen)
            } catch (_: CancellationException) {
                // clean switch / close
            } catch (t: Throwable) {
                if (myGen == pipelineGen) {
                    warning.value = t.message ?: t.toString()
                    finished.value = true
                    waitingForDub.value = false
                    status.value = ""
                }
            }
        }
    }

    private suspend fun runPipeline(gen: Int) {
        // Briefly wait for ExoPlayer tracks to populate (fast for local files)
        var tries = 0
        while (player.currentTracks.isEmpty && tries++ < 12) {
            delay(100)
        }

        val localFile = if (!source.startsWith("content://") && !source.startsWith("file://")) File(source) else null
        val fileCatalog = if (localFile != null && localFile.isFile) {
            SubtitleExtractor.discoverTracks(localFile)
        } else {
            SubtitleCatalog(emptyList(), emptyList())
        }
        val (m3TextTracks, m3ImgTracks) = collectMedia3TextTracks()

        val allTextTracks = if (fileCatalog.hasTextSubtitles) fileCatalog.textTracks else m3TextTracks
        val allImgTracks = if (fileCatalog.hasImageSubtitles) fileCatalog.imageTracks else m3ImgTracks
        availableTracks.value = allTextTracks + allImgTracks

        val choice = sourceChoice.value
        val hasText = allTextTracks.isNotEmpty()
        val hasImage = allImgTracks.isNotEmpty()

        when (choice) {
            SubtitleSourceChoice.TEXT_SUBTITLES -> {
                if (!runTextSubtitlePipeline(gen, localFile, fileCatalog, m3TextTracks)) {
                    activeSource.value = ActiveSubtitleSource.NONE
                    finished.value = true
                    status.value = ""
                    warning.value = "इस वीडियो में टेक्स्ट सबटाइटल नहीं मिले — 'स्क्रीन पर लिखे सबटाइटल' या 'आवाज़ से (Whisper)' चुनें।"
                }
            }
            SubtitleSourceChoice.SCREEN_OCR -> {
                if (!runScreenOcrPipeline(gen, localFile, hasImage, m3ImgTracks)) {
                    if (!MlKitOcr.available) {
                        warning.value = "Google Play Services OCR उपलब्ध नहीं है — आवाज़ से (Whisper) चल रहा है।"
                        runWhisperPipeline(gen)
                    } else {
                        finished.value = true
                        status.value = ""
                        warning.value = "स्क्रीन पर सबटाइटल नहीं मिले — स्रोत बदलकर 'आवाज़ से (Whisper)' चुनें।"
                    }
                }
            }
            SubtitleSourceChoice.WHISPER -> {
                runWhisperPipeline(gen)
            }
            SubtitleSourceChoice.AUTO -> {
                // Priority: Source 1 (text subs) > Source 2 (on-screen OCR / PGS) > Source 3 (Whisper)
                if (hasText && runTextSubtitlePipeline(gen, localFile, fileCatalog, m3TextTracks)) {
                    // Background check for Source 2 so we can show the hint pill if BOTH exist!
                    if (!screenHintDismissed) {
                        if (hasImage) {
                            showScreenHint.value = true
                        } else if (MlKitOcr.checkAvailable(context)) {
                            bgProbeJob = scope.launch {
                                val found = LocalVideoOCRScanner.probe(context, source, prefs.ocrLanguage)
                                if (gen == pipelineGen && found && !screenHintDismissed && activeSource.value == ActiveSubtitleSource.TEXT_SUBTITLES) {
                                    showScreenHint.value = true
                                }
                            }
                        }
                    }
                    return
                }

                // Try Source 2 (image subtitle track OR cached/probed burned-in subtitles)
                val ocrLang = prefs.ocrLanguage
                val hasCachedOcr = OCRCache.load(context, source, ocrLang) != null
                if (MlKitOcr.checkAvailable(context)) {
                    val shouldUseOcr = hasImage || hasCachedOcr || run {
                        status.value = "स्क्रीन पर लिखे सबटाइटल खोज रहा हूँ…"
                        LocalVideoOCRScanner.probe(context, source, ocrLang)
                    }
                    if (shouldUseOcr && runScreenOcrPipeline(gen, localFile, hasImage, m3ImgTracks)) {
                        return
                    }
                }

                // Fallback Source 3: Whisper
                runWhisperPipeline(gen)
            }
        }
    }

    private suspend fun runTextSubtitlePipeline(
        gen: Int,
        localFile: File?,
        fileCatalog: SubtitleCatalog,
        m3TextTracks: List<SubtitleTrackOption>,
    ): Boolean {
        // Fast path: full cue list upfront from sidecar (.srt/.vtt/.ass) or MKV EBML -> enables 40 s prefetch!
        if (localFile != null && fileCatalog.hasTextSubtitles) {
            status.value = "सबटाइटल पढ़ रहा हूँ…"
            val wantTrack = selectedTrackId.value?.takeIf { it.startsWith("sidecar:") || it.startsWith("mkv:") }
            val extracted = SubtitleExtractor.extract(localFile, target.code, wantTrack)
            if (extracted != null && extracted.cues.isNotEmpty() && gen == pipelineGen) {
                selectedTrackId.value = extracted.trackId
                activeSource.value = ActiveSubtitleSource.TEXT_SUBTITLES
                // Disable Media3 native subtitle rendering so we don't duplicate captions
                player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
                val srcLang = extracted.language ?: LangUtil.inferFromText(
                    extracted.cues.take(8).joinToString(" ") { it.text.ifBlank { it.displayText } }
                )
                sourceLanguage.value = srcLang
                translateAndFeedCues(gen, extracted.cues, srcLang)
                finished.value = true
                processedUntil.value = Double.MAX_VALUE
                status.value = ""
                return true
            }
        }

        // Secondary path: Media3 live text tracks (e.g. MP4 tx3g / content:// URI embedded text tracks)
        if (m3TextTracks.isNotEmpty()) {
            val chosen = m3TextTracks.firstOrNull { it.id == selectedTrackId.value } ?: m3TextTracks.first()
            selectedTrackId.value = chosen.id
            activeSource.value = ActiveSubtitleSource.TEXT_SUBTITLES
            liveMedia3TextMode = true
            liveCueLang = chosen.language
            engine.live = true
            selectMedia3SubtitleTrack(chosen)
            finished.value = true
            processedUntil.value = Double.MAX_VALUE
            status.value = "सबटाइटल से ${target.hindiName} डब चल रहा है"
            return true
        }
        return false
    }

    private suspend fun translateAndFeedCues(gen: Int, cues: List<SubtitleCue>, srcLang: String) {
        val needTranslate = !LangUtil.same(srcLang, target.code)
        var canTranslate = false
        if (needTranslate) {
            canTranslate = translate.prepare(srcLang, target) { if (gen == pipelineGen) status.value = it }
            if (!canTranslate) {
                warning.value = "इस भाषा का अनुवाद फोन पर उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।"
            }
        }
        val english = LangUtil.same(srcLang, "en")
        val batchSize = 24
        var idx = 0
        while (idx < cues.size && gen == pipelineGen) {
            val endIdx = minOf(cues.size, idx + batchSize)
            val slice = cues.subList(idx, endIdx)
            val speakIndices = ArrayList<Int>()
            val speakTexts = ArrayList<String>()
            for ((i, c) in slice.withIndex()) {
                if (c.speakable && c.text.isNotBlank()) {
                    speakIndices.add(i)
                    speakTexts.add(c.text)
                }
            }
            var translated = if (canTranslate && speakTexts.isNotEmpty()) {
                status.value = "अनुवाद हो रहा है… (${endIdx}/${cues.size})"
                translate.translate(speakTexts)
            } else speakTexts

            if (target == DubLanguage.HI && prefs.hinglish && translated.isNotEmpty()) {
                translated = translated.mapIndexed { i, t ->
                    Hinglish.convert(t, if (english) speakTexts[i] else null)
                }
            }

            val trMap = HashMap<Int, String>(speakIndices.size)
            for ((k, origIdx) in speakIndices.withIndex()) trMap[origIdx] = translated[k]

            val dubLines = slice.mapIndexed { i, c ->
                val outText = if (c.speakable) (trMap[i] ?: c.text) else c.displayText
                DubLine(
                    id = nextLineId++,
                    start = c.start,
                    end = c.end,
                    source = c.displayText,
                    text = outText,
                    speakable = c.speakable && outText.isNotBlank(),
                )
            }
            if (idx == 0) engine.setLines(dubLines) else engine.append(dubLines)
            idx = endIdx
        }
    }

    private suspend fun runScreenOcrPipeline(
        gen: Int,
        localFile: File?,
        hasImageTracks: Boolean,
        m3ImgTracks: List<SubtitleTrackOption>,
    ): Boolean {
        if (!MlKitOcr.checkAvailable(context)) return false
        val ocrLang = prefs.ocrLanguage
        activeSource.value = ActiveSubtitleSource.SCREEN_OCR

        // 1. Check per-file OCR cache first (instant!)
        val cached = OCRCache.load(context, source, ocrLang)
        if (cached != null && cached.cues.isNotEmpty() && gen == pipelineGen) {
            status.value = "कैश से स्क्रीन सबटाइटल लोड हो रहे हैं…"
            val cleanedCues = cached.cues.mapNotNull { oc ->
                val cl = SubtitleTextCleaner.cleanSDH(oc.text) ?: return@mapNotNull null
                SubtitleCue(oc.start, oc.end, cl.speechText, cl.displayText, !cl.isTagOnly)
            }
            if (cleanedCues.isNotEmpty()) {
                val srcLang = cached.detectedLanguage
                    ?: LangUtil.inferFromText(cleanedCues.take(6).joinToString(" ") { it.text })
                sourceLanguage.value = srcLang
                translateAndFeedCues(gen, cleanedCues, srcLang)
                finished.value = true
                processedUntil.value = Double.MAX_VALUE
                status.value = ""
                return true
            }
        }

        // 2. If Media3 has PGS / VobSub bitmap tracks, enable bitmap Cue OCR directly (exact timing!)
        if (m3ImgTracks.isNotEmpty()) {
            val chosen = m3ImgTracks.firstOrNull { it.id == selectedTrackId.value } ?: m3ImgTracks.first()
            selectedTrackId.value = chosen.id
            liveMedia3PgsMode = true
            liveCueLang = chosen.language
            engine.live = true
            selectMedia3SubtitleTrack(chosen)
            finished.value = true
            processedUntil.value = Double.MAX_VALUE
            status.value = "PGS / इमेज सबटाइटल OCR से डब चल रहा है…"
            return true
        }

        // 3. Ahead-of-playback pre-scan via MediaMetadataRetriever at ~4.5 fps
        status.value = "स्क्रीन सबटाइटल पहले से पढ़ रहा हूँ…"
        val packets = if (hasImageTracks && localFile != null) {
            SubtitleExtractor.extractMkvImagePackets(localFile, target.code)
        } else null

        var detectedLang: String? = null
        var trPrepared = false
        var canTranslate = false
        var totalAdded = 0
        val startT = max(0.0, player.currentPosition / 1000.0)
        ocrAnchor.updatePlayhead(startT)

        val outcome = LocalVideoOCRScanner.scan(
            context = context,
            source = source,
            providedDuration = durationSec.value,
            startTime = startT,
            ocrLanguage = ocrLang,
            anchor = ocrAnchor,
            imagePackets = packets,
        ) { batch, safeUntil, langHint ->
            if (gen != pipelineGen) return@scan
            processedUntil.value = safeUntil
            val durStr = if (durationSec.value > 0) " / ${SystemInfo.formatClock(durationSec.value)}" else ""
            status.value = "स्क्रीन सबटाइटल पढ़ रहा हूँ… ${SystemInfo.formatClock(safeUntil)}$durStr"
            if (batch.isEmpty()) return@scan

            val cleaned = batch.mapNotNull { oc ->
                val cl = SubtitleTextCleaner.cleanSDH(oc.text) ?: return@mapNotNull null
                SubtitleCue(oc.start, oc.end, cl.speechText, cl.displayText, !cl.isTagOnly)
            }
            if (cleaned.isEmpty()) return@scan

            if (detectedLang == null) {
                detectedLang = langHint ?: LangUtil.inferFromText(cleaned.joinToString(" ") { it.text.ifBlank { it.displayText } })
                sourceLanguage.value = detectedLang
            }
            val src = detectedLang ?: "en"
            if (!trPrepared) {
                trPrepared = true
                if (!LangUtil.same(src, target.code)) {
                    canTranslate = translate.prepare(src, target) { if (gen == pipelineGen) status.value = it }
                }
            }
            val english = LangUtil.same(src, "en")
            val speakIdx = ArrayList<Int>()
            val speakSrc = ArrayList<String>()
            cleaned.forEachIndexed { i, c ->
                if (c.speakable && c.text.isNotBlank()) { speakIdx.add(i); speakSrc.add(c.text) }
            }
            var outTexts = if (canTranslate && speakSrc.isNotEmpty()) translate.translate(speakSrc) else speakSrc
            if (target == DubLanguage.HI && prefs.hinglish && outTexts.isNotEmpty()) {
                outTexts = outTexts.mapIndexed { i, t -> Hinglish.convert(t, if (english) speakSrc[i] else null) }
            }
            val map = HashMap<Int, String>(speakIdx.size)
            speakIdx.forEachIndexed { k, idx -> map[idx] = outTexts[k] }
            val dubLines = cleaned.mapIndexed { i, c ->
                val txt = if (c.speakable) (map[i] ?: c.text) else c.displayText
                DubLine(nextLineId++, c.start, c.end, c.displayText, txt, speakable = c.speakable && txt.isNotBlank())
            }
            totalAdded += dubLines.size
            engine.append(dubLines)
        }

        if (gen != pipelineGen) return true
        finished.value = true
        status.value = ""
        return totalAdded > 0 || outcome.cues.isNotEmpty()
    }

    private suspend fun runWhisperPipeline(gen: Int) {
        activeSource.value = ActiveSubtitleSource.WHISPER
        val model = prefs.model
        status.value = if (Asr.isDownloaded(context, model)) "वीडियो की आवाज़ निकाल रहा हूँ…" else "मॉडल तैयार हो रहा है…"
        val modelJob = scope.launch { Asr.ensure(context, model) { if (gen == pipelineGen) status.value = it } }
        val samples = AudioDecode.decode16k(context, source)
        durationSec.value = samples.size / 16000.0
        modelJob.join()
        if (gen != pipelineGen) return

        status.value = "बोली ढूँढ रहा हूँ…"
        val segs = Asr.segments(samples)
        if (segs.isEmpty()) {
            warning.value = "इस वीडियो में बोली नहीं मिली।"
            finished.value = true
            status.value = ""
            return
        }

        var lang: String? = null
        var doTranslate = false
        var pivot = false
        val batch = ArrayList<Heard>()

        suspend fun flush(upTo: Int) {
            if (batch.isEmpty()) {
                processedUntil.value = upTo / 16000.0
                return
            }
            var texts = batch.map { it.text }
            if (doTranslate) texts = translate.translate(texts)
            if (target == DubLanguage.HI && prefs.hinglish) {
                val english = pivot || LangUtil.same(lang, "en")
                texts = texts.mapIndexed { i, t -> Hinglish.convert(t, if (english) batch[i].text else null) }
            }
            val lines = batch.mapIndexed { i, h ->
                val pitch = if (prefs.voiceMode == VoiceMode.PER_CHAR) {
                    AudioDecode.medianPitch(samples, h.samplesFrom, h.samplesTo)
                } else null
                DubLine(nextLineId++, h.start, h.end, h.text, texts[i], pitch = pitch)
            }.filter { it.text.isNotBlank() }
            engine.append(lines)
            batch.clear()
            processedUntil.value = upTo / 16000.0
        }

        for ((n, s) in segs.withIndex()) {
            if (gen != pipelineGen) return
            status.value = "आगे की डब तैयार हो रही है… ${SystemInfo.formatClock(s.first / 16000.0)} / ${SystemInfo.formatClock(durationSec.value)}"
            val piece = samples.copyOfRange(s.first, minOf(s.second, samples.size))
            var (text, l) = Asr.transcribe(context, model, piece, pivot)
            if (lang == null && text.isNotBlank()) {
                lang = l.ifBlank { LangUtil.inferFromText(text, "en") }
                sourceLanguage.value = lang
                if (!LangUtil.same(lang, target.code)) {
                    doTranslate = translate.prepare(lang!!, target) { if (gen == pipelineGen) status.value = it }
                    if (!doTranslate) {
                        pivot = true
                        doTranslate = target != DubLanguage.EN && translate.prepare("en", target) { if (gen == pipelineGen) status.value = it }
                        warning.value = "${LangUtil.displayName(lang!!)} से सीधा अनुवाद नहीं होता, पहले English में बदल रहा हूँ।"
                        text = Asr.transcribe(context, model, piece, true).first
                    }
                }
            }
            if (text.isNotBlank()) batch.add(Heard(s.first / 16000.0, s.second / 16000.0, text, s.first, s.second))
            if (batch.size >= (if (n < 4) 1 else 4)) flush(s.second)
        }
        flush(samples.size)
        finished.value = true
        status.value = ""
    }

    private fun selectMedia3SubtitleTrack(opt: SubtitleTrackOption) {
        val groups = player.currentTracks.groups
        if (opt.groupIndex !in groups.indices) return
        val g = groups[opt.groupIndex]
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .addOverride(TrackSelectionOverride(g.mediaTrackGroup, listOf(opt.trackIndex)))
            .build()
    }

    private suspend fun handlePgsBitmapCue(gen: Int, posSec: Double, bmp: Bitmap) = pgsMutex.withLock {
        if (gen != pipelineGen || !liveMedia3PgsMode) return@withLock
        val res = PgsBitmapOCR.recognizeBitmap(context, bmp, prefs.ocrLanguage) ?: return@withLock
        handleLiveTextCue(gen, posSec, res.text, res.detectedLanguage)
    }

    private suspend fun handleLiveTextCue(gen: Int, t: Double, raw: String, langOverride: String? = null) = cueMutex.withLock {
        if (gen != pipelineGen) return@withLock
        val cleaned = SubtitleTextCleaner.cleanSRTorVTT(raw) ?: return@withLock
        if (cleaned.displayText == lastCueText) return@withLock
        lastCueText = cleaned.displayText

        if (cleaned.isTagOnly) {
            engine.append(listOf(DubLine(nextLineId++, t, t + 2.5, cleaned.displayText, cleaned.displayText, speakable = false)))
            return@withLock
        }
        val src = langOverride ?: liveCueLang ?: LangUtil.inferFromText(cleaned.speechText, "en")
        sourceLanguage.value = src
        if (!liveCuePrepared) {
            liveCuePrepared = true
            liveCueTranslate = !LangUtil.same(src, target.code) &&
                translate.prepare(src, target) { if (gen == pipelineGen) status.value = it }
            status.value = ""
        }
        var out = if (liveCueTranslate) translate.translate(listOf(cleaned.speechText)).firstOrNull() ?: cleaned.speechText else cleaned.speechText
        if (target == DubLanguage.HI && prefs.hinglish) {
            out = Hinglish.convert(out, if (LangUtil.same(src, "en")) cleaned.speechText else null)
        }
        val estDur = max(2.0, out.length / target.charsPerSecond + 0.5)
        engine.append(listOf(DubLine(nextLineId++, t, t + estDur, cleaned.displayText, out, speakable = true)))
    }

    override fun close() {
        saveProgressNow()
        pipelineJob?.cancel()
        bgProbeJob?.cancel()
        clockJob?.cancel()
        player.removeListener(playerListener)
        translate.close()
        player.release()
        super.close()
    }
}

/**
 * YouTube video on m.youtube.com in a WebView:
 * - Source 1: YouTube's own CC (with track picker + ASS/SDH cleanup + YouTube auto-translate or ML Kit fallback)
 * - Source 2: On-screen OCR (~3 fps WebView video-area capture, masking our own overlay)
 * - Auto priority: 1 > 2, with hint pill when both exist
 */
@SuppressLint("SetJavaScriptEnabled")
class YouTubeDubSession(context: Context, prefs: Prefs, private var videoId: String) : DubSession(context, prefs) {
    init { engine.overWebVideo = true }

    val noCaptions = MutableStateFlow(false)
    val pageTitle = MutableStateFlow("YouTube")
    val fullscreenState = MutableStateFlow(false)
    val customFullscreenView = MutableStateFlow<View?>(null)
    val currentVideoId = MutableStateFlow(videoId)
    var web: WebView? = null
        private set

    private var customViewCallback: WebChromeClient.CustomViewCallback? = null
    private val main = Handler(Looper.getMainLooper())
    private val translate = Translate()
    private val ocrEmitter = LiveOCREmitter()
    private val ocrMutex = Mutex()
    private var ocrLoopJob: Job? = null
    private var started = false
    private var lastVideoRect: RectF? = null
    private var lastT = 0.0
    private var lastPlaying = false
    private var lastAd = false
    private var ocrLineId = 100_000
    private var ocrLangPrepared = false
    private var ocrTranslate = false
    private var ocrDetectedLang: String? = null
    private var ccAvailable = false

    fun makeWebView(): WebView {
        web?.let { return it }
        val w = WebView(context)
        w.settings.javaScriptEnabled = true
        w.settings.domStorageEnabled = true
        w.settings.mediaPlaybackRequiresUserGesture = false
        w.webChromeClient = object : WebChromeClient() {
            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                if (view == null) {
                    callback?.onCustomViewHidden()
                    return
                }
                customViewCallback?.onCustomViewHidden()
                customViewCallback = callback
                customFullscreenView.value = view
                setFullScreenState(true)
            }

            override fun onHideCustomView() {
                val cb = customViewCallback
                customViewCallback = null
                customFullscreenView.value = null
                runCatching { cb?.onCustomViewHidden() }
                setFullScreenState(false)
            }
        }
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

    fun setFullScreenState(on: Boolean) {
        if (!on && customFullscreenView.value != null) {
            val cb = customViewCallback
            customViewCallback = null
            customFullscreenView.value = null
            runCatching { cb?.onCustomViewHidden() }
        }
        fullscreenState.value = on
        if (on && activeSource.value == ActiveSubtitleSource.YOUTUBE_CC) {
            // Stop background screen-subtitle probe in fullscreen
            stopOcrLoop()
        }
        if (customFullscreenView.value == null) {
            js("window.__vdSetAppFullscreen && __vdSetAppFullscreen($on)")
        }
        engine.handleAudioRecovery()
        js("window.__vd && __vd.reassertDuck && __vd.reassertDuck()")
    }

    fun pauseForBackground() {
        engine.stop()
        js("var v=document.querySelector('video'); if(v && !v.paused) v.pause();")
        web?.onPause()
    }

    fun resumeFromBackground() {
        web?.onResume()
        engine.handleAudioRecovery()
    }

    fun canGoBack(): Boolean = web?.canGoBack() == true
    fun goBack() { web?.goBack() }

    inner class Bridge {
        @JavascriptInterface
        fun post(channel: String, json: String) {
            if (channel != "vd") return
            main.post { onMessage(runCatching { JSONObject(json) }.getOrNull() ?: return@post) }
        }
    }

    private fun js(code: String) {
        main.post { web?.evaluateJavascript(code, null) }
    }

    override fun transportToggle() { js("window.__vd && __vd.togglePlay && __vd.togglePlay()") }
    override fun transportSeekBy(seconds: Double) {
        transportTime.value = (transportTime.value + seconds).coerceAtLeast(0.0)
        js("window.__vd && __vd.seekBy && __vd.seekBy($seconds)")
    }
    override fun transportSeekTo(seconds: Double) {
        val t = seconds.coerceAtLeast(0.0)
        transportTime.value = t
        js("window.__vd && __vd.seekTo && __vd.seekTo($t)")
    }
    override fun transportLoadQualities() {
        main.post {
            web?.evaluateJavascript("window.__vd && __vd.qualities ? JSON.stringify(__vd.qualities()) : '[]'") { res ->
                val list = runCatching {
                    // evaluateJavascript returns a JSON-encoded string of our JSON string
                    val inner = JSONArray(JSONArray("[$res]").getString(0))
                    (0 until inner.length()).map { inner.getString(it) }.filter { it.isNotBlank() }
                }.getOrDefault(emptyList())
                transportQualities.value = list
            }
        }
    }
    override fun transportSetQuality(q: String) {
        val safe = q.replace("'", "")
        js("window.__vd && __vd.setQuality && __vd.setQuality('$safe')")
    }

    override fun onTranslationModelReady() {
        if (dubEnabled.value) restart(selectedTrackId.value)
    }

    fun restart(wantedTrack: String? = null) {
        stopOcrLoop()
        engine.stop()
        engine.setLines(emptyList())
        engine.live = false
        noCaptions.value = false
        warning.value = null
        showScreenHint.value = false
        if (sourceChoice.value == SubtitleSourceChoice.SCREEN_OCR) {
            startScreenOcrMode()
            return
        }
        val trArg = if (wantedTrack != null) ", ${JSONObject.quote(wantedTrack)}" else ""
        js("window.__vd && __vd.start('${target.ytCode}'$trArg)")
    }

    override fun setOriginalLevel(level: Float) {
        if (prefs.ytMuteWhileSpeaking) {
            js("window.__vd && __vd.setMuted(${level < 0.9f})")
        } else {
            js("window.__vd && __vd.setVolume(${level.coerceIn(0f, 1f)})")
        }
    }

    override fun setRate(rate: Float) {
        val eff = (userSpeed.value * rate).coerceIn(0.5f, 2.0f)
        js("window.__vd && __vd.setRate($eff)")
    }

    override fun selectSource(choice: SubtitleSourceChoice) {
        if (choice == SubtitleSourceChoice.WHISPER) {
            warning.value = "YouTube के लिए सबटाइटल या स्क्रीन OCR उपलब्ध हैं। Whisper के लिए वीडियो फाइल खोलें।"
            return
        }
        sourceChoice.value = choice
        if (choice == SubtitleSourceChoice.SCREEN_OCR) {
            showScreenHint.value = false
            startScreenOcrMode()
        } else {
            restart(selectedTrackId.value)
        }
    }

    override fun selectTrack(trackId: String) {
        selectedTrackId.value = trackId
        sourceChoice.value = SubtitleSourceChoice.TEXT_SUBTITLES
        restart(trackId)
    }

    override fun selectOcrLanguage(lang: OCRLanguageOption) {
        prefs.changeOcrLanguage(lang)
        if (activeSource.value == ActiveSubtitleSource.SCREEN_OCR) {
            ocrEmitter.reset()
            ocrLangPrepared = false
        }
    }

    override fun changeTargetLanguage(lang: DubLanguage) {
        if (prefs.target == lang) return
        prefs.changeTarget(lang)
        syncEngineFromPrefs()
        restart(selectedTrackId.value)
    }

    private fun startScreenOcrMode() {
        stopOcrLoop()
        engine.stop()
        engine.setLines(emptyList())
        engine.live = true
        ocrEmitter.reset()
        ocrLangPrepared = false
        ocrTranslate = false
        ocrDetectedLang = null
        activeSource.value = ActiveSubtitleSource.SCREEN_OCR
        status.value = "स्क्रीन सबटाइटल लाइव पढ़ रहा हूँ…"
        startOcrLoop(probeOnly = false)
    }

    private fun stopOcrLoop() {
        ocrLoopJob?.cancel()
        ocrLoopJob = null
    }

    private fun startOcrLoop(probeOnly: Boolean) {
        stopOcrLoop()
        if (probeOnly && fullscreenState.value) return
        if (!MlKitOcr.checkAvailable(context)) return
        ocrLoopJob = scope.launch {
            var probeHits = 0
            var probeChecks = 0
            while (isActive) {
                delay(if (probeOnly) 1800L else 340L) // probe checks every 1.8s (max 8); live OCR ~3 fps
                val w = web ?: continue
                val vr = lastVideoRect ?: continue
                if (!lastPlaying || lastAd) continue
                if (!probeOnly && !dubEnabled.value) continue
                if (probeOnly && (fullscreenState.value || screenHintDismissed || activeSource.value != ActiveSubtitleSource.YOUTUBE_CC)) break
                if (probeOnly) {
                    probeChecks++
                    if (probeChecks > 8) break
                }

                val band = ocrEmitter.captureWebViewBand(w, vr, emptyList(), 0.70, 0.30) ?: continue
                try {
                    val (cue, lang) = ocrEmitter.processBandBitmap(
                        context, band.first, band.second, lastT, isTop = false, prefs.ocrLanguage, band.third
                    )
                    if (cue != null) {
                        if (probeOnly) {
                            probeHits++
                            if (probeHits >= 2) {
                                showScreenHint.value = true
                                break
                            }
                        } else {
                            handleOcrCue(cue, lang)
                        }
                    }
                } finally {
                    band.first.recycle()
                }
            }
        }
    }

    // Captions the YouTube player is drawing (sent while its caption file could not be caught):
    // exact text, so they replace screen OCR until the file itself arrives.
    private var domCueCount = 0
    private suspend fun handleDomCue(m: JSONObject) {
        if (ccAvailable || !dubEnabled.value) return
        if (sourceChoice.value == SubtitleSourceChoice.SCREEN_OCR || sourceChoice.value == SubtitleSourceChoice.WHISPER) return
        val text = m.optString("text").trim()
        if (text.isEmpty()) return
        if (activeSource.value != ActiveSubtitleSource.YOUTUBE_CC || !engine.live) {
            stopOcrLoop()
            if (!engine.live) {
                engine.stop()
                engine.setLines(emptyList())
                engine.live = true
                ocrEmitter.reset()
                ocrLangPrepared = false
                ocrTranslate = false
                ocrDetectedLang = null
            }
            noCaptions.value = false
            activeSource.value = ActiveSubtitleSource.YOUTUBE_CC
            status.value = "YouTube के दिख रहे सबटाइटल से डब कर रहा हूँ…"
        }
        val lang = m.optString("lang").ifBlank { null }
        if (domCueCount++ % 10 == 0) android.util.Log.i("VaaniDub", "yt domcue #$domCueCount lang=$lang t=${m.optDouble("start")} '${text.take(40)}'")
        if (lang != null && LangUtil.same(lang, target.code)) {
            // already in the dub language (the player translated it): no on-device model needed
            ocrMutex.withLock {
                val cleaned = SubtitleTextCleaner.cleanSDH(text) ?: return@withLock
                var out = cleaned.speechText
                if (target == DubLanguage.HI && prefs.hinglish) out = Hinglish.convert(out, null)
                engine.append(listOf(DubLine(ocrLineId++, m.optDouble("start"), m.optDouble("end"), cleaned.displayText, out, speakable = !cleaned.isTagOnly)))
            }
            return
        }
        handleOcrCue(OCRCue(m.optDouble("start"), m.optDouble("end"), text), lang)
    }

    private suspend fun handleOcrCue(cue: OCRCue, detectedLang: String?) = ocrMutex.withLock {
        val cleaned = SubtitleTextCleaner.cleanSDH(cue.text) ?: return@withLock
        if (cleaned.isTagOnly) {
            engine.append(listOf(DubLine(ocrLineId++, cue.start, cue.end, cleaned.displayText, cleaned.displayText, speakable = false)))
            return@withLock
        }
        val src = detectedLang ?: ocrDetectedLang ?: LangUtil.inferFromText(cleaned.speechText, "en")
        ocrDetectedLang = src
        sourceLanguage.value = src
        if (!ocrLangPrepared) {
            ocrLangPrepared = true
            ocrTranslate = !LangUtil.same(src, target.code) && translate.prepare(src, target) { status.value = it }
            status.value = ""
        }
        var out = if (ocrTranslate) translate.translate(listOf(cleaned.speechText)).firstOrNull() ?: cleaned.speechText else cleaned.speechText
        if (target == DubLanguage.HI && prefs.hinglish) {
            out = Hinglish.convert(out, if (LangUtil.same(src, "en")) cleaned.speechText else null)
        }
        engine.append(listOf(DubLine(ocrLineId++, cue.start, cue.end, cleaned.displayText, out, speakable = true)))
    }

    private fun onMessage(m: JSONObject) {
        when (m.optString("type")) {
            "ready" -> if (!started) {
                started = true
                if (userSpeed.value != 1f) setRate(1f)   // start at the Home "स्पीड" choice
                restart()
            }
            "status" -> status.value = m.optString("text")
            "diag" -> android.util.Log.i("VaaniDub", "yt " + m.optString("text"))
            "video" -> m.optString("videoId").takeIf { it.isNotBlank() && it != videoId }?.let {
                videoId = it
                currentVideoId.value = it
                selectedTrackId.value = null
                restart()
            }
            "fullscreen" -> {
                val want = if (m.optBoolean("toggle", false)) !fullscreenState.value else m.optBoolean("enter", true)
                setFullScreenState(want)
            }
            "nativeFullscreenEnded" -> {
                engine.handleAudioRecovery()
                js("window.__vd && __vd.reassertDuck && __vd.reassertDuck()")
            }
            "tick" -> {
                lastT = m.optDouble("t", 0.0)
                lastAd = m.optBoolean("ad")
                lastPlaying = m.optBoolean("playing") && !lastAd
                if (++tickLogCount % 30 == 0) {
                    android.util.Log.i("VaaniDub", "yt tick t=%.1f playing=%s ad=%s lines=%d cur=%s".format(
                        lastT, m.optBoolean("playing"), lastAd, engine.lines.value.size, engine.current.value?.id))
                }
                updateTransport(lastT, m.optDouble("d", 0.0), m.optBoolean("playing"), lastAd)
                m.optJSONObject("videoRect")?.let { r ->
                    val x = r.optDouble("x", 0.0).toFloat()
                    val y = r.optDouble("y", 0.0).toFloat()
                    val rw = r.optDouble("w", 0.0).toFloat()
                    val rh = r.optDouble("h", 0.0).toFloat()
                    if (rw > 40f && rh > 40f) lastVideoRect = RectF(x, y, x + rw, y + rh)
                }
                engine.tick(lastT, lastPlaying)
            }
            "audio" -> if (m.optBoolean("ok")) {
                engine.stop(); engine.setLines(emptyList())
                activeSource.value = ActiveSubtitleSource.NONE
                noCaptions.value = false; warning.value = null
                status.value = "YouTube की अपनी ${target.hindiName} आवाज़ चल रही है — अलग डब की ज़रूरत नहीं।"
            }
            "cues" -> scope.launch { handleCues(m) }
            "domcue" -> scope.launch { handleDomCue(m) }
        }
    }

    private data class Chunk(val start: Double, val end: Double, val text: String)

    private fun chunks(a: JSONArray?): List<Chunk> = (0 until (a?.length() ?: 0)).mapNotNull { i ->
        val o = a!!.optJSONObject(i) ?: return@mapNotNull null
        Chunk(o.optDouble("start"), o.optDouble("end"), o.optString("text"))
    }

    private var tickLogCount = 0

    private suspend fun handleCues(m: JSONObject) {
        android.util.Log.i("VaaniDub", "yt cues none=${m.optBoolean("none")} src=${m.optString("srcLang")} kind=${m.optString("kind")} " +
            "translated=${m.optBoolean("translated")} chunks=${m.optJSONArray("chunks")?.length()} reason=${m.optString("reason")}")
        m.optString("title").takeIf { it.isNotBlank() }?.let { pageTitle.value = it }
        val trArr = m.optJSONArray("tracks")
        if (trArr != null) {
            val list = (0 until trArr.length()).mapNotNull { i ->
                val o = trArr.optJSONObject(i) ?: return@mapNotNull null
                SubtitleTrackOption(o.optString("id"), o.optString("title"), o.optString("lang").ifBlank { null })
            }
            availableTracks.value = list
        }
        m.optString("trackId").takeIf { it.isNotBlank() }?.let { selectedTrackId.value = it }

        if (m.optBoolean("none")) {
            ccAvailable = false
            if (sourceChoice.value == SubtitleSourceChoice.AUTO && MlKitOcr.checkAvailable(context)) {
                startScreenOcrMode()
            } else {
                noCaptions.value = true
                activeSource.value = ActiveSubtitleSource.NONE
                status.value = ""
            }
            return
        }

        ccAvailable = true
        // Captions arrived late (after the automatic screen-OCR fallback started): CC wins.
        if (sourceChoice.value != SubtitleSourceChoice.SCREEN_OCR && sourceChoice.value != SubtitleSourceChoice.WHISPER && engine.live) {
            stopOcrLoop()
            engine.stop()
            engine.live = false
        }
        activeSource.value = ActiveSubtitleSource.YOUTUBE_CC
        val srcLang = m.optString("srcLang").ifBlank { "en" }
        sourceLanguage.value = srcLang
        val translated = m.optBoolean("translated")
        val rawChunksArr = m.optJSONArray("chunks")
        val srcChunksArr = m.optJSONArray("srcChunks")

        // Parse & clean YouTube chunks OFF the main thread to avoid UI jank/freezes
        val cleanedPairs = withContext(Dispatchers.Default) {
            val rawLines = chunks(rawChunksArr)
            val src = chunks(srcChunksArr)
            rawLines.mapIndexedNotNull { i, c ->
                val cl = SubtitleTextCleaner.cleanSRTorVTT(c.text) ?: return@mapIndexedNotNull null
                val orig = src.getOrNull(i)?.text?.let { SubtitleTextCleaner.cleanSRTorVTT(it)?.displayText } ?: cl.displayText
                Triple(c, cl, orig)
            }
        }
        var texts = cleanedPairs.map { it.second.speechText }

        if (!translated && !LangUtil.same(srcLang, target.code)) {
            status.value = "फोन पर अनुवाद कर रहा हूँ…"
            if (translate.prepare(srcLang, target) { status.value = it }) {
                texts = translate.translate(texts)
            } else {
                warning.value = "इस भाषा का अनुवाद उपलब्ध नहीं — मूल भाषा में बोल रहा हूँ।"
            }
        }
        if (target == DubLanguage.HI && prefs.hinglish) {
            val english = LangUtil.same(srcLang, "en")
            val before = texts
            // thousands of lines on long videos: keep it off the main thread
            texts = withContext(Dispatchers.Default) {
                before.mapIndexed { i, t ->
                    if (t.isBlank()) t else Hinglish.convert(t, if (english) cleanedPairs[i].third else null)
                }
            }
        }
        engine.setLines(cleanedPairs.mapIndexed { i, (c, cl, orig) ->
            val out = if (cl.isTagOnly) cl.displayText else texts[i]
            DubLine(i, c.start, c.end, orig, out, speakable = !cl.isTagOnly && out.isNotBlank())
        })
        status.value = ""
        android.util.Log.i("VaaniDub", "yt lines set n=${engine.lines.value.size} first=${engine.lines.value.firstOrNull()?.start} last=${engine.lines.value.lastOrNull()?.start}")

        // Background probe for burned-in screen subtitles (skipped in fullscreen, capped at 8 checks)
        if (sourceChoice.value == SubtitleSourceChoice.AUTO && !screenHintDismissed && !fullscreenState.value) {
            startOcrLoop(probeOnly = true)
        }
    }

    override fun close() {
        stopOcrLoop()
        js("window.__vd && __vd.stop()")
        web?.destroy()
        web = null
        translate.close()
        super.close()
    }
}

/**
 * In-app web browser + live dubbing (Source 1: page captions > Source 2: ~3 fps WebView OCR > Source 3: Web Audio Whisper)
 * plus video detection & download trigger.
 */
@SuppressLint("SetJavaScriptEnabled")
class WebDubSession(
    context: Context,
    prefs: Prefs,
    val startUrl: String,
    private val onNavigateYouTube: (String) -> Unit,
    private val onBlobSaved: (String, String) -> Unit,
) : DubSession(context, prefs) {
    init { engine.overWebVideo = true }


    val active = MutableStateFlow(false)
    val currentUrl = MutableStateFlow(startUrl)
    val pageTitle = MutableStateFlow(Uri.parse(startUrl).host ?: "वेब")
    val detectedVideos = MutableStateFlow<List<String>>(emptyList())
    val onlyStreams = MutableStateFlow(false)
    val picked = MutableStateFlow(false)
    val videoCount = MutableStateFlow(0)
    val canGoBackState = MutableStateFlow(false)
    val fullscreenState = MutableStateFlow(false)
    val customFullscreenView = MutableStateFlow<View?>(null)

    var web: WebView? = null
        private set

    private var customViewCallback: WebChromeClient.CustomViewCallback? = null
    private val main = Handler(Looper.getMainLooper())
    private val translate = Translate()
    private val ocrEmitter = LiveOCREmitter()
    private val cueMutex = Mutex()

    private var vad: com.k2fsa.sherpa.onnx.Vad? = null
    private var asrReady = false
    private var baseTime = -1.0
    private var pending = FloatList()
    private var lastT = -1.0
    private var lastPlaying = false
    private var lastSrc = ""
    private var lastVideoRect: RectF? = null
    private var lastOverlayRects: List<RectF> = emptyList()
    private var hasWebCaptions = false
    private var capLang: String? = null
    private var capPrepared = false
    private var capTranslate = false
    private var whisperLang: String? = null
    private var whisperTranslate = false
    private var whisperPivot = false
    private var nextId = 0
    private var ocrLoopJob: Job? = null
    private var asrInitJob: Job? = null

    private val pcmQueue = Channel<Triple<Double, Double, FloatArray>>(Channel.UNLIMITED)

    init {
        engine.live = true
        scope.launch { whisperWorker() }
    }

    fun makeWebView(): WebView {
        web?.let { return it }
        val w = WebView(context)
        w.settings.javaScriptEnabled = true
        w.settings.domStorageEnabled = true
        w.settings.mediaPlaybackRequiresUserGesture = false
        w.webChromeClient = object : WebChromeClient() {
            override fun onReceivedTitle(view: WebView?, title: String?) {
                if (!title.isNullOrBlank()) pageTitle.value = title
            }

            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                if (view == null) {
                    callback?.onCustomViewHidden()
                    return
                }
                customViewCallback?.onCustomViewHidden()
                customViewCallback = callback
                customFullscreenView.value = view
                setFullScreenState(true)
            }

            override fun onHideCustomView() {
                val cb = customViewCallback
                customViewCallback = null
                customFullscreenView.value = null
                runCatching { cb?.onCustomViewHidden() }
                setFullScreenState(false)
            }
        }
        w.addJavascriptInterface(object {
            @JavascriptInterface
            fun post(channel: String, json: String) {
                if (channel != "vdweb") return
                val o = runCatching { JSONObject(json) }.getOrNull() ?: return
                main.post { onWebMessage(o) }
            }
        }, "VDAndroid")

        val script = Assets.webScript(context)
        val earlyScript = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
        if (earlyScript) WebViewCompat.addDocumentStartJavaScript(w, script, setOf("*"))

        w.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val url = request.url.toString()
                LinkRouter.youtubeId(url)?.let { onNavigateYouTube(it); return true }
                val s = request.url.scheme ?: return false
                return s != "http" && s != "https"
            }

            override fun onPageFinished(view: WebView, url: String?) {
                url?.let { currentUrl.value = it }
                canGoBackState.value = view.canGoBack()
                if (!earlyScript) view.evaluateJavascript(script, null)
            }

            override fun doUpdateVisitedHistory(view: WebView?, url: String?, isReload: Boolean) {
                if (!url.isNullOrBlank()) currentUrl.value = url
                canGoBackState.value = view?.canGoBack() == true
            }
        }
        w.loadUrl(startUrl)
        web = w
        return w
    }

    fun pauseForBackground() {
        engine.stop()
        web?.onPause()
    }

    fun resumeFromBackground() {
        web?.onResume()
        engine.handleAudioRecovery()
    }

    fun setFullScreenState(on: Boolean) {
        if (!on && customFullscreenView.value != null) {
            val cb = customViewCallback
            customViewCallback = null
            customFullscreenView.value = null
            runCatching { cb?.onCustomViewHidden() }
        }
        fullscreenState.value = on
        if (on && activeSource.value == ActiveSubtitleSource.TEXT_SUBTITLES) {
            ocrLoopJob?.cancel()
            ocrLoopJob = null
        }
        if (customFullscreenView.value == null) {
            js("window.__vdSetAppFullscreen && __vdSetAppFullscreen($on)")
        }
        engine.handleAudioRecovery()
    }

    fun loadUrl(url: String) {
        LinkRouter.youtubeId(url)?.let { onNavigateYouTube(it); return }
        currentUrl.value = url
        web?.loadUrl(url)
    }

    fun canGoBack(): Boolean = web?.canGoBack() == true
    fun goBack() {
        web?.let { if (it.canGoBack()) it.goBack(); canGoBackState.value = it.canGoBack() }
    }
    fun reload() { web?.reload() }

    fun js(code: String) { main.post { web?.evaluateJavascript(code, null) } }

    override fun transportToggle() { js("window.__vdCap && __vdCap.transport && __vdCap.transport('toggle', 0)") }
    override fun transportSeekBy(seconds: Double) {
        transportTime.value = (transportTime.value + seconds).coerceAtLeast(0.0)
        js("window.__vdCap && __vdCap.transport && __vdCap.transport('seekBy', $seconds)")
    }
    override fun transportSeekTo(seconds: Double) {
        val t = seconds.coerceAtLeast(0.0)
        transportTime.value = t
        js("window.__vdCap && __vdCap.transport && __vdCap.transport('seekTo', $t)")
    }
    fun pickVideo() { js("window.__vdPick && __vdPick()") }
    fun clearPick() { js("window.__vdClearPick && __vdClearPick()") }
    fun extractBlob() { js("window.__vdExtractBlob && __vdExtractBlob()") }

    fun startLiveDub() {
        if (active.value) return
        active.value = true
        dubEnabled.value = true
        engine.dubEnabled = true
        warning.value = null
        status.value = "वीडियो चलाइए…"
        js("window.__vdCap && __vdCap.start()")
        syncPanel()
        applyActiveWebPipeline()
    }

    fun stopLiveDub() {
        active.value = false
        ocrLoopJob?.cancel(); ocrLoopJob = null
        asrInitJob?.cancel(); asrInitJob = null
        capPrepared = false; capLang = null
        activeSource.value = ActiveSubtitleSource.NONE
        js("window.__vdCap && __vdCap.stop(); window.__vdCap && __vdCap.setGain(1)")
        engine.stop()
        status.value = ""
        syncPanel()
    }

    override fun toggleDub(enabled: Boolean) {
        if (enabled && !active.value) startLiveDub()
        else if (!enabled && active.value) stopLiveDub()
        else super.toggleDub(enabled)
    }

    override fun setOriginalLevel(level: Float) {
        val g = if (prefs.ytMuteWhileSpeaking && level < 0.9f) 0f else level.coerceIn(0f, 1f)
        js("window.__vdCap && __vdCap.setGain($g)")
    }

    override fun setRate(rate: Float) {
        js("window.__vdCap && __vdCap.setRate(${rate.coerceIn(0.5f, 2.0f)})")
    }

    override fun setUserPlaybackSpeed(speed: Float) {
        super.setUserPlaybackSpeed(speed)
        js("window.__vdCap && __vdCap.setUserSpeed(${userSpeed.value})")
    }

    override fun selectSource(choice: SubtitleSourceChoice) {
        sourceChoice.value = choice
        if (choice == SubtitleSourceChoice.SCREEN_OCR) showScreenHint.value = false
        if (active.value) {
            engine.stop(); engine.setLines(emptyList())
            applyActiveWebPipeline()
        }
    }

    override fun selectTrack(trackId: String) {
        selectedTrackId.value = trackId
        js("window.__vdCap && __vdCap.selectTrack(${JSONObject.quote(trackId)})")
    }

    override fun selectOcrLanguage(lang: OCRLanguageOption) {
        prefs.changeOcrLanguage(lang)
        ocrEmitter.reset()
    }

    override fun changeTargetLanguage(lang: DubLanguage) {
        if (prefs.target == lang) return
        prefs.changeTarget(lang)
        syncEngineFromPrefs()
        capPrepared = false
        whisperLang = null
        engine.stop(); engine.setLines(emptyList())
        syncPanel()
    }

    private fun applyActiveWebPipeline() {
        ocrLoopJob?.cancel(); ocrLoopJob = null
        asrInitJob?.cancel(); asrInitJob = null
        val c = sourceChoice.value

        if (c == SubtitleSourceChoice.SCREEN_OCR || (c == SubtitleSourceChoice.AUTO && !hasWebCaptions && MlKitOcr.checkAvailable(context))) {
            startWebOcrLoop(probeOnly = false)
        } else if (c == SubtitleSourceChoice.AUTO && hasWebCaptions && !screenHintDismissed) {
            startWebOcrLoop(probeOnly = true)
        }

        if (c == SubtitleSourceChoice.WHISPER || (c == SubtitleSourceChoice.AUTO && !hasWebCaptions)) {
            asrInitJob = scope.launch {
                runCatching {
                    Asr.ensure(context, prefs.model) { if (!capPrepared && activeSource.value != ActiveSubtitleSource.SCREEN_OCR) status.value = it }
                    vad = Asr.newVad()
                    asrReady = true
                }.onFailure {
                    if (!capPrepared && activeSource.value != ActiveSubtitleSource.SCREEN_OCR) warning.value = it.message
                }
            }
        }
    }

    private fun startWebOcrLoop(probeOnly: Boolean) {
        ocrLoopJob?.cancel()
        if (probeOnly && fullscreenState.value) return
        if (!MlKitOcr.checkAvailable(context)) return
        ocrEmitter.reset()
        if (!probeOnly) {
            activeSource.value = ActiveSubtitleSource.SCREEN_OCR
            status.value = "वेब स्क्रीन सबटाइटल पढ़ रहा हूँ…"
        }
        ocrLoopJob = scope.launch {
            var probeHits = 0
            var probeChecks = 0
            while (isActive && active.value) {
                delay(if (probeOnly) 1800L else 340L) // probe capped at 8 checks; live OCR ~3 fps
                val w = web ?: continue
                val vr = lastVideoRect ?: continue
                if (!lastPlaying) continue
                if (probeOnly && (fullscreenState.value || screenHintDismissed || sourceChoice.value != SubtitleSourceChoice.AUTO)) break
                if (probeOnly) {
                    probeChecks++
                    if (probeChecks > 8) break
                }
                if (!probeOnly && sourceChoice.value == SubtitleSourceChoice.AUTO && hasWebCaptions) {
                    // Page captions appeared -> switch to Source 1 and probe for hint instead
                    activeSource.value = ActiveSubtitleSource.TEXT_SUBTITLES
                    break
                }

                val band = ocrEmitter.captureWebViewBand(w, vr, lastOverlayRects, 0.70, 0.30) ?: continue
                try {
                    val (cue, lang) = ocrEmitter.processBandBitmap(
                        context, band.first, band.second, max(0.0, lastT), isTop = false, prefs.ocrLanguage, band.third
                    )
                    if (cue != null) {
                        if (probeOnly) {
                            probeHits++
                            if (probeHits >= 2) { showScreenHint.value = true; break }
                        } else {
                            speakCue(cue.start, cue.end, cue.text, lang ?: "")
                        }
                    }
                } finally {
                    band.first.recycle()
                }
            }
        }
    }

    private fun syncPanel() {
        js("window.__vdPanelSet && __vdPanelSet({on:${active.value}, lang:'${target.code}', speed:${userSpeed.value}})")
    }

    private fun resetStream() {
        vad?.reset()
        pending = FloatList()
        baseTime = -1.0
        ocrEmitter.reset()
        engine.setLines(emptyList())
    }

    private fun onWebMessage(m: JSONObject) {
        when (m.optString("type")) {
            "videos" -> {
                val urls = m.optJSONArray("urls")?.let { a -> (0 until a.length()).map { a.getString(it) } } ?: emptyList()
                detectedVideos.value = urls
                onlyStreams.value = urls.isEmpty() && m.optBoolean("blob")
                picked.value = m.optBoolean("picked")
                videoCount.value = m.optInt("count")
            }
            "tracks" -> {
                val arr = m.optJSONArray("tracks") ?: return
                availableTracks.value = (0 until arr.length()).mapNotNull { i ->
                    val o = arr.optJSONObject(i) ?: return@mapNotNull null
                    SubtitleTrackOption(o.optString("id"), o.optString("label", "ट्रैक"), o.optString("lang").ifBlank { null })
                }
            }
            "tick" -> {
                val t = m.optDouble("t", 0.0)
                val src = m.optString("src")
                lastPlaying = m.optBoolean("playing")
                updateTransport(t, m.optDouble("d", 0.0), lastPlaying, false)
                hasWebCaptions = m.optBoolean("hasCaptions")
                if ((lastSrc.isNotEmpty() && src != lastSrc) || (lastT >= 0 && t < lastT - 2.0)) resetStream()
                lastSrc = src; lastT = t

                m.optJSONObject("videoRect")?.let { r ->
                    val x = r.optDouble("x", 0.0).toFloat()
                    val y = r.optDouble("y", 0.0).toFloat()
                    val rw = r.optDouble("w", 0.0).toFloat()
                    val rh = r.optDouble("h", 0.0).toFloat()
                    if (rw > 40f && rh > 40f) lastVideoRect = RectF(x, y, x + rw, y + rh)
                }
                val ov = m.optJSONArray("overlayRects")
                if (ov != null) {
                    val list = ArrayList<RectF>(ov.length())
                    for (i in 0 until ov.length()) {
                        val o = ov.optJSONObject(i) ?: continue
                        val x = o.optDouble("x", 0.0).toFloat()
                        val y = o.optDouble("y", 0.0).toFloat()
                        list.add(RectF(x, y, x + o.optDouble("w", 0.0).toFloat(), y + o.optDouble("h", 0.0).toFloat()))
                    }
                    lastOverlayRects = list
                }
                if (active.value) engine.tick(t, lastPlaying)
            }
            "capmode" -> {
                hasWebCaptions = true
                capLang = m.optString("lang").ifBlank { null }
                if (active.value && sourceChoice.value != SubtitleSourceChoice.SCREEN_OCR && sourceChoice.value != SubtitleSourceChoice.WHISPER) {
                    activeSource.value = ActiveSubtitleSource.TEXT_SUBTITLES
                    status.value = "सबटाइटल से डब हो रहा है…"
                    if (sourceChoice.value == SubtitleSourceChoice.AUTO && !screenHintDismissed) {
                        startWebOcrLoop(probeOnly = true)
                    }
                }
            }
            "cue" -> {
                if (active.value && sourceChoice.value != SubtitleSourceChoice.SCREEN_OCR && sourceChoice.value != SubtitleSourceChoice.WHISPER) {
                    activeSource.value = ActiveSubtitleSource.TEXT_SUBTITLES
                    scope.launch { speakCue(m.optDouble("start"), m.optDouble("end"), m.optString("text"), m.optString("lang")) }
                }
            }
            "capfail" -> {
                if (sourceChoice.value == SubtitleSourceChoice.WHISPER) {
                    warning.value = "इस साइट की आवाज़ नहीं पकड़ पाया: ${m.optString("message")}"
                }
            }
            "pcm" -> {
                val allowWhisper = sourceChoice.value == SubtitleSourceChoice.WHISPER ||
                    (sourceChoice.value == SubtitleSourceChoice.AUTO && !hasWebCaptions && activeSource.value != ActiveSubtitleSource.SCREEN_OCR)
                if (active.value && asrReady && allowWhisper) {
                    activeSource.value = ActiveSubtitleSource.WHISPER
                    feedPcm(m.optDouble("t", 0.0), m.optString("data"))
                }
            }
            "blobfile" -> {
                val data = m.optString("data")
                val name = m.optString("name", "web-video.mp4")
                if (data.isNotBlank()) {
                    scope.launch {
                        runCatching { VideoLibrary.saveBlob(context, prefs, data, name) }
                            .onSuccess { f -> onBlobSaved(f.absolutePath, f.nameWithoutExtension) }
                            .onFailure { warning.value = "वीडियो सेव नहीं हुआ: ${it.message}" }
                    }
                }
            }
            "blobfail" -> warning.value = "यह वीडियो स्ट्रीमिंग फॉर्मैट में है, सीधा डाउनलोड संभव नहीं — लाइव डब इस्तेमाल करें।"
            "fullscreen" -> {
                val want = if (m.optBoolean("toggle", false)) !fullscreenState.value else m.optBoolean("enter", true)
                setFullScreenState(want)
            }
            "nativeFullscreenEnded" -> {
                engine.handleAudioRecovery()
            }
            "panel" -> when (m.optString("action")) {
                "toggle" -> if (active.value) stopLiveDub() else startLiveDub()
                "pick" -> pickVideo()
                "lang" -> DubLanguage.of(m.optString("lang")).let { changeTargetLanguage(it) }
                "speed" -> setUserPlaybackSpeed(m.optDouble("rate", 1.0).toFloat())
            }
        }
    }

    private suspend fun speakCue(start: Double, end: Double, raw: String, lang0: String) = cueMutex.withLock {
        val cleaned = SubtitleTextCleaner.cleanSRTorVTT(raw) ?: return@withLock
        if (cleaned.isTagOnly) {
            engine.append(listOf(DubLine(nextId++, start, end, cleaned.displayText, cleaned.displayText, speakable = false)))
            return@withLock
        }
        val src = lang0.ifBlank { capLang ?: LangUtil.inferFromText(cleaned.speechText, "en") }
        sourceLanguage.value = src
        if (!capPrepared) {
            capPrepared = true
            capTranslate = !LangUtil.same(src, target.code) && translate.prepare(src, target) { status.value = it }
            status.value = ""
        }
        var out = if (capTranslate) translate.translate(listOf(cleaned.speechText)).firstOrNull() ?: cleaned.speechText else cleaned.speechText
        if (target == DubLanguage.HI && prefs.hinglish) {
            out = Hinglish.convert(out, if (LangUtil.same(src, "en")) cleaned.speechText else null)
        }
        engine.append(listOf(DubLine(nextId++, start, end, cleaned.displayText, out, speakable = true)))
    }

    private fun feedPcm(tEnd: Double, b64: String) {
        val bytes = runCatching { android.util.Base64.decode(b64, android.util.Base64.DEFAULT) }.getOrNull() ?: return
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
        while (!v.empty()) {
            val seg = v.front(); v.pop()
            val start = baseTime + seg.start / 16000.0
            pcmQueue.trySend(Triple(start, start + seg.samples.size / 16000.0, seg.samples))
        }
    }

    private suspend fun whisperWorker() {
        for ((start, end, samples) in pcmQueue) {
            if (!active.value) continue
            runCatching {
                var (text, l) = Asr.transcribe(context, prefs.model, samples, whisperPivot)
                if (text.isBlank()) return@runCatching
                if (whisperLang == null) {
                    whisperLang = l.ifBlank { LangUtil.inferFromText(text, "en") }
                    sourceLanguage.value = whisperLang
                    if (!LangUtil.same(whisperLang, target.code)) {
                        whisperTranslate = translate.prepare(whisperLang!!, target) { status.value = it }
                        if (!whisperTranslate) {
                            whisperPivot = true
                            whisperTranslate = target != DubLanguage.EN && translate.prepare("en", target) { status.value = it }
                            text = Asr.transcribe(context, prefs.model, samples, true).first
                        }
                    }
                    status.value = "लाइव डब चल रहा है (${LangUtil.displayName(whisperLang!!)} → ${target.hindiName})"
                }
                var out = if (whisperTranslate) translate.translate(listOf(text)).first() else text
                if (target == DubLanguage.HI && prefs.hinglish) {
                    out = Hinglish.convert(out, if (whisperPivot || LangUtil.same(whisperLang, "en")) text else null)
                }
                val pitch = if (prefs.voiceMode == VoiceMode.PER_CHAR) AudioDecode.medianPitch(samples, 0, samples.size) else null
                engine.append(listOf(DubLine(nextId++, start, end, text, out, pitch = pitch)))
            }
        }
    }

    override fun close() {
        stopLiveDub()
        pcmQueue.close()
        runCatching { vad?.release() }
        vad = null
        translate.close()
        web?.destroy()
        web = null
        super.close()
    }
}
