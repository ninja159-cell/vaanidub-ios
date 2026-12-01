package com.vaanidub.app

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.VideoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Shapes
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.animation.core.animateFloat
import androidx.compose.ui.composed
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * VaaniDub design tokens — "रात की कहानी" (a story told at night):
 * deep indigo ink instead of flat black, marigold (गेंदा) for the dubbed voice and every primary
 * action, lavender for the original/secondary. Baloo 2 for headings, Mukta for reading — the same
 * Devanagari faces as VaaniDub for Windows, so all versions feel like one product.
 */
object VdTokens {
    val Ink = Color(0xFF120F1F)          // app background
    val Surface = Color(0xFF1B1730)      // cards, bars
    val SurfaceHigh = Color(0xFF251F3D)  // inputs, raised cards
    val Line = Color(0xFF362F52)         // borders, dividers
    val Marigold = Color(0xFFFFB23F)     // primary
    val OnMarigold = Color(0xFF2A1700)
    val MarigoldSoft = Color(0xFF3A2A12) // selected chips / tinted containers
    val Lavender = Color(0xFFB7A9E8)     // secondary icons, original audio
    val Text = Color(0xFFF4F0FF)
    val TextSecondary = Color(0xFFB5ACD3)
    val TextMuted = Color(0xFF8A82A8)
    val Coral = Color(0xFFFF8A7A)        // warnings / cancel
    val Success = Color(0xFF6BD49B)
}

val Mukta = FontFamily(
    Font(R.font.mukta_regular, FontWeight.Normal),
    Font(R.font.mukta_regular, FontWeight.Medium),
    Font(R.font.mukta_semibold, FontWeight.SemiBold),
    Font(R.font.mukta_semibold, FontWeight.Bold),
    Font(R.font.mukta_semibold, FontWeight.ExtraBold),
    Font(R.font.mukta_semibold, FontWeight.Black),
)

val Baloo = FontFamily(
    Font(R.font.baloo2_semibold, FontWeight.Medium),
    Font(R.font.baloo2_semibold, FontWeight.SemiBold),
    Font(R.font.baloo2_extrabold, FontWeight.Bold),
    Font(R.font.baloo2_extrabold, FontWeight.ExtraBold),
    Font(R.font.baloo2_extrabold, FontWeight.Black),
)

private val VdTypography = Typography(
    displaySmall = TextStyle(fontFamily = Baloo, fontWeight = FontWeight.ExtraBold, fontSize = 34.sp, lineHeight = 40.sp),
    headlineMedium = TextStyle(fontFamily = Baloo, fontWeight = FontWeight.ExtraBold, fontSize = 26.sp, lineHeight = 32.sp),
    headlineSmall = TextStyle(fontFamily = Baloo, fontWeight = FontWeight.SemiBold, fontSize = 22.sp, lineHeight = 28.sp),
    titleLarge = TextStyle(fontFamily = Baloo, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, lineHeight = 26.sp),
    titleMedium = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.SemiBold, fontSize = 16.sp, lineHeight = 22.sp),
    titleSmall = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, lineHeight = 20.sp),
    bodyLarge = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.Normal, fontSize = 16.sp, lineHeight = 24.sp),
    bodyMedium = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.Normal, fontSize = 14.sp, lineHeight = 21.sp),
    bodySmall = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.Normal, fontSize = 12.5.sp, lineHeight = 18.sp),
    labelLarge = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 20.sp),
    labelMedium = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.SemiBold, fontSize = 13.sp, lineHeight = 18.sp),
    labelSmall = TextStyle(fontFamily = Mukta, fontWeight = FontWeight.SemiBold, fontSize = 11.5.sp, lineHeight = 16.sp),
)

private val VdColorScheme = darkColorScheme(
    primary = VdTokens.Marigold,
    onPrimary = VdTokens.OnMarigold,
    primaryContainer = VdTokens.MarigoldSoft,
    onPrimaryContainer = Color(0xFFFFD9A3),
    secondary = VdTokens.Lavender,
    onSecondary = Color(0xFF1E1638),
    secondaryContainer = VdTokens.MarigoldSoft,        // selected chips / segments everywhere
    onSecondaryContainer = Color(0xFFFFD9A3),
    tertiary = VdTokens.Success,
    background = VdTokens.Ink,
    onBackground = VdTokens.Text,
    surface = VdTokens.Ink,
    onSurface = VdTokens.Text,
    surfaceVariant = VdTokens.Surface,
    onSurfaceVariant = VdTokens.TextSecondary,
    surfaceContainerLowest = VdTokens.Ink,
    surfaceContainerLow = VdTokens.Surface,
    surfaceContainer = VdTokens.Surface,
    surfaceContainerHigh = VdTokens.SurfaceHigh,
    surfaceContainerHighest = Color(0xFF2E2749),
    outline = Color(0xFF4A4270),
    outlineVariant = VdTokens.Line,
    error = VdTokens.Coral,
    onError = Color(0xFF3A0B05),
)

