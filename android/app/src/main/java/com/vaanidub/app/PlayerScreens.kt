package com.vaanidub.app

import android.app.Activity
import android.content.pm.ActivityInfo
import android.net.Uri
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.ui.PlayerView
import java.util.Locale

/**
 * Local universal video player screen (Media3 ExoPlayer):
 * - Portrait: Video + custom controls + source selector + track picker + hint pill + DubStrip + lines list
 * - Fullscreen: Immersive mode + landscape option + captions + draggable Fullscreen Assistant Orb (ALL functions)
 */
@Composable
fun LocalPlayerScreen(
    prefs: Prefs,
    source: String,
    title: String,
    onBack: () -> Unit,
    onQuickOpenFile: () -> Unit,
    onQuickMyVideos: () -> Unit,
    onQuickWeb: () -> Unit,
    onQuickHome: () -> Unit,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val resolvedTitle = remember(source, title) { title.ifBlank { VideoLibrary.displayNameFor(context, source) } }
    val session = remember(source) { LocalDubSession(context, prefs, source, resolvedTitle) }

    var fullscreen by remember { mutableStateOf(false) }
    var orbPanelOpen by remember { mutableStateOf(false) }
    var showSourceMenu by remember { mutableStateOf(false) }
    var showTrackMenu by remember { mutableStateOf(false) }
    var showAudioMenu by remember { mutableStateOf(false) }
    var showSpeedMenu by remember { mutableStateOf(false) }

    KeepScreenOn()
    ImmersiveMode(fullscreen)

    DisposableEffect(session) {
        session.start()
        onDispose {
            (context as? Activity)?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            session.close()
        }
    }

    // Pause cleanly on background so audio never plays behind the user's back
    DisposableEffect(lifecycleOwner, session) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                session.pauseForBackground()
            }
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    // Keep orientation synced with fullscreen toggle
    LaunchedEffect(fullscreen) {
        val act = context as? Activity ?: return@LaunchedEffect
        act.requestedOrientation = if (fullscreen) ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        else ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        session.engine.handleAudioRecovery()
    }

    BackHandler(enabled = fullscreen || orbPanelOpen) {
        if (orbPanelOpen) orbPanelOpen = false
        else if (fullscreen) fullscreen = false
    }

    val status by session.status.collectAsState()
    val warning by session.warning.collectAsState()
    val done by session.finished.collectAsState()
    val until by session.processedUntil.collectAsState()
    val dur by session.durationSec.collectAsState()
    val pos by session.positionSec.collectAsState()
    val playing by session.isPlaying.collectAsState()
    val lang by session.sourceLanguage.collectAsState()
    val lines by session.engine.lines.collectAsState()
    val cur by session.engine.current.collectAsState()
    val dubEnabled by session.dubEnabled.collectAsState()
    val waitingForDub by session.waitingForDub.collectAsState()
    val sourceChoice by session.sourceChoice.collectAsState()
    val activeSource by session.activeSource.collectAsState()
    val tracks by session.availableTracks.collectAsState()
    val selectedTrackId by session.selectedTrackId.collectAsState()
    val audioTracks by session.audioTracks.collectAsState()
    val showHint by session.showScreenHint.collectAsState()
    val userSpeed by session.userSpeed.collectAsState()

    // React to external settings changes
    LaunchedEffect(prefs.origVolume, prefs.autoSlow, prefs.dubOffset, prefs.voiceMode, prefs.voiceVersion, prefs.target) {
        session.syncEngineFromPrefs()
    }

    Box(Modifier.fillMaxSize().background(if (fullscreen) Color.Black else VdColors.Deep)) {
        Column(Modifier.fillMaxSize()) {
            if (!fullscreen) {
                VdTopBar(resolvedTitle, onBack) {
                    IconButton(onClick = { session.restartFromBeginning() }) {
                        Icon(Icons.Filled.Replay, "शुरू से चलाएँ", tint = Color.White)
                    }
                    IconButton(onClick = { fullscreen = true }) {
                        Icon(Icons.Filled.Fullscreen, "फुलस्क्रीन", tint = VdColors.Accent)
                    }
                }
            }

            // Video surface container (height capped so landscape non-fullscreen keeps controls visible)
            Box(
                modifier = if (fullscreen) Modifier.fillMaxSize().background(Color.Black)
                else Modifier.fillMaxWidth().heightIn(max = 260.dp).aspectRatio(16f / 9f).background(Color.Black),
            ) {
                AndroidView(
                    factory = { c ->
                        PlayerView(c).apply {
                            player = session.player
                            useController = true
                            setShowSubtitleButton(false)
                        }
                    },
                    update = { pv -> if (pv.player !== session.player) pv.player = session.player },
                    modifier = Modifier.fillMaxSize(),
                )

                // Top-left status pill & optional lag pill
                Column(
                    Modifier.align(Alignment.TopStart).padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    DubStatusPill(session.engine, dubEnabled, waitingForDub, prefs.target)
                    if (prefs.showDubLag) DubLagOverlay(session.engine)
                }

                // Top-right fullscreen exit & source badge
                Row(
                    Modifier.align(Alignment.TopEnd).padding(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    SourceBadge(activeSource)
                    if (fullscreen) {
                        IconButton(
                            onClick = { fullscreen = false },
                            modifier = Modifier.size(34.dp).background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(50)),
                        ) {
                            Icon(Icons.Filled.FullscreenExit, "छोटा करें", tint = Color.White, modifier = Modifier.size(20.dp))
                        }
                    }
                }

                // Hint pill ("स्क्रीन पर भी सबटाइटल मिले — बदलें?") when both 1 & 2 exist
                if (showHint) {
                    ScreenSubtitlesHintPill(
                        onSwitch = { session.selectSource(SubtitleSourceChoice.SCREEN_OCR) },
                        onDismiss = { session.dismissScreenHint() },
                        modifier = Modifier.align(Alignment.TopCenter).padding(top = 46.dp, start = 12.dp, end = 12.dp),
                    )
                }

                // On-video Caption overlay (अनुवाद / मूल / दोनों / बंद)
                CaptionOverlay(
                    line = cur,
                    mode = prefs.captionMode,
                    style = prefs.captionStyle,
                    dubEnabled = dubEnabled,
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .padding(horizontal = 16.dp, vertical = if (fullscreen) 44.dp else 32.dp),
                )

                // Fullscreen Assistant Orb = ALL functions
                if (fullscreen) {
                    FullscreenAssistantOrb(
                        prefs = prefs,
                        dubEnabled = dubEnabled,
                        sourceChoice = sourceChoice,
                        activeSource = activeSource,
                        availableTracks = tracks,
                        selectedTrackId = selectedTrackId,
                        audioTracks = audioTracks,
                        supportsWhisper = true,
                        showScreenHint = showHint,
                        statusText = status,
                        userSpeed = userSpeed,
                        onToggleDub = { session.toggleDub(it) },
                        onSelectSource = { session.selectSource(it) },
                        onSelectTrack = { session.selectTrack(it) },
                        onSelectAudioTrack = { session.selectAudioTrack(it) },
                        onSelectOcrLanguage = { session.selectOcrLanguage(it) },
                        onSelectDubLanguage = { session.changeTargetLanguage(it) },
                        onSelectVoice = { prefs.setVoiceId(prefs.target, it); session.syncEngineFromPrefs() },
                        onSelectCaptionMode = { prefs.changeCaptionMode(it) },
                        onChangeOrigVolume = { prefs.changeOrigVolume(it); session.syncEngineFromPrefs() },
                        onChangeDubOffset = { prefs.changeDubOffset(it); session.syncEngineFromPrefs() },
                        onChangeSpeed = { session.setUserPlaybackSpeed(it) },
                        onDismissScreenHint = { session.dismissScreenHint() },
                        onQuickOpenFile = onQuickOpenFile,
                        onQuickMyVideos = onQuickMyVideos,
                        onQuickDownload = null,
                        onQuickWeb = onQuickWeb,
                        onQuickHome = onQuickHome,
                        panelOpen = orbPanelOpen,
                        onPanelOpenChange = { orbPanelOpen = it },
                    )
                }
            }

            if (!fullscreen) {
                // Processing progress bar
                if (!done && dur > 0) {
                    LinearProgressIndicator(
                        progress = { (until / dur).toFloat().coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth().height(3.dp),
                        color = VdColors.Accent,
                        trackColor = VdColors.Elevated,
                    )
                }

                // Player quick control bar: Source selector, Track picker, Audio track, Dub ON/OFF, Speed, Fullscreen
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(VdColors.Deep)
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // Dub ON/OFF chip
                    PlayerBarChip(
                        label = if (dubEnabled) "डब चालू" else "डब बंद",
                        icon = if (dubEnabled) Icons.Filled.GraphicEq else Icons.AutoMirrored.Filled.VolumeOff,
                        active = dubEnabled,
                        onClick = { session.toggleDub(!dubEnabled) },
                    )

                    // Source selector (Auto / App-YT subs / Screen OCR / Whisper)
                    Box {
                        PlayerBarChip(
                            label = "स्रोत: ${sourceChoice.shortTitle}",
                            icon = Icons.Filled.Subtitles,
                            active = sourceChoice != SubtitleSourceChoice.AUTO,
                            onClick = { showSourceMenu = true },
                        )
                        DropdownMenu(expanded = showSourceMenu, onDismissRequest = { showSourceMenu = false }, containerColor = VdColors.CardBg) {
                            SubtitleSourceChoice.entries.forEach { opt ->
                                DropdownMenuItem(
                                    text = {
                                        Row(verticalAlignment = Alignment.CenterVertically) {
                                            Text(opt.title, color = if (opt == sourceChoice) VdColors.Accent else Color.White, modifier = Modifier.weight(1f))
                                            if (opt == sourceChoice) Icon(Icons.Filled.Check, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                                        }
                                    },
                                    onClick = { showSourceMenu = false; session.selectSource(opt) },
                                )
                            }
                        }
                    }

                    // Track picker (if tracks available)
                    if (tracks.isNotEmpty()) {
                        Box {
                            PlayerBarChip(
                                label = "ट्रैक (${tracks.size})",
                                icon = Icons.Filled.ClosedCaption,
                                active = selectedTrackId != null,
                                onClick = { showTrackMenu = true },
                            )
                            DropdownMenu(expanded = showTrackMenu, onDismissRequest = { showTrackMenu = false }, containerColor = VdColors.CardBg) {
                                tracks.forEach { tr ->
                                    DropdownMenuItem(
                                        text = {
                                            Row(verticalAlignment = Alignment.CenterVertically) {
                                                Text(tr.title, color = if (tr.id == selectedTrackId) VdColors.Accent else Color.White, modifier = Modifier.weight(1f))
                                                if (tr.id == selectedTrackId) Icon(Icons.Filled.Check, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                                            }
                                        },
                                        onClick = { showTrackMenu = false; session.selectTrack(tr.id) },
                                    )
                                }
                            }
                        }
                    }

                    // Audio tracks (MKV multi-audio)
                    if (audioTracks.size > 1) {
                        Box {
                            PlayerBarChip(
                                label = "ऑडियो (${audioTracks.size})",
                                icon = Icons.Filled.Audiotrack,
                                active = false,
                                onClick = { showAudioMenu = true },
                            )
                            DropdownMenu(expanded = showAudioMenu, onDismissRequest = { showAudioMenu = false }, containerColor = VdColors.CardBg) {
                                audioTracks.forEach { a ->
                                    DropdownMenuItem(
                                        text = {
                                            Row(verticalAlignment = Alignment.CenterVertically) {
                                                Text(a.title, color = if (a.selected) VdColors.Accent else Color.White, modifier = Modifier.weight(1f))
                                                if (a.selected) Icon(Icons.Filled.Check, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                                            }
                                        },
                                        onClick = { showAudioMenu = false; session.selectAudioTrack(a) },
                                    )
                                }
                            }
                        }
                    }

                    // Speed picker
                    Box {
                        PlayerBarChip(
                            label = "${String.format(Locale.US, "%.2g", userSpeed)}×",
                            icon = Icons.Filled.Speed,
                            active = userSpeed != 1f,
                            onClick = { showSpeedMenu = true },
                        )
                        DropdownMenu(expanded = showSpeedMenu, onDismissRequest = { showSpeedMenu = false }, containerColor = VdColors.CardBg) {
                            listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 1.75f, 2.0f).forEach { sp ->
                                DropdownMenuItem(
                                    text = { Text("${String.format(Locale.US, "%.2g", sp)}×", color = if (sp == userSpeed) VdColors.Accent else Color.White) },
                                    onClick = { showSpeedMenu = false; session.setUserPlaybackSpeed(sp) },
                                )
                            }
                        }
                    }

                    // Caption mode quick cycle
                    PlayerBarChip(
                        label = "कैप्शन: ${prefs.captionMode.title}",
                        icon = Icons.Filled.TextFields,
                        active = prefs.captionMode != CaptionDisplayMode.OFF,
                        onClick = {
                            val entries = CaptionDisplayMode.entries
                            val next = entries[(entries.indexOf(prefs.captionMode) + 1) % entries.size]
                            prefs.changeCaptionMode(next)
                        },
                    )

                    // Play/Pause + ±10s quick buttons
                    PlayerBarChip(label = "-10s", icon = Icons.Filled.Replay10, active = false) { session.seekBy(-10.0) }
                    PlayerBarChip(label = if (playing) "रोकें" else "चलाएँ", icon = if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, active = false) {
                        session.playPauseToggle()
                    }
                    PlayerBarChip(label = "+10s", icon = Icons.Filled.Forward10, active = false) { session.seekBy(10.0) }
                }

                DubStrip(session.engine, status, warning, prefs.captionMode, activeSource)

                // Language & quick dub target row
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        listOfNotNull(
                            lang?.let { "वीडियो: ${LangUtil.displayName(it)}" },
                            if (dur > 0) "${SystemInfo.formatClock(pos)} / ${SystemInfo.formatClock(dur)}" else null,
                        ).joinToString(" · "),
                        color = VdColors.TextSecondary,
                        fontSize = 11.5.sp,
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    DubLanguage.entries.forEach { l ->
                        val sel = prefs.target == l
                        Text(
                            l.hindiName,
                            color = if (sel) VdColors.Accent else Color.White.copy(alpha = 0.72f),
                            fontWeight = if (sel) FontWeight.Bold else FontWeight.Normal,
                            fontSize = 12.sp,
                            modifier = Modifier.clickable { session.changeTargetLanguage(l) }.padding(horizontal = 3.dp, vertical = 2.dp),
                        )
                    }
                }

                // Transcript / Dub lines list (tap any line to seek!)
                LazyColumn(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 14.dp)) {
                    items(lines, key = { it.id }) { l ->
                        val isCur = cur?.id == l.id
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (isCur) VdColors.Accent.copy(alpha = 0.14f) else Color.Transparent)
                                .clickable { session.seekTo(l.start) }
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                        ) {
                            Text(SystemInfo.formatClock(l.start), color = VdColors.TextSecondary, fontSize = 11.sp)
                            Text(
                                l.text,
                                color = if (isCur) VdColors.Accent else Color.White,
                                fontWeight = if (isCur) FontWeight.Bold else FontWeight.Normal,
                                fontStyle = if (l.speakable) FontStyle.Normal else FontStyle.Italic,
                                fontSize = 14.sp,
                            )
                            if (prefs.captionMode == CaptionDisplayMode.BOTH && l.source.isNotBlank() && l.source != l.text) {
                                Text(l.source, color = VdColors.TextSecondary, fontSize = 12.sp)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlayerBarChip(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    active: Boolean,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .clip(RoundedCornerShape(50))
            .background(if (active) VdColors.Accent.copy(alpha = 0.22f) else VdColors.CardBg)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Icon(icon, null, tint = if (active) VdColors.Accent else Color.White.copy(alpha = 0.85f), modifier = Modifier.size(14.dp))
        Text(label, color = if (active) VdColors.Accent else Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium, maxLines = 1)
    }
}

/** YouTube dub screen with CC + on-screen OCR fallback + player bar + fullscreen orb + custom view routing. */
@Composable
fun YouTubeScreen(
    prefs: Prefs,
    videoId: String,
    onBack: () -> Unit,
    onQuickOpenFile: () -> Unit,
    onQuickMyVideos: () -> Unit,
    onQuickWeb: () -> Unit,
    onQuickHome: () -> Unit,
    onDownloadYouTube: (String) -> Unit = {},
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val session = remember(videoId) { YouTubeDubSession(context, prefs, videoId) }
    val fullscreen by session.fullscreenState.collectAsState()
    val customFsView by session.customFullscreenView.collectAsState()
    val curVideoId by session.currentVideoId.collectAsState()
    var orbOpen by remember { mutableStateOf(false) }
    var fsControls by remember { mutableStateOf(true) }
    var showSourceMenu by remember { mutableStateOf(false) }
    var showTrackMenu by remember { mutableStateOf(false) }

    KeepScreenOn()
    ImmersiveMode(fullscreen)

    DisposableEffect(session) {
        onDispose {
            (context as? Activity)?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            session.close()
        }
    }

    DisposableEffect(lifecycleOwner, session) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) session.pauseForBackground()
            else if (event == Lifecycle.Event.ON_START) session.resumeFromBackground()
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    LaunchedEffect(fullscreen) {
        if (fullscreen) fsControls = true
        val act = context as? Activity ?: return@LaunchedEffect
        act.requestedOrientation = if (fullscreen) ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        else ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
    }

    BackHandler(enabled = orbOpen || fullscreen || session.canGoBack()) {
        when {
            orbOpen -> orbOpen = false
            fullscreen -> session.setFullScreenState(false)
            session.canGoBack() -> session.goBack()
        }
    }

    val status by session.status.collectAsState()
    val warning by session.warning.collectAsState()
    val noCap by session.noCaptions.collectAsState()
    val dubEnabled by session.dubEnabled.collectAsState()
    val sourceChoice by session.sourceChoice.collectAsState()
    val activeSource by session.activeSource.collectAsState()
    val tracks by session.availableTracks.collectAsState()
    val selectedTrackId by session.selectedTrackId.collectAsState()
    val showHint by session.showScreenHint.collectAsState()
    val userSpeed by session.userSpeed.collectAsState()
    val cur by session.engine.current.collectAsState()

    LaunchedEffect(prefs.origVolume, prefs.autoSlow, prefs.dubOffset, prefs.voiceMode, prefs.voiceVersion, prefs.target) {
        session.syncEngineFromPrefs()
    }

    Box(Modifier.fillMaxSize().background(if (fullscreen) Color.Black else VdColors.Deep)) {
        Column(Modifier.fillMaxSize()) {
            if (!fullscreen) {
                VdTopBar("YouTube · ${prefs.target.hindiName}", onBack) {
                    IconButton(onClick = { onDownloadYouTube(curVideoId) }) {
                        Icon(Icons.Filled.Download, "डाउनलोड", tint = VdColors.Accent)
                    }
                    IconButton(onClick = { session.setFullScreenState(true) }) {
                        Icon(Icons.Filled.Fullscreen, "फुलस्क्रीन", tint = VdColors.Accent)
                    }
                }
            }

            Box(Modifier.weight(1f).fillMaxWidth()) {
                AndroidView(factory = { session.makeWebView() }, modifier = Modifier.fillMaxSize())

                // If WebView invokes onShowCustomView, render it inside our fullscreen box UNDER captions & orb!
                customFsView?.let { fsView ->
                    AndroidView(
                        factory = { ctx ->
                            FrameLayout(ctx).apply {
                                setBackgroundColor(android.graphics.Color.BLACK)
                                (fsView.parent as? ViewGroup)?.removeView(fsView)
                                addView(
                                    fsView,
                                    FrameLayout.LayoutParams(
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                    ),
                                )
                            }
                        },
                        update = { container ->
                            if (fsView.parent !== container) {
                                (fsView.parent as? ViewGroup)?.removeView(fsView)
                                container.removeAllViews()
                                container.addView(
                                    fsView,
                                    FrameLayout.LayoutParams(
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                    ),
                                )
                            }
                        },
                        modifier = Modifier.fillMaxSize(),
                    )
                }

                if (showHint) {
                    ScreenSubtitlesHintPill(
                        onSwitch = { session.selectSource(SubtitleSourceChoice.SCREEN_OCR) },
                        onDismiss = { session.dismissScreenHint() },
                        modifier = Modifier.align(Alignment.TopCenter).padding(top = 12.dp),
                    )
                }

                CaptionOverlay(
                    line = cur,
                    mode = prefs.captionMode,
                    style = prefs.captionStyle,
                    dubEnabled = dubEnabled,
                    modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 16.dp, vertical = if (fullscreen && fsControls) 96.dp else 18.dp),
                )

                if (fullscreen) {
                    // YouTube-style controls (play/pause, ±10 s, seek bar, time, captions, settings, exit)
                    FullscreenTransportControls(
                        session = session,
                        prefs = prefs,
                        visible = fsControls,
                        onVisibleChange = { fsControls = it },
                        orbOpen = orbOpen,
                        onExitFullScreen = { session.setFullScreenState(false) },
                        supportsQuality = true,
                    )
                    FullscreenAssistantOrb(
                        prefs = prefs,
                        dubEnabled = dubEnabled,
                        sourceChoice = sourceChoice,
                        activeSource = activeSource,
                        availableTracks = tracks,
                        selectedTrackId = selectedTrackId,
                        supportsWhisper = false,
                        showScreenHint = showHint,
                        statusText = status,
                        userSpeed = userSpeed,
                        onToggleDub = { session.toggleDub(it) },
                        onSelectSource = { session.selectSource(it) },
                        onSelectTrack = { session.selectTrack(it) },
                        onSelectOcrLanguage = { session.selectOcrLanguage(it) },
                        onSelectDubLanguage = { session.changeTargetLanguage(it) },
                        onSelectVoice = { prefs.setVoiceId(prefs.target, it); session.syncEngineFromPrefs() },
                        onSelectCaptionMode = { prefs.changeCaptionMode(it) },
                        onChangeOrigVolume = { prefs.changeOrigVolume(it); session.syncEngineFromPrefs() },
                        onChangeDubOffset = { prefs.changeDubOffset(it); session.syncEngineFromPrefs() },
                        onChangeSpeed = { session.setUserPlaybackSpeed(it) },
                        onDismissScreenHint = { session.dismissScreenHint() },
                        onQuickOpenFile = onQuickOpenFile,
                        onQuickMyVideos = onQuickMyVideos,
                        onQuickDownload = {
                            session.setFullScreenState(false)
                            onDownloadYouTube(curVideoId)
                        },
                        onQuickWeb = onQuickWeb,
                        onQuickHome = onQuickHome,
                        panelOpen = orbOpen,
                        onPanelOpenChange = { orbOpen = it },
                    )
                }
            }

            if (!fullscreen) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(VdColors.Deep)
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    PlayerBarChip(
                        label = if (dubEnabled) "डब चालू" else "डब बंद",
                        icon = if (dubEnabled) Icons.Filled.GraphicEq else Icons.AutoMirrored.Filled.VolumeOff,
                        active = dubEnabled,
                        onClick = { session.toggleDub(!dubEnabled) },
                    )
                    Box {
                        PlayerBarChip("स्रोत: ${sourceChoice.shortTitle}", Icons.Filled.Subtitles, sourceChoice != SubtitleSourceChoice.AUTO) {
                            showSourceMenu = true
                        }
                        DropdownMenu(expanded = showSourceMenu, onDismissRequest = { showSourceMenu = false }, containerColor = VdColors.CardBg) {
                            listOf(SubtitleSourceChoice.AUTO, SubtitleSourceChoice.TEXT_SUBTITLES, SubtitleSourceChoice.SCREEN_OCR).forEach { opt ->
                                DropdownMenuItem(
                                    text = { Text(opt.title, color = if (opt == sourceChoice) VdColors.Accent else Color.White) },
                                    onClick = { showSourceMenu = false; session.selectSource(opt) },
                                )
                            }
                        }
                    }
                    if (tracks.isNotEmpty()) {
                        Box {
                            PlayerBarChip("ट्रैक (${tracks.size})", Icons.Filled.ClosedCaption, selectedTrackId != null) {
                                showTrackMenu = true
                            }
                            DropdownMenu(expanded = showTrackMenu, onDismissRequest = { showTrackMenu = false }, containerColor = VdColors.CardBg) {
                                tracks.forEach { tr ->
                                    DropdownMenuItem(
                                        text = { Text(tr.title, color = if (tr.id == selectedTrackId) VdColors.Accent else Color.White) },
                                        onClick = { showTrackMenu = false; session.selectTrack(tr.id) },
                                    )
                                }
                            }
                        }
                    }
                    PlayerBarChip("कैप्शन: ${prefs.captionMode.title}", Icons.Filled.TextFields, prefs.captionMode != CaptionDisplayMode.OFF) {
                        val all = CaptionDisplayMode.entries
                        prefs.changeCaptionMode(all[(all.indexOf(prefs.captionMode) + 1) % all.size])
                    }
                }
                DubStrip(
                    engine = session.engine,
                    status = status,
                    warning = warning,
                    captionMode = prefs.captionMode,
                    activeSource = activeSource,
                    note = if (noCap) "इस वीडियो में CC सबटाइटल नहीं हैं — 'स्रोत → स्क्रीन पर लिखे सबटाइटल' चुनें या डाउनलोड करके फाइल से चलाएँ।" else null,
                )
            }
        }
    }
}

