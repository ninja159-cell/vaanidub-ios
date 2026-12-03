package com.vaanidub.app

import android.app.Activity
import android.provider.Settings
import android.view.WindowManager
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/** Older names used across the screens, mapped onto the design tokens in Theme.kt. */
object VdColors {
    val Accent = VdTokens.Marigold
    val OnAccent = VdTokens.OnMarigold
    val Deep = VdTokens.Ink
    val CardBg = VdTokens.Surface
    val Elevated = VdTokens.SurfaceHigh
    val Border = VdTokens.Line
    val Gold = VdTokens.Coral
    val TextSecondary = VdTokens.TextSecondary
}

@Composable
fun KeepScreenOn() {
    val context = LocalContext.current
    DisposableEffect(Unit) {
        val window = (context as? Activity)?.window
        window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose { window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
    }
}

@Composable
fun ImmersiveMode(enabled: Boolean) {
    val context = LocalContext.current
    DisposableEffect(enabled) {
        val window = (context as? Activity)?.window
        if (window != null) {
            val ctrl = WindowCompat.getInsetsController(window, window.decorView)
            ctrl.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            if (enabled) ctrl.hide(WindowInsetsCompat.Type.systemBars())
            else ctrl.show(WindowInsetsCompat.Type.systemBars())
        }
        onDispose {
            val w = (context as? Activity)?.window
            if (w != null && enabled) {
                WindowCompat.getInsetsController(w, w.decorView).show(WindowInsetsCompat.Type.systemBars())
            }
        }
    }
}

@Composable
fun VdTopBar(
    title: String,
    onBack: () -> Unit,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        Modifier
            .fillMaxWidth()
            .background(VdColors.Deep)
            .statusBarsPadding()
            .padding(horizontal = 4.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(onClick = onBack) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "वापस", tint = Color.White)
        }
        Text(
            text = title,
            color = VdTokens.Text,
            style = MaterialTheme.typography.titleMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        actions()
    }
}

