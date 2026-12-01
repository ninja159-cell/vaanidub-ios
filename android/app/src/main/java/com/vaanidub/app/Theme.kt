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
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.ui.draw.clip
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
 * VaaniDub design tokens — the owner's concept: deep night-navy, frosted-glass cards with a thin
 * blue-grey rim, an electric-blue primary that glows, cyan for live sound, a green "on-device" dot.
 * The old token names (Marigold, Lavender…) are kept as aliases so every screen picks up the
 * new palette without touching each call site.
 */
object VdTokens {
    val Ink = Color(0xFF0A0F1E)            // app background (top of the gradient)
    val InkDeep = Color(0xFF060914)        // bottom of the gradient
    val Glass = Color(0x12FFFFFF)          // frosted card fill (~7 % white)
    val GlassStrong = Color(0x1CFFFFFF)    // inputs, pressed glass
    val GlassRim = Color(0x33A9BCE8)       // 1 dp card border
    val Blue = Color(0xFF2F6BFF)           // primary
    val BlueDeep = Color(0xFF1838D0)       // end of the primary gradient
    val BlueGlow = Color(0xFF3D7BFF)
    val BlueSoft = Color(0xFF15214A)       // selected containers
    val Cyan = Color(0xFF3FD3FF)           // live sound / waveforms
    val Green = Color(0xFF36D86C)          // on-device status dot
    val Text = Color(0xFFEAF0FF)
    val TextSecondary = Color(0xFFA3AECD)
    val TextMuted = Color(0xFF6E7AA0)
    val Coral = Color(0xFFFF8A7A)          // warnings / cancel
    val Success = Color(0xFF36D86C)

    // aliases used across the older screens
    val Surface = Color(0xFF111833)        // opaque glass look-alike for lists
    val SurfaceHigh = Color(0xFF18213F)
    val Line = Color(0xFF26304F)
    val Marigold = Blue
    val OnMarigold = Color.White
    val MarigoldSoft = BlueSoft
    val Lavender = Color(0xFF9FB6FF)

    val PrimaryGradient = androidx.compose.ui.graphics.Brush.horizontalGradient(listOf(Color(0xFF3A78FF), BlueDeep))
    val Background = androidx.compose.ui.graphics.Brush.verticalGradient(listOf(Color(0xFF0D1428), Ink, InkDeep))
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
    primary = VdTokens.Blue,
    onPrimary = Color.White,
    primaryContainer = VdTokens.BlueSoft,
    onPrimaryContainer = Color(0xFFD6E2FF),
    secondary = VdTokens.Cyan,
    onSecondary = Color(0xFF00222E),
    secondaryContainer = VdTokens.BlueSoft,            // selected chips / segments everywhere
    onSecondaryContainer = Color(0xFFD6E2FF),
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
    surfaceContainerHighest = Color(0xFF212B4D),
    outline = Color(0xFF3B4870),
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
    // Floating frosted-glass pill, like the concept: active tab glows blue.
    androidx.compose.foundation.layout.Box(
        androidx.compose.ui.Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        androidx.compose.foundation.layout.Row(
            androidx.compose.ui.Modifier
                .fillMaxWidth()
                .height(68.dp)
                .glass(RoundedCornerShape(34.dp), fill = Color(0xE6101731)),
            horizontalArrangement = androidx.compose.foundation.layout.Arrangement.SpaceEvenly,
            verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        ) {
            listOf(
                AppTab.HOME to Icons.Filled.Home,
                AppTab.VIDEOS to Icons.Filled.VideoLibrary,
                AppTab.WEB to Icons.Filled.Language,
                AppTab.SETTINGS to Icons.Filled.Settings,
            ).forEach { (t, icon) ->
                val sel = tab == t
                val tint by androidx.compose.animation.animateColorAsState(if (sel) VdTokens.Blue else VdTokens.TextSecondary, label = "navTint")
                val lift by androidx.compose.animation.core.animateFloatAsState(if (sel) 1.12f else 1f, androidx.compose.animation.core.spring(0.55f, 500f), label = "navLift")
                androidx.compose.foundation.layout.Column(
                    androidx.compose.ui.Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(24.dp))
                        .clickable { onSelect(t) }
                        .padding(vertical = 6.dp),
                    horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally,
                ) {
                    Icon(
                        icon, null, tint = tint,
                        modifier = androidx.compose.ui.Modifier.size(26.dp).graphicsLayer { scaleX = lift; scaleY = lift },
                    )
                    Text(t.title, style = MaterialTheme.typography.labelMedium, color = tint)
                }
            }
        }
    }
}

/** Frosted-glass surface: translucent fill, a soft top highlight and a thin blue-grey rim. */
fun androidx.compose.ui.Modifier.glass(
    shape: androidx.compose.ui.graphics.Shape = RoundedCornerShape(24.dp),
    fill: Color = VdTokens.Glass,
    rim: Color = VdTokens.GlassRim,
): androidx.compose.ui.Modifier = this
    .clip(shape)
    .background(fill, shape)
    .background(
        androidx.compose.ui.graphics.Brush.verticalGradient(listOf(Color(0x14FFFFFF), Color.Transparent, Color.Transparent)),
        shape,
    )
    .border(1.dp, rim, shape)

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
    // The bars move at ~20 fps, driven by one clock that is read only while drawing: no
    // recomposition and no 90/120 Hz redraws (it used to keep the whole home screen at 120 fps).
    val clock = androidx.compose.runtime.remember { androidx.compose.runtime.mutableFloatStateOf(0f) }
    if (active) {
        androidx.compose.runtime.LaunchedEffect(Unit) {
            val t0 = System.nanoTime()
            while (true) {
                clock.floatValue = (System.nanoTime() - t0) / 1_000_000f
                kotlinx.coroutines.delay(50)
            }
        }
    }
    val restLevels = rest.mapIndexed { i, r ->
        androidx.compose.animation.core.animateFloatAsState(if (active) r else r, androidx.compose.animation.core.tween(300), label = "rest$i").value
    }
    androidx.compose.foundation.Canvas(modifier) {
        val bw = size.width / 9f
        val ms = clock.floatValue
        rest.indices.forEach { i ->
            val h = if (active) {
                val period = 2f * (380 + i * 90)
                val ph = (((ms - i * 70f) % period) + period) % period / period
                0.25f + 0.75f * (0.5f - 0.5f * kotlin.math.cos(ph * 2f * Math.PI.toFloat()))
            } else restLevels[i]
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
