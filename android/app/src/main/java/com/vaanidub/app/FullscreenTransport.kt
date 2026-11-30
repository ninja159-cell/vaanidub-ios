package com.vaanidub.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import java.util.Locale

/** h:mm:ss / m:ss */
fun transportClock(s: Double): String {
    if (!s.isFinite() || s < 0) return "0:00"
    val total = s.toLong()
    val h = total / 3600
    val m = (total % 3600) / 60
    val sec = total % 60
    return if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, sec) else String.format(Locale.US, "%d:%02d", m, sec)
}

private fun qualityLabel(q: String): String = when (q) {
    "auto" -> "ऑटो"; "tiny" -> "144p"; "small" -> "240p"; "medium" -> "360p"; "large" -> "480p"
    "hd720" -> "720p"; "hd1080" -> "1080p"; "hd1440" -> "1440p"; "hd2160" -> "2160p (4K)"; else -> q
}

/**
 * YouTube-style controls for the app's fullscreen: tap to show/hide, double-tap left/right = ∓10 s,
 * ⟲10 / play-pause / ⟳10, time + seek bar, captions, settings (speed, captions, quality), exit.
 * The tap layer turns itself off during ads so YouTube's own "Skip" button stays tappable.
 */
@Composable
fun FullscreenTransportControls(
    session: DubSession,
    prefs: Prefs,
    visible: Boolean,
    onVisibleChange: (Boolean) -> Unit,
    orbOpen: Boolean,
    onExitFullScreen: () -> Unit,
    supportsQuality: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val time by session.transportTime.collectAsState()
    val duration by session.transportDuration.collectAsState()
    val playing by session.transportPlaying.collectAsState()
    val isAd by session.transportAd.collectAsState()
    val qualities by session.transportQualities.collectAsState()
    val speed by session.userSpeed.collectAsState()

    var interactions by remember { mutableIntStateOf(0) }
    var scrubbing by remember { mutableStateOf(false) }
    var scrubValue by remember { mutableFloatStateOf(0f) }
    var settingsOpen by remember { mutableStateOf(false) }

    // Auto-hide after 4 s of no interaction (like YouTube), never while scrubbing or a menu is open
    LaunchedEffect(visible, interactions, scrubbing, settingsOpen, playing) {
        if (visible && !scrubbing && !settingsOpen && playing) {
            delay(4000)
            onVisibleChange(false)
        }
    }
    fun poke() { interactions++ ; if (!visible) onVisibleChange(true) }

    Box(modifier.fillMaxSize()) {
        if (!isAd) {
            Box(
                Modifier
                    .fillMaxSize()
                    .pointerInput(Unit) {
                        detectTapGestures(
                            onTap = { onVisibleChange(!visible); interactions++ },
                            onDoubleTap = { off ->
                                session.transportSeekBy(if (off.x < size.width / 2f) -10.0 else 10.0)
                                poke()
                            },
                        )
                    },
            )
        }

        AnimatedVisibility(
            visible = visible && !orbOpen,
            enter = fadeIn(tween(160)),
            exit = fadeOut(tween(200)),
            modifier = Modifier.fillMaxSize(),
        ) {
            Box(Modifier.fillMaxSize()) {
                Box(
                    Modifier
                        .align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .height(140.dp)
                        .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.65f)))),
                )

                // Center: ⟲10  ▶/❚❚  ⟳10
                Row(
                    Modifier.align(Alignment.Center),
                    horizontalArrangement = Arrangement.spacedBy(40.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RoundTransportButton(Icons.Filled.Replay10, "10 सेकंड पीछे", 30, enabled = !isAd) {
                        session.transportSeekBy(-10.0); poke()
                    }
                    RoundTransportButton(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) "रोकें" else "चलाएँ", 40, enabled = !isAd) {
                        session.transportToggle(); poke()
                    }
                    RoundTransportButton(Icons.Filled.Forward10, "10 सेकंड आगे", 30, enabled = !isAd) {
                        session.transportSeekBy(10.0); poke()
                    }
                }

                // Bottom bar: time · CC · settings · exit, then the seek bar
                Column(
                    Modifier
                        .align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 8.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        val shown = if (scrubbing) scrubValue.toDouble() else time
                        Text(
                            "${transportClock(shown)} / ${transportClock(duration)}",
                            color = Color.White,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.weight(1f))
                        IconButton(onClick = {
                            prefs.changeCaptionMode(
                                if (prefs.captionMode == CaptionDisplayMode.OFF) CaptionDisplayMode.TRANSLATED else CaptionDisplayMode.OFF,
                            )
                            poke()
                        }) {
                            Icon(
                                if (prefs.captionMode != CaptionDisplayMode.OFF) Icons.Filled.ClosedCaption else Icons.Filled.ClosedCaptionDisabled,
                                "कैप्शन",
                                tint = if (prefs.captionMode != CaptionDisplayMode.OFF) VdColors.Accent else Color.White,
                            )
                        }
                        Box {
                            IconButton(onClick = {
                                if (supportsQuality) session.transportLoadQualities()
                                settingsOpen = true
                                poke()
                            }) {
                                Icon(Icons.Filled.Settings, "सेटिंग", tint = Color.White)
                            }
                            DropdownMenu(
                                expanded = settingsOpen,
                                onDismissRequest = { settingsOpen = false; poke() },
                                containerColor = VdColors.CardBg,
                            ) {
                                Text("स्पीड", color = VdColors.TextSecondary, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
                                listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f).forEach { sp ->
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                if (sp == 1f) "सामान्य (1×)" else "${sp}×",
                                                color = if (kotlin.math.abs(sp - speed) < 0.01f) VdColors.Accent else Color.White,
                                            )
                                        },
                                        onClick = { session.setUserPlaybackSpeed(sp); settingsOpen = false; poke() },
                                    )
                                }
                                HorizontalDivider(color = VdColors.Border)
                                Text("कैप्शन", color = VdColors.TextSecondary, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
                                CaptionDisplayMode.entries.forEach { m ->
                                    DropdownMenuItem(
                                        text = { Text(m.title, color = if (m == prefs.captionMode) VdColors.Accent else Color.White) },
                                        onClick = { prefs.changeCaptionMode(m); settingsOpen = false; poke() },
                                    )
                                }
                                if (supportsQuality && qualities.isNotEmpty()) {
                                    HorizontalDivider(color = VdColors.Border)
                                    Text("क्वालिटी", color = VdColors.TextSecondary, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
                                    qualities.forEach { q ->
                                        DropdownMenuItem(
                                            text = { Text(qualityLabel(q), color = Color.White) },
                                            onClick = { session.transportSetQuality(q); settingsOpen = false; poke() },
                                        )
                                    }
                                }
                            }
                        }
                        IconButton(onClick = onExitFullScreen) {
                            Icon(Icons.Filled.FullscreenExit, "फ़ुलस्क्रीन बंद करें", tint = Color.White)
                        }
                    }
                    val maxV = duration.coerceAtLeast(0.1).toFloat()
                    Slider(
                        value = (if (scrubbing) scrubValue else time.toFloat()).coerceIn(0f, maxV),
                        onValueChange = { v -> scrubbing = true; scrubValue = v; interactions++ },
                        onValueChangeFinished = {
                            session.transportSeekTo(scrubValue.toDouble())
                            scrubbing = false
                            poke()
                        },
                        valueRange = 0f..maxV,
                        enabled = !isAd && duration > 0,
                        colors = SliderDefaults.colors(
                            thumbColor = Color.Red,
                            activeTrackColor = Color.Red,
                            inactiveTrackColor = Color.White.copy(alpha = 0.35f),
                        ),
                        modifier = Modifier.height(28.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun RoundTransportButton(icon: ImageVector, label: String, sizeDp: Int, enabled: Boolean, onClick: () -> Unit) {
    IconButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier
            .size((sizeDp * 2.2f).dp)
            .background(Color.Black.copy(alpha = 0.42f), CircleShape),
    ) {
        Icon(icon, label, tint = Color.White, modifier = Modifier.size(sizeDp.dp))
    }
}