/** Web browser with live dub (captions > WebView OCR > Whisper), video detection, download, and fullscreen orb. */
@Composable
fun WebBrowserScreen(
    prefs: Prefs,
    startUrl: String,
    showBackButton: Boolean,
    onBack: () -> Unit,
    onGoRoute: (Route) -> Unit,
    onChooseYouTube: (String) -> Unit = {},
    onQuickOpenFile: () -> Unit,
    onQuickMyVideos: () -> Unit,
    onQuickHome: () -> Unit,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val session = remember(startUrl) {
        WebDubSession(
            context = context,
            prefs = prefs,
            startUrl = startUrl,
            onNavigateYouTube = { id -> onGoRoute(Route.YouTube(id)) },
            onBlobSaved = { path, title -> onGoRoute(Route.Local(path, title)) },
        )
    }
    val fullscreen by session.fullscreenState.collectAsState()
    val customFsView by session.customFullscreenView.collectAsState()
    var orbOpen by remember { mutableStateOf(false) }
    var fsControls by remember { mutableStateOf(true) }
    var showSourceMenu by remember { mutableStateOf(false) }
    val currentUrl by session.currentUrl.collectAsState()
    var addressText by remember(currentUrl) { mutableStateOf(currentUrl) }

    KeepScreenOn()
    ImmersiveMode(fullscreen)

    DisposableEffect(session) {
        onDispose {
            (context as? Activity)?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            session.close()
        }
    }

    DisposableEffect(lifecycleOwner, session) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) session.pauseForBackground()
            else if (event == Lifecycle.Event.ON_START) session.resumeFromBackground()
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    LaunchedEffect(fullscreen) {
        if (fullscreen) fsControls = true
        val act = context as? Activity ?: return@LaunchedEffect
        act.requestedOrientation = if (fullscreen) ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        else ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
    }

    // Properly handle WebView back button before popping route!
    val canGoBack by session.canGoBackState.collectAsState()
    BackHandler(enabled = orbOpen || fullscreen || canGoBack || session.canGoBack()) {
        when {
            orbOpen -> orbOpen = false
            fullscreen -> session.setFullScreenState(false)
            session.canGoBack() -> session.goBack()
        }
    }

    val active by session.active.collectAsState()
    val status by session.status.collectAsState()
    val warning by session.warning.collectAsState()
    val videos by session.detectedVideos.collectAsState()
    val onlyStreams by session.onlyStreams.collectAsState()
    val picked by session.picked.collectAsState()
    val vcount by session.videoCount.collectAsState()
    val sourceChoice by session.sourceChoice.collectAsState()
    val activeSource by session.activeSource.collectAsState()
    val tracks by session.availableTracks.collectAsState()
    val selectedTrackId by session.selectedTrackId.collectAsState()
    val showHint by session.showScreenHint.collectAsState()
    val userSpeed by session.userSpeed.collectAsState()
    val cur by session.engine.current.collectAsState()

    LaunchedEffect(prefs.origVolume, prefs.autoSlow, prefs.dubOffset, prefs.voiceMode, prefs.voiceVersion, prefs.target) {
        session.syncEngineFromPrefs()
    }

    Box(Modifier.fillMaxSize().background(VdColors.Deep)) {
        Column(Modifier.fillMaxSize()) {
            if (!fullscreen) {
                // Address bar + browser nav
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(VdColors.Deep)
                        .statusBarsPadding()
                        .padding(horizontal = 6.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    if (showBackButton) {
                        IconButton(onClick = { if (session.canGoBack()) session.goBack() else onBack() }, modifier = Modifier.size(36.dp)) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, "वापस", tint = Color.White)
                        }
                    } else if (canGoBack) {
                        IconButton(onClick = { session.goBack() }, modifier = Modifier.size(36.dp)) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, "पीछे", tint = Color.White)
                        }
                    }
                    OutlinedTextField(
                        value = addressText,
                        onValueChange = { addressText = it },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                        textStyle = LocalTextStyle.current.copy(fontSize = 13.sp, color = Color.White),
                        placeholder = { Text("वेबसाइट या लिंक लिखें", fontSize = 13.sp) },
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = {
                            LinkRouter.normalize(addressText)?.let { normalized ->
                                val ytId = LinkRouter.youtubeId(normalized)
                                if (ytId != null) {
                                    onChooseYouTube(ytId)
                                } else {
                                    session.loadUrl(normalized)
                                }
                            }
                        }),
                    )
                    IconButton(onClick = { session.reload() }, modifier = Modifier.size(36.dp)) {
                        Icon(Icons.Filled.Refresh, "रीलोड", tint = Color.White)
                    }
                    IconButton(onClick = { session.setFullScreenState(true) }, modifier = Modifier.size(36.dp)) {
                        Icon(Icons.Filled.Fullscreen, "फुलस्क्रीन", tint = VdColors.Accent)
                    }
                }
            }

            Box(Modifier.weight(1f).fillMaxWidth()) {
                AndroidView(factory = { session.makeWebView() }, modifier = Modifier.fillMaxSize())

                customFsView?.let { fsView ->
                    AndroidView(
                        factory = { ctx ->
                            FrameLayout(ctx).apply {
                                setBackgroundColor(android.graphics.Color.BLACK)
                                (fsView.parent as? ViewGroup)?.removeView(fsView)
                                addView(
                                    fsView,
                                    FrameLayout.LayoutParams(
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                    ),
                                )
                            }
                        },
                        update = { container ->
                            if (fsView.parent !== container) {
                                (fsView.parent as? ViewGroup)?.removeView(fsView)
                                container.removeAllViews()
                                container.addView(
                                    fsView,
                                    FrameLayout.LayoutParams(
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                    ),
                                )
                            }
                        },
                        modifier = Modifier.fillMaxSize(),
                    )
                }

                if (showHint) {
                    ScreenSubtitlesHintPill(
                        onSwitch = { session.selectSource(SubtitleSourceChoice.SCREEN_OCR) },
                        onDismiss = { session.dismissScreenHint() },
                        modifier = Modifier.align(Alignment.TopCenter).padding(top = 12.dp),
                    )
                }

                if (active) {
                    CaptionOverlay(
                        line = cur,
                        mode = prefs.captionMode,
                        style = prefs.captionStyle,
                        dubEnabled = true,
                        modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 16.dp, vertical = if (fullscreen && fsControls) 96.dp else 18.dp),
                    )
                }

                if (fullscreen) {
                    // YouTube-style controls (play/pause, ±10 s, seek bar, time, captions, settings, exit)
                    FullscreenTransportControls(
                        session = session,
                        prefs = prefs,
                        visible = fsControls,
                        onVisibleChange = { fsControls = it },
                        orbOpen = orbOpen,
                        onExitFullScreen = { session.setFullScreenState(false) },
                        supportsQuality = false,
                    )
                    FullscreenAssistantOrb(
                        prefs = prefs,
                        dubEnabled = active,
                        sourceChoice = sourceChoice,
                        activeSource = activeSource,
                        availableTracks = tracks,
                        selectedTrackId = selectedTrackId,
                        supportsWhisper = true,
                        showScreenHint = showHint,
                        statusText = status,
                        userSpeed = userSpeed,
                        onToggleDub = { session.toggleDub(it) },
                        onSelectSource = { session.selectSource(it) },
                        onSelectTrack = { session.selectTrack(it) },
                        onSelectOcrLanguage = { session.selectOcrLanguage(it) },
                        onSelectDubLanguage = { session.changeTargetLanguage(it) },
                        onSelectVoice = { prefs.setVoiceId(prefs.target, it); session.syncEngineFromPrefs() },
                        onSelectCaptionMode = { prefs.changeCaptionMode(it) },
                        onChangeOrigVolume = { prefs.changeOrigVolume(it); session.syncEngineFromPrefs() },
                        onChangeDubOffset = { prefs.changeDubOffset(it); session.syncEngineFromPrefs() },
                        onChangeSpeed = { session.setUserPlaybackSpeed(it) },
                        onDismissScreenHint = { session.dismissScreenHint() },
                        onQuickOpenFile = onQuickOpenFile,
                        onQuickMyVideos = onQuickMyVideos,
                        onQuickDownload = if (videos.isNotEmpty()) { { onGoRoute(Route.Download(videos.first())) } } else null,
                        onQuickWeb = { session.setFullScreenState(false) },
                        onQuickHome = onQuickHome,
                        panelOpen = orbOpen,
                        onPanelOpenChange = { orbOpen = it },
                    )
                }
            }

            if (!fullscreen) {
                if (active) DubStrip(session.engine, status, warning, prefs.captionMode, activeSource)
                Column(
                    Modifier.fillMaxWidth().background(VdColors.Deep).padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (active) {
                            OutlinedButton(onClick = { session.stopLiveDub() }, modifier = Modifier.weight(1f)) {
                                Text("लाइव डब बंद करें")
                            }
                        } else {
                            Button(
                                onClick = { session.startLiveDub() },
                                colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                                modifier = Modifier.weight(1f),
                            ) {
                                Text("लाइव ${prefs.target.hindiName} डब शुरू करें", fontWeight = FontWeight.Bold)
                            }
                        }
                        Box {
                            PlayerBarChip("स्रोत: ${sourceChoice.shortTitle}", Icons.Filled.Subtitles, sourceChoice != SubtitleSourceChoice.AUTO) {
                                showSourceMenu = true
                            }
                            DropdownMenu(expanded = showSourceMenu, onDismissRequest = { showSourceMenu = false }, containerColor = VdColors.CardBg) {
                                SubtitleSourceChoice.entries.forEach { opt ->
                                    DropdownMenuItem(
                                        text = { Text(opt.title, color = if (opt == sourceChoice) VdColors.Accent else Color.White) },
                                        onClick = { showSourceMenu = false; session.selectSource(opt) },
                                    )
                                }
                            }
                        }
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                        if (videos.isNotEmpty()) {
                            OutlinedButton(onClick = { onGoRoute(Route.Download(videos.first())) }) {
                                Icon(Icons.Filled.Download, null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(5.dp))
                                Text("वीडियो डाउनलोड करें")
                            }
                        } else if (onlyStreams) {
                            OutlinedButton(onClick = { session.extractBlob() }) {
                                Icon(Icons.Filled.Download, null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(5.dp))
                                Text("वीडियो सेव करने की कोशिश करें")
                            }
                        }
                        if (vcount > 1 || onlyStreams) {
                            OutlinedButton(onClick = { session.pickVideo() }) {
                                Text(if (picked) "दूसरी वीडियो चुनें" else "वीडियो टैप करके चुनें")
                            }
                            if (picked) {
                                OutlinedButton(onClick = { session.clearPick() }) { Text("अपने-आप") }
                            }
                        }
                    }
                    if (!active && warning != null) {
                        Text("⚠ $warning", color = VdColors.Gold, fontSize = 12.sp)
                    }
                }
            }
        }
    }
}