private val VdShapes = Shapes(
    extraSmall = RoundedCornerShape(8.dp),
    small = RoundedCornerShape(12.dp),
    medium = RoundedCornerShape(16.dp),
    large = RoundedCornerShape(22.dp),
    extraLarge = RoundedCornerShape(28.dp),
)

@Composable
fun VaaniTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = VdColorScheme, typography = VdTypography, shapes = VdShapes, content = content)
}

@Composable
fun VdBottomBar(tab: AppTab, onSelect: (AppTab) -> Unit) {
    val colors = NavigationBarItemDefaults.colors(
        selectedIconColor = VdTokens.Marigold,
        selectedTextColor = VdTokens.Text,
        indicatorColor = VdTokens.MarigoldSoft,
        unselectedIconColor = VdTokens.TextMuted,
        unselectedTextColor = VdTokens.TextMuted,
    )
    NavigationBar(containerColor = VdTokens.Surface, tonalElevation = 0.dp) {
        listOf(
            AppTab.HOME to Icons.Filled.Home,
            AppTab.VIDEOS to Icons.Filled.VideoLibrary,
            AppTab.WEB to Icons.Filled.Language,
            AppTab.SETTINGS to Icons.Filled.Settings,
        ).forEach { (t, icon) ->
            NavigationBarItem(
                selected = tab == t,
                onClick = { onSelect(t) },
                icon = { Icon(icon, null) },
                label = { Text(t.title, style = MaterialTheme.typography.labelMedium) },
                colors = colors,
            )
        }
    }
}

// ───────────────────────────── Motion ─────────────────────────────

/**
 * Live voice waveform: five bars that move while the dub is speaking and settle when it is quiet.
 * Only animates while [active] — no idle redraws (battery / heat).
 */
@androidx.compose.runtime.Composable
fun LiveWaveform(
    active: Boolean,
    modifier: androidx.compose.ui.Modifier = androidx.compose.ui.Modifier,
    color: Color = VdTokens.Marigold,
    restColor: Color = VdTokens.Lavender,
) {
    val rest = listOf(0.45f, 0.75f, 1f, 0.6f, 0.3f)
    val levels = rest.mapIndexed { i, r ->
        if (active) {
            val t = androidx.compose.animation.core.rememberInfiniteTransition(label = "wave$i")
            t.animateFloat(
                initialValue = 0.25f,
                targetValue = 1f,
                animationSpec = androidx.compose.animation.core.infiniteRepeatable(
                    animation = androidx.compose.animation.core.tween(durationMillis = 380 + i * 90, easing = androidx.compose.animation.core.FastOutSlowInEasing),
                    repeatMode = androidx.compose.animation.core.RepeatMode.Reverse,
                    initialStartOffset = androidx.compose.animation.core.StartOffset(i * 70),
                ),
                label = "bar$i",
            ).value
        } else {
            androidx.compose.animation.core.animateFloatAsState(r, androidx.compose.animation.core.tween(300), label = "rest$i").value
        }
    }
    androidx.compose.foundation.Canvas(modifier) {
        val bw = size.width / 9f
        levels.forEachIndexed { i, h ->
            val bh = size.height * h.coerceIn(0.15f, 1f)
            drawRoundRect(
                color = if (active || i < 3) color else restColor,
                topLeft = androidx.compose.ui.geometry.Offset(bw * (i * 2), (size.height - bh) / 2f),
                size = androidx.compose.ui.geometry.Size(bw, bh),
                cornerRadius = androidx.compose.ui.geometry.CornerRadius(bw / 2f, bw / 2f),
            )
        }
    }
}

/** Gentle press feedback: the element sinks to 96 % while held (answers the touch). */
fun androidx.compose.ui.Modifier.pressScale(
    interaction: androidx.compose.foundation.interaction.MutableInteractionSource,
): androidx.compose.ui.Modifier = composed {
    val pressed by interaction.collectIsPressedAsState()
    val s by androidx.compose.animation.core.animateFloatAsState(
        if (pressed) 0.96f else 1f,
        androidx.compose.animation.core.spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "press",
    )
    this.graphicsLayer { scaleX = s; scaleY = s }
}

/**
 * One orchestrated entrance for a screen: children fade in and rise 16 dp, one after another.
 * Plays once per app launch for each [key].
 */
@androidx.compose.runtime.Composable
fun EnterStagger(
    key: String,
    index: Int,
    content: @androidx.compose.runtime.Composable () -> Unit,
) {
    val seen = EntranceMemory.played.contains(key)
    var visible by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(seen) }
    androidx.compose.runtime.LaunchedEffect(Unit) {
        if (!seen) {
            kotlinx.coroutines.delay(60L * index)
            visible = true
            EntranceMemory.played.add(key)
        }
    }
    androidx.compose.animation.AnimatedVisibility(
        visible = visible,
        enter = androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(420)) +
            androidx.compose.animation.slideInVertically(androidx.compose.animation.core.tween(420, easing = androidx.compose.animation.core.LinearOutSlowInEasing)) { it / 6 },
    ) { content() }
}

private object EntranceMemory {
    val played = mutableSetOf<String>()
}