@Composable
fun SourceBadge(activeSource: ActiveSubtitleSource, modifier: Modifier = Modifier) {
    if (activeSource == ActiveSubtitleSource.NONE) return
    val icon = when (activeSource) {
        ActiveSubtitleSource.SCREEN_OCR -> Icons.Filled.CenterFocusWeak
        ActiveSubtitleSource.TEXT_SUBTITLES, ActiveSubtitleSource.YOUTUBE_CC -> Icons.Filled.Subtitles
        ActiveSubtitleSource.WHISPER -> Icons.Filled.GraphicEq
        ActiveSubtitleSource.NONE -> Icons.Filled.AutoAwesome
    }
    Row(
        modifier
            .background(Color.Black.copy(alpha = 0.68f), RoundedCornerShape(50))
            .border(0.8.dp, VdColors.Accent.copy(alpha = 0.4f), RoundedCornerShape(50))
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(icon, null, tint = VdColors.Accent, modifier = Modifier.size(12.dp))
        Text(activeSource.badgeText, color = Color.White.copy(alpha = 0.94f), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

@Composable
fun ScreenSubtitlesHintPill(
    onSwitch: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier
            .background(VdColors.CardBg.copy(alpha = 0.95f), RoundedCornerShape(50))
            .border(1.dp, VdColors.Accent.copy(alpha = 0.7f), RoundedCornerShape(50))
            .padding(start = 10.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.clickable(onClick = onSwitch).padding(vertical = 3.dp, horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(Icons.Filled.CenterFocusWeak, null, tint = VdColors.Accent, modifier = Modifier.size(14.dp))
            Text(
                "स्क्रीन पर भी सबटाइटल मिले — बदलें?",
                color = Color.White,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        IconButton(onClick = onDismiss, modifier = Modifier.size(28.dp)) {
            Icon(Icons.Filled.Close, "बंद करें", tint = Color.White.copy(alpha = 0.75f), modifier = Modifier.size(14.dp))
        }
    }
}

@Composable
fun DubStatusPill(
    engine: DubEngine,
    dubEnabled: Boolean,
    waitingForDub: Boolean,
    target: DubLanguage,
    modifier: Modifier = Modifier,
) {
    val speaking by engine.isSpeakingNow.collectAsState()
    Row(
        modifier
            .background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(50))
            .border(0.8.dp, if (dubEnabled) VdColors.Accent.copy(alpha = 0.45f) else Color.White.copy(alpha = 0.18f), RoundedCornerShape(50))
            .padding(horizontal = 9.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        when {
            !dubEnabled -> {
                Box(Modifier.size(7.dp).background(Color.White.copy(alpha = 0.4f), CircleShape))
                Text("डब बंद", color = Color.White.copy(alpha = 0.78f), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
            }
            waitingForDub -> {
                CircularProgressIndicator(Modifier.size(11.dp), strokeWidth = 1.6.dp, color = VdColors.Accent)
                Text("डब तैयार हो रहा है…", color = Color.White, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
            }
            else -> {
                LiveWaveform(active = speaking, modifier = Modifier.size(width = 14.dp, height = 11.dp))
                Text(
                    if (speaking) "${target.hindiName} डब · बोल रहा है" else "${target.hindiName} डब",
                    color = Color.White.copy(alpha = 0.94f),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

@Composable
fun DubLagOverlay(engine: DubEngine, modifier: Modifier = Modifier) {
    val avg by engine.avgLagSeconds.collectAsState()
    val last by engine.lastLagDeltaSeconds.collectAsState()
    val buf by engine.prefetchedReadyCount.collectAsState()
    val spoken by engine.spokenLineCount.collectAsState()
    Row(
        modifier
            .background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(50))
            .border(0.8.dp, VdColors.Accent.copy(alpha = 0.35f), RoundedCornerShape(50))
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Icon(Icons.Filled.Speed, null, tint = VdColors.Accent, modifier = Modifier.size(12.dp))
        val txt = if (spoken > 0) String.format(Locale.US, "लैग: %.2fs (%+.2fs) · बफ़र %d", avg, last, buf)
        else "लैग: — · बफ़र $buf"
        Text(txt, color = Color.White.copy(alpha = 0.92f), fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
fun CaptionOverlay(
    line: DubLine?,
    mode: CaptionDisplayMode,
    style: CaptionStyle,
    dubEnabled: Boolean,
    modifier: Modifier = Modifier,
) {
    if (mode == CaptionDisplayMode.OFF || !dubEnabled || line == null) return
    val primary = when (mode) {
        CaptionDisplayMode.OFF -> ""
        CaptionDisplayMode.TRANSLATED, CaptionDisplayMode.BOTH -> line.text
        CaptionDisplayMode.ORIGINAL -> line.source.ifBlank { line.text }
    }
    val secondary = if (mode == CaptionDisplayMode.BOTH && line.source.isNotBlank() && line.source != line.text) line.source else ""
    if (primary.isBlank() && secondary.isBlank()) return

    Column(
        modifier
            .background(Color.Black.copy(alpha = style.bgAlpha), RoundedCornerShape(10.dp))
            .padding(horizontal = 14.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        if (primary.isNotBlank()) {
            Text(
                text = primary,
                color = when {
                    !line.speakable -> Color.White.copy(alpha = 0.85f)
                    style.highContrast -> Color(0xFFFFEB3B)
                    else -> Color.White
                },
                fontSize = (if (line.speakable) style.primarySp else style.primarySp - 2f).sp,
                fontWeight = if (line.speakable) FontWeight.SemiBold else FontWeight.Medium,
                fontStyle = if (line.speakable) FontStyle.Normal else FontStyle.Italic,
                textAlign = TextAlign.Center,
            )
        }
        if (secondary.isNotBlank()) {
            Text(
                text = secondary,
                color = Color.White.copy(alpha = 0.78f),
                fontSize = style.secondarySp.sp,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
fun DubStrip(
    engine: DubEngine,
    status: String,
    warning: String?,
    captionMode: CaptionDisplayMode,
    activeSource: ActiveSubtitleSource,
    note: String? = null,
) {
    val cur by engine.current.collectAsState()
    val slowed by engine.slowed.collectAsState()
    Column(
        Modifier
            .fillMaxWidth()
            .background(VdColors.CardBg)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            when {
                cur != null && captionMode != CaptionDisplayMode.OFF -> {
                    val l = cur!!
                    val speakingNow by engine.isSpeakingNow.collectAsState()
                    if (l.speakable) {
                        LiveWaveform(active = speakingNow, modifier = Modifier.padding(top = 4.dp).size(width = 20.dp, height = 16.dp))
                    } else {
                        Icon(Icons.Filled.MusicNote, null, tint = Color.White.copy(alpha = 0.65f), modifier = Modifier.padding(top = 2.dp).size(18.dp))
                    }
                    androidx.compose.animation.AnimatedContent(
                        targetState = l,
                        transitionSpec = {
                            (androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(200)) +
                                androidx.compose.animation.slideInVertically(androidx.compose.animation.core.tween(220)) { it / 3 }) togetherWith
                                androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(120))
                        },
                        contentKey = { it.id },
                        modifier = Modifier.weight(1f),
                        label = "caption",
                    ) { l ->
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        val mainTxt = if (captionMode == CaptionDisplayMode.ORIGINAL) l.source.ifBlank { l.text } else l.text
                        Text(
                            mainTxt,
                            color = if (l.speakable) Color.White else Color.White.copy(alpha = 0.82f),
                            fontSize = 16.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            fontStyle = if (l.speakable) FontStyle.Normal else FontStyle.Italic,
                        )
                        if (captionMode == CaptionDisplayMode.BOTH && l.source.isNotBlank() && l.source != l.text) {
                            Text(l.source, color = VdColors.TextSecondary, fontSize = 12.5.sp)
                        }
                    }
                    }
                    if (slowed) {
                        Text(
                            "धीमा",
                            color = Color.Black,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier.background(VdColors.Gold, RoundedCornerShape(6.dp)).padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
                status.isNotBlank() -> {
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = VdColors.Accent)
                    Text(status, color = Color.White.copy(alpha = 0.9f), fontSize = 13.5.sp, modifier = Modifier.weight(1f))
                }
                else -> {
                    Text("डब तैयार — वीडियो चलाइए", color = VdColors.TextSecondary, fontSize = 13.5.sp, modifier = Modifier.weight(1f))
                }
            }
            if (activeSource != ActiveSubtitleSource.NONE) {
                SourceBadge(activeSource)
            }
        }
        warning?.let { Text("⚠ $it", color = VdColors.Gold, fontSize = 12.5.sp) }
        note?.let { Text(it, color = VdColors.TextSecondary, fontSize = 12.5.sp) }
    }
}

/**
 * Fullscreen Assistant Orb = ALL functions:
 * - Small draggable circle that docks to the left or right edge and never gets lost on rotation
 * - Opens a scrollable side panel with sticky header containing every dub, source, track, OCR,
 *   language, voice, caption, volume, offset, speed, and quick navigation action.
 */
@Composable
fun FullscreenAssistantOrb(
    prefs: Prefs,
    dubEnabled: Boolean,
    sourceChoice: SubtitleSourceChoice,
    activeSource: ActiveSubtitleSource,
    availableTracks: List<SubtitleTrackOption>,
    selectedTrackId: String?,
    audioTracks: List<AudioTrackOption> = emptyList(),
    supportsWhisper: Boolean = true,
    showScreenHint: Boolean,
    statusText: String,
    userSpeed: Float,
    onToggleDub: (Boolean) -> Unit,
    onSelectSource: (SubtitleSourceChoice) -> Unit,
    onSelectTrack: (String) -> Unit,
    onSelectAudioTrack: ((AudioTrackOption) -> Unit)? = null,
    onSelectOcrLanguage: (OCRLanguageOption) -> Unit,
    onSelectDubLanguage: (DubLanguage) -> Unit,
    onSelectVoice: (String) -> Unit,
    onSelectCaptionMode: (CaptionDisplayMode) -> Unit,
    onChangeOrigVolume: (Float) -> Unit,
    onChangeDubOffset: (Float) -> Unit,
    onChangeSpeed: (Float) -> Unit,
    onDismissScreenHint: () -> Unit,
    onQuickOpenFile: () -> Unit,
    onQuickMyVideos: () -> Unit,
    onQuickDownload: (() -> Unit)? = null,
    onQuickWeb: () -> Unit,
    onQuickHome: () -> Unit,
    panelOpen: Boolean,
    onPanelOpenChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    val animScope = rememberCoroutineScope()

    val reduceMotion = remember(context) {
        runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }

    // Load voice options off the main thread so opening the orb panel never triggers StrictMode disk reads
    val targetLang = prefs.target
    var voiceOptions by remember { mutableStateOf<List<Pair<String, String>>>(listOf("" to "अपने आप (सबसे अच्छी)")) }
    LaunchedEffect(targetLang, prefs.voiceVersion) {
        voiceOptions = withContext(Dispatchers.IO) {
            val packs = VoiceLibrary.choicePacks(context, targetLang)
            val sysVoices = SystemTts.voices(targetLang)
            buildList {
                add("" to "अपने आप (सबसे अच्छी)")
                packs.forEach { p -> VoiceLibrary.choiceSpeakers(p, targetLang).forEach { sp -> add(sp.id to sp.title) } }
                sysVoices.forEach { v -> add("sys:${v.name}" to SystemTts.label(v)) }
            }
        }
    }

    var dockedLeft by remember { mutableStateOf(false) }
    var verticalFrac by remember { mutableFloatStateOf(0.42f) }
    var isDragging by remember { mutableStateOf(false) }
    // Live finger position while dragging (updated synchronously, no coroutine per move = no stutter)
    var dragX by remember { mutableFloatStateOf(0f) }
    var dragY by remember { mutableFloatStateOf(0f) }
    val orbXAnim = remember { Animatable(0f) }
    val orbYAnim = remember { Animatable(0f) }
    var orbInitialized by remember { mutableStateOf(false) }

    BoxWithConstraints(modifier.fillMaxSize()) {
        val wPx = with(density) { maxWidth.toPx().coerceAtLeast(1f) }
        val hPx = with(density) { maxHeight.toPx().coerceAtLeast(1f) }
        val orbPx = with(density) { 52.dp.toPx() }
        val marginPx = with(density) { 14.dp.toPx() }
        val minY = marginPx * 2.5f
        val maxY = (hPx - orbPx - marginPx * 2.5f).coerceAtLeast(minY)
        val targetX = if (dockedLeft) marginPx else (wPx - orbPx - marginPx).coerceAtLeast(marginPx)
        val targetY = (hPx * verticalFrac - orbPx / 2f).coerceIn(minY, maxY)

        // Snap smoothly when screen size/orientation changes
        LaunchedEffect(wPx, hPx) {
            verticalFrac = verticalFrac.coerceIn(0.14f, 0.82f)
            val clampedX = if (dockedLeft) marginPx else (wPx - orbPx - marginPx).coerceAtLeast(marginPx)
            val clampedY = (hPx * verticalFrac - orbPx / 2f).coerceIn(minY, maxY)
            orbXAnim.snapTo(clampedX)
            orbYAnim.snapTo(clampedY)
            orbInitialized = true
        }

        // Scrim behind open panel
        AnimatedVisibility(
            visible = panelOpen,
            enter = fadeIn(animationSpec = tween(if (reduceMotion) 80 else 180)),
            exit = fadeOut(animationSpec = tween(if (reduceMotion) 80 else 160)),
        ) {
            Box(
                Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.42f))
                    .clickable {
                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        onPanelOpenChange(false)
                    }
            )
        }

        // Slide-out Panel with spring animation (response ~0.35s, damping 0.85)
        val panelWidth = minOf(344.dp, maxWidth - 20.dp)
        val panelMaxH = minOf(620.dp, maxHeight - 20.dp)
        Box(
            Modifier
                .fillMaxSize()
                .padding(10.dp),
            contentAlignment = if (dockedLeft) Alignment.CenterStart else Alignment.CenterEnd,
        ) {
            AnimatedVisibility(
                visible = panelOpen,
                enter = if (reduceMotion) fadeIn(tween(100)) else {
                    slideInHorizontally(
                        animationSpec = spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                        initialOffsetX = { full -> if (dockedLeft) -full else full },
                    ) + fadeIn(tween(180))
                },
                exit = if (reduceMotion) fadeOut(tween(100)) else {
                    slideOutHorizontally(
                        animationSpec = spring(dampingRatio = 0.88f, stiffness = Spring.StiffnessMedium),
                        targetOffsetX = { full -> if (dockedLeft) -full else full },
                    ) + fadeOut(tween(150))
                },
            ) {
                Surface(
                    modifier = Modifier.width(panelWidth).heightIn(max = panelMaxH),
                    shape = RoundedCornerShape(16.dp),
                    color = VdColors.CardBg.copy(alpha = 0.97f),
                    border = BorderStroke(1.dp, VdColors.Accent.copy(alpha = 0.5f)),
                    shadowElevation = 14.dp,
                ) {
                    Column(Modifier.fillMaxWidth()) {
                        // Sticky Header
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .background(VdColors.Deep)
                                .padding(horizontal = 12.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(Icons.Filled.AutoAwesome, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                            Text("VaaniDub", color = VdColors.Accent, fontWeight = FontWeight.Bold, fontSize = 14.sp)
                            SourceBadge(activeSource)
                            Spacer(Modifier.weight(1f))
                            IconButton(
                                onClick = {
                                    haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    onPanelOpenChange(false)
                                },
                                modifier = Modifier.size(44.dp),
                            ) {
                                Icon(Icons.Filled.Close, "बंद करें", tint = Color.White.copy(alpha = 0.85f), modifier = Modifier.size(20.dp))
                            }
                        }
                        HorizontalDivider(color = VdColors.Border)

                        // Scrollable Body with ALL functions
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .verticalScroll(rememberScrollState())
                                .padding(12.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            if (statusText.isNotBlank()) {
                                Text(
                                    statusText,
                                    color = Color.White.copy(alpha = 0.92f),
                                    fontSize = 12.sp,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .background(VdColors.Accent.copy(alpha = 0.16f), RoundedCornerShape(8.dp))
                                        .padding(horizontal = 10.dp, vertical = 6.dp),
                                )
                            }

                            if (showScreenHint) {
                                ScreenSubtitlesHintPill(
                                    onSwitch = { onSelectSource(SubtitleSourceChoice.SCREEN_OCR) },
                                    onDismiss = onDismissScreenHint,
                                )
                            }

                            // 1. Dub ON / OFF
                            OrbSection("डब नियंत्रण") {
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                                    OrbChip(if (dubEnabled) "डब चालू ✓" else "डब चालू करें", dubEnabled, Modifier.weight(1f)) { onToggleDub(true) }
                                    OrbChip(if (!dubEnabled) "डब बंद ✓" else "डब बंद करें", !dubEnabled, Modifier.weight(1f)) { onToggleDub(false) }
                                }
                            }

                            // 2. Subtitle Source + Track picker
                            OrbSection("सबटाइटल स्रोत") {
                                val choices = SubtitleSourceChoice.entries
                                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                        OrbChip(choices[0].title, sourceChoice == choices[0], Modifier.weight(1f)) { onSelectSource(choices[0]) }
                                        OrbChip(choices[1].title, sourceChoice == choices[1], Modifier.weight(1f)) { onSelectSource(choices[1]) }
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                        OrbChip(choices[2].title, sourceChoice == choices[2], Modifier.weight(1f)) { onSelectSource(choices[2]) }
                                        OrbChip(choices[3].title, sourceChoice == choices[3], Modifier.weight(1f), enabled = supportsWhisper) {
                                            onSelectSource(choices[3])
                                        }
                                    }
                                }
                                if (availableTracks.isNotEmpty()) {
                                    Spacer(Modifier.height(4.dp))
                                    OrbDropdownRow(
                                        label = "सबटाइटल ट्रैक",
                                        value = availableTracks.firstOrNull { it.id == selectedTrackId }?.title ?: availableTracks.first().title,
                                        options = availableTracks.map { it.id to it.title },
                                        selectedId = selectedTrackId,
                                        onSelect = onSelectTrack,
                                    )
                                }
                                if (audioTracks.size > 1 && onSelectAudioTrack != null) {
                                    Spacer(Modifier.height(4.dp))
                                    OrbDropdownRow(
                                        label = "वीडियो ऑडियो ट्रैक",
                                        value = audioTracks.firstOrNull { it.selected }?.title ?: audioTracks.first().title,
                                        options = audioTracks.map { it.id to it.title },
                                        selectedId = audioTracks.firstOrNull { it.selected }?.id,
                                        onSelect = { id -> audioTracks.firstOrNull { it.id == id }?.let(onSelectAudioTrack) },
                                    )
                                }
                            }

                            // 3. OCR Language
                            OrbSection("OCR भाषा (स्क्रीन टेक्स्ट)") {
                                OrbDropdownRow(
                                    label = "OCR भाषा",
                                    value = prefs.ocrLanguage.title,
                                    options = OCRLanguageOption.entries.map { it.id to it.title },
                                    selectedId = prefs.ocrLanguage.id,
                                    onSelect = { onSelectOcrLanguage(OCRLanguageOption.of(it)) },
                                )
                            }

                            // 4. Dub Language
                            OrbSection("डब की भाषा") {
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                    DubLanguage.entries.forEach { lang ->
                                        val lbl = if (lang == DubLanguage.EN) "EN" else lang.title
                                        OrbChip(lbl, prefs.target == lang, Modifier.weight(1f)) { onSelectDubLanguage(lang) }
                                    }
                                }
                            }

                            // 5. Voice picker (preloaded off-main)
                            OrbSection("आवाज़ (Voice)") {
                                val curVoice = prefs.voiceId(targetLang)
                                val curLabel = voiceOptions.firstOrNull { it.first == curVoice }?.second ?: "अपने आप (सबसे अच्छी)"
                                OrbDropdownRow(
                                    label = "आवाज़",
                                    value = curLabel,
                                    options = voiceOptions,
                                    selectedId = curVoice,
                                    onSelect = onSelectVoice,
                                )
                            }

                            // 6. Caption mode
                            OrbSection("कैप्शन मोड") {
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                    CaptionDisplayMode.entries.forEach { m ->
                                        OrbChip(m.title, prefs.captionMode == m, Modifier.weight(1f)) { onSelectCaptionMode(m) }
                                    }
                                }
                            }

                            // 7. Original Volume
                            OrbSection("मूल आवाज़: ${(prefs.origVolume * 100).roundToInt()}%") {
                                Slider(
                                    value = prefs.origVolume,
                                    onValueChange = onChangeOrigVolume,
                                    valueRange = 0f..1f,
                                    colors = SliderDefaults.colors(thumbColor = VdColors.Accent, activeTrackColor = VdColors.Accent),
                                )
                            }

                            // 8. Dub timing offset ±1 s
                            OrbSection("डब समय अंतर: ${String.format(Locale.US, "%+.1fs", prefs.dubOffset)}") {
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                    OrbChip("−0.1s", false, Modifier.weight(1f)) { onChangeDubOffset((prefs.dubOffset - 0.1f).coerceIn(-1f, 1f)) }
                                    OrbChip("0.0s", abs(prefs.dubOffset) < 0.01f, Modifier.weight(1f)) { onChangeDubOffset(0f) }
                                    OrbChip("+0.1s", false, Modifier.weight(1f)) { onChangeDubOffset((prefs.dubOffset + 0.1f).coerceIn(-1f, 1f)) }
                                }
                            }

                            // 9. Speed
                            OrbSection("स्पीड (${String.format(Locale.US, "%.2g×", userSpeed)})") {
                                Row(
                                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 1.75f, 2.0f).forEach { sp ->
                                        OrbChip("${String.format(Locale.US, "%.2g", sp)}×", abs(userSpeed - sp) < 0.02f) {
                                            onChangeSpeed(sp)
                                        }
                                    }
                                }
                            }

                            // 10. Quick Actions
                            OrbSection("त्वरित विकल्प (Quick Actions)") {
                                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                        OrbQuickButton("फाइल खोलें", Icons.Filled.FolderOpen, Modifier.weight(1f)) {
                                            onPanelOpenChange(false); onQuickOpenFile()
                                        }
                                        OrbQuickButton("मेरी वीडियो", Icons.Filled.VideoLibrary, Modifier.weight(1f)) {
                                            onPanelOpenChange(false); onQuickMyVideos()
                                        }
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                        if (onQuickDownload != null) {
                                            OrbQuickButton("डाउनलोड", Icons.Filled.Download, Modifier.weight(1f)) {
                                                onPanelOpenChange(false); onQuickDownload()
                                            }
                                        }
                                        OrbQuickButton("वेब", Icons.Filled.Language, Modifier.weight(1f)) {
                                            onPanelOpenChange(false); onQuickWeb()
                                        }
                                        OrbQuickButton("होम", Icons.Filled.Home, Modifier.weight(1f)) {
                                            onPanelOpenChange(false); onQuickHome()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Draggable Velocity-Aware Orb Circle (hidden while panel is open)
        if (!panelOpen && orbInitialized) {
            val dragScale by animateFloatAsState(
                targetValue = if (isDragging && !reduceMotion) 1.09f else 1f,
                animationSpec = spring(dampingRatio = 0.8f, stiffness = Spring.StiffnessMedium),
                label = "orbScale",
            )
            Box(
                Modifier
                    .offset {
                        if (isDragging) IntOffset(dragX.roundToInt(), dragY.roundToInt())
                        else IntOffset(orbXAnim.value.roundToInt(), orbYAnim.value.roundToInt())
                    }
                    .scale(dragScale)
                    .size(52.dp)
                    .clip(CircleShape)
                    .background(VdColors.Deep.copy(alpha = 0.90f))
                    .border(2.dp, if (dubEnabled) VdColors.Accent else Color.White.copy(alpha = 0.5f), CircleShape)
                    .pointerInput(wPx, hPx) {
                        val tracker = VelocityTracker()
                        detectDragGestures(
                            onDragStart = {
                                dragX = orbXAnim.value
                                dragY = orbYAnim.value
                                isDragging = true
                                tracker.resetTracking()
                            },
                            onDragEnd = {
                                val vel = tracker.calculateVelocity()
                                val endX = dragX
                                val endY = dragY
                                val predictedCenterX = endX + orbPx / 2f + vel.x * 0.14f
                                val predictedY = (endY + vel.y * 0.10f).coerceIn(minY, maxY)
                                val nextLeft = predictedCenterX < wPx * 0.5f
                                dockedLeft = nextLeft
                                verticalFrac = ((predictedY + orbPx / 2f) / hPx).coerceIn(0.14f, 0.82f)
                                val snapX = if (nextLeft) marginPx else (wPx - orbPx - marginPx).coerceAtLeast(marginPx)
                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                animScope.launch {
                                    // Continue from exactly where the finger left the orb, then spring to the edge
                                    orbXAnim.snapTo(endX)
                                    orbYAnim.snapTo(endY)
                                    isDragging = false
                                    if (reduceMotion) {
                                        orbXAnim.snapTo(snapX)
                                        orbYAnim.snapTo(predictedY)
                                    } else {
                                        launch {
                                            orbXAnim.animateTo(
                                                snapX,
                                                spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                                            )
                                        }
                                        launch {
                                            orbYAnim.animateTo(
                                                predictedY,
                                                spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
                                            )
                                        }
                                    }
                                }
                            },
                            onDragCancel = {
                                val endX = dragX
                                val endY = dragY
                                animScope.launch {
                                    orbXAnim.snapTo(endX)
                                    orbYAnim.snapTo(endY)
                                    isDragging = false
                                    orbXAnim.animateTo(targetX, spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow))
                                    orbYAnim.animateTo(targetY, spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow))
                                }
                            },
                        ) { change, dragAmount ->
                            change.consume()
                            dragX = (dragX + dragAmount.x).coerceIn(marginPx, (wPx - orbPx - marginPx).coerceAtLeast(marginPx))
                            dragY = (dragY + dragAmount.y).coerceIn(minY, maxY)
                            // Track the orb's absolute position (the box itself moves, so local positions are useless)
                            tracker.addPosition(change.uptimeMillis, androidx.compose.ui.geometry.Offset(dragX, dragY))
                        }
                    }
                    .clickable {
                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        onPanelOpenChange(true)
                    },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (dubEnabled) Icons.Filled.GraphicEq else Icons.AutoMirrored.Filled.VolumeOff,
                    contentDescription = "VaaniDub नियंत्रण",
                    tint = if (dubEnabled) VdColors.Accent else Color.White.copy(alpha = 0.85f),
                    modifier = Modifier.size(24.dp),
                )
            }
        }
    }
}

@Composable
private fun OrbSection(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
        Text(title, color = VdColors.Accent, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
        content()
    }
}

@Composable
private fun OrbChip(
    title: String,
    active: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val bg = when {
        !enabled -> VdColors.Elevated.copy(alpha = 0.4f)
        active -> VdColors.Accent
        else -> VdColors.Elevated
    }
    val fg = when {
        !enabled -> Color.White.copy(alpha = 0.35f)
        active -> VdColors.OnAccent
        else -> Color.White.copy(alpha = 0.92f)
    }
    val haptics = LocalHapticFeedback.current
    Box(
        modifier
            .heightIn(min = 42.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(bg)
            .clickable(enabled = enabled) {
                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onClick()
            }
            .padding(horizontal = 10.dp, vertical = 9.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(title, color = fg, fontSize = 12.sp, fontWeight = if (active) FontWeight.Bold else FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun OrbQuickButton(title: String, icon: ImageVector, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val haptics = LocalHapticFeedback.current
    Row(
        modifier
            .heightIn(min = 42.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(VdColors.Elevated)
            .clickable {
                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onClick()
            }
            .padding(horizontal = 9.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        Icon(icon, null, tint = VdColors.Accent, modifier = Modifier.size(15.dp))
        Spacer(Modifier.width(5.dp))
        Text(title, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun OrbDropdownRow(
    label: String,
    value: String,
    options: List<Pair<String, String>>,
    selectedId: String?,
    onSelect: (String) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box(Modifier.fillMaxWidth()) {
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(VdColors.Elevated)
                .clickable { expanded = true }
                .padding(horizontal = 11.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(label, color = VdColors.TextSecondary, fontSize = 11.5.sp)
            Spacer(Modifier.width(8.dp))
            Text(value, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f), textAlign = TextAlign.End)
            Icon(Icons.Filled.ArrowDropDown, null, tint = VdColors.Accent, modifier = Modifier.size(18.dp))
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }, containerColor = VdColors.CardBg) {
            options.forEach { (id, title) ->
                DropdownMenuItem(
                    text = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(title, color = if (id == selectedId) VdColors.Accent else Color.White, fontSize = 13.sp, modifier = Modifier.weight(1f))
                            if (id == selectedId) Icon(Icons.Filled.Check, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                        }
                    },
                    onClick = { expanded = false; onSelect(id) },
                )
            }
        }
    }
}
