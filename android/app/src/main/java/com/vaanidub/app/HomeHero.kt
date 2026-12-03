package com.vaanidub.app

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.PowerManager
import android.provider.Settings
import androidx.compose.foundation.Canvas
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * The owner's concept hero, v2. The glass prism is a real Blender render: 96 frames of a
 * seamless 180° turn (448 px WebP with alpha, ~1.7 MB in assets/prism). Only ONE frame is
 * decoded at a time, on a background thread into three reused bitmaps (≈2.4 MB RAM), so the
 * main thread only draws. Everything around it is live Canvas drawing: coloured words fly in
 * from the left and vanish into the prism with a flash; Hindi words come out on the right and
 * sink into water-drop ripples (the sound waves). ~30 fps, and nothing runs while the screen is
 * not shown. Low-RAM phones, battery saver and "remove animations" get a still picture.
 */
private const val FRAMES = 96
private const val FPS = 24f

@Composable
fun PrismHero(
    sourceLabel: String,
    targetLabel: String,
    modifier: Modifier = Modifier,
    outGlyphs: List<String> = listOf("अ", "हिं", "व", "नी", "दी", "भा"),
    onPickLanguage: () -> Unit = {},
) {
    val context = LocalContext.current
    val still = remember { heroShouldBeStill(context) }
    val spin = remember { PrismSpin() }
    // Android 13+: live glass shader; older phones: the Blender frames, turned left/right by drag
    val live = remember { if (PrismLiveShader.supported) PrismLiveShader.create() else null }
    val decoder = remember { if (live == null) PrismFrameDecoder(context) else null }
    DisposableEffect(Unit) { onDispose { decoder?.release() } }

    val wanted = remember { java.util.concurrent.atomic.AtomicInteger(12) }
    val time by produceState(if (still) 0.5f else 0f) {
        if (still) return@produceState
        val start = androidx.compose.runtime.withFrameNanos { it }
        var lastSet = -1f
        while (true) {
            // wait most of a 30 fps frame first, so the screen is not asked to redraw at 90/120 Hz
            kotlinx.coroutines.delay(26)
            androidx.compose.runtime.withFrameNanos { now ->
                val t = (now - start) / 1_000_000_000f
                if (t - lastSet >= 0.026f) {   // ~30 fps
                    lastSet = t
                    value = t
                    spin.step()
                    wanted.set(spin.frameIndex(FRAMES))
                }
            }
        }
    }
    var frameImage by remember { mutableStateOf(decoder?.decodeNow(12)) }
    if (decoder != null) {
        LaunchedEffect(Unit) {
            withContext(Dispatchers.Default) {
                var shown = 12
                while (isActive) {
                    val w = wanted.get()
                    if (w != shown) {
                        decoder.decodeNext(w)?.let { frameImage = it; shown = w }
                    }
                    delay(14)
                }
            }
        }
    }

    val measurer = rememberTextMeasurer()
    val inGlyphs = remember { listOf("A", "あ", "中", "A", "あ", "中", "A", "中", "あ", "A") }
    val inColors = remember { listOf(Color(0xFF9CC0FF), Color(0xFFFF9EC7), Color.White, Color(0xFF8FB4FF), Color(0xFFFFB3D1)) }
    val inLayouts = remember {
        inGlyphs.mapIndexed { i, g ->
            val c = inColors[i % inColors.size]
            measurer.measure(
                g,
                TextStyle(color = c, fontSize = (13 + (i % 4) * 4).sp, fontWeight = FontWeight.SemiBold, fontFamily = Mukta,
                    shadow = Shadow(c.copy(alpha = 0.9f), blurRadius = 24f)),
            )
        }
    }
    val outLayouts = remember(outGlyphs) {
        outGlyphs.mapIndexed { i, g ->
            measurer.measure(
                g,
                TextStyle(color = Color(0xFFF2FAFF), fontSize = (21 + (i % 3) * 4).sp, fontFamily = Baloo, fontWeight = FontWeight.ExtraBold,
                    shadow = Shadow(VdTokens.Cyan, blurRadius = 26f)),
            )
        }
    }

    Box(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(26.dp))
            .background(Brush.radialGradient(listOf(Color(0xFF1B2D63), Color(0xFF0E1834), Color(0xFF080E20))))
            .border(1.dp, Brush.verticalGradient(listOf(Color(0x5CA9C4FF), Color(0x1FA9C4FF))), RoundedCornerShape(26.dp)),
    ) {
        Canvas(
            Modifier
                .fillMaxSize()
                // drag turns the prism any way round its centre; a tap gives it a spin
                .pointerInput(Unit) {
                    detectDragGestures(
                        onDragStart = { spin.dragStart() },
                        onDragEnd = { spin.dragEnd() },
                        onDragCancel = { spin.dragEnd() },
                        onDrag = { change, d -> change.consume(); spin.drag(d.x, d.y, size.width.toFloat()) },
                    )
                }
                .pointerInput(Unit) { detectTapGestures(onTap = { spin.tap() }) },
        ) {
            drawHero(time, frameImage, live, spin, inLayouts, outLayouts)
        }
        LanguageButton(sourceLabel, targetLabel, onPickLanguage, Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp))
    }
}

private fun heroShouldBeStill(context: Context): Boolean {
    val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
    val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
    val animScale = try {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
    } catch (_: Throwable) { 1f }
    return (am?.isLowRamDevice == true) || (pm?.isPowerSaveMode == true) || animScale == 0f
}

/** Decodes one prism frame at a time into three reused bitmaps (no tearing while drawing). */
private class PrismFrameDecoder(context: Context) {
    private val assets = context.applicationContext.assets
    private val buffers = arrayOfNulls<Bitmap>(3)
    private var next = 0
    @Volatile private var released = false

    private fun name(i: Int) = "prism/prism_%02d.webp".format(i)

    /** First frame, decoded synchronously so the hero never starts empty. */
    fun decodeNow(i: Int): ImageBitmap? = decodeInto(i)

    fun decodeNext(i: Int): ImageBitmap? = if (released) null else decodeInto(i)

    @Synchronized
    private fun decodeInto(i: Int): ImageBitmap? = try {
        val opts = BitmapFactory.Options().apply {
            inMutable = true
            inPreferredConfig = Bitmap.Config.ARGB_8888
            inBitmap = buffers[next]
        }
        val bmp = assets.open(name(i)).use { BitmapFactory.decodeStream(it, null, opts) }
        if (bmp != null) {
            buffers[next] = bmp
            next = (next + 1) % buffers.size
            bmp.asImageBitmap()
        } else null
    } catch (_: Throwable) {
        null
    }

    fun release() { released = true }
}

private fun frac(v: Float) = v - floor(v)
private fun ease(p: Float, e: Float = 2.4f) = 1f - (1f - p).pow(e)

private fun DrawScope.drawHero(
    t: Float,
    frame: ImageBitmap?,
    live: Any?,
    spin: PrismSpin,
    inLayouts: List<TextLayoutResult>,
    outLayouts: List<TextLayoutResult>,
) {
    val w = size.width
    val h = size.height
    val k = h / 214f
    val cx = w * 0.5f
    val cy = h * 0.43f
    val s = h * 0.98f
    val entry = Offset(cx - s * 0.07f, cy + s * 0.10f)
    val exit = Offset(cx + s * 0.08f, cy - s * 0.02f)
    val ring = Offset(w * 0.80f, h * 0.46f)

    // light streams converging on the entry point
    val streamCols = listOf(Color(0xFFFF8FB8), Color(0xFF8FB4FF), Color.White, Color(0xFFFFC08F), Color(0xFF7FE3FF), Color(0xFFB98CFF))
    for (i in 0 until 10) {
        val y0 = h * (0.12f + i * 0.082f)
        val col = streamCols[i % streamCols.size]
        val a = 0.18f + 0.14f * sin(t * 2.3f + i * 1.7f)
        val path = Path().apply {
            moveTo(0f, y0)
            quadraticTo(w * 0.2f, y0 + (entry.y - y0) * 0.3f, entry.x, entry.y)
        }
        drawPath(
            path,
            Brush.linearGradient(
                0f to Color.Transparent, 0.7f to col.copy(alpha = (a * 0.6f).coerceIn(0f, 1f)), 1f to col.copy(alpha = (a + 0.25f).coerceIn(0f, 1f)),
                start = Offset(0f, y0), end = entry,
            ),
            style = Stroke(width = (0.9f + (i % 3) * 0.35f) * k, cap = StrokeCap.Round),
            blendMode = BlendMode.Plus,
        )
    }
    for (i in 0 until 22) {
        val p = frac(t * 0.26f + i / 22f)
        val y0 = h * (0.1f + ((i * 53) % 80) / 100f)
        drawCircle(
            streamCols[i % streamCols.size].copy(alpha = (0.8f * sin(PI.toFloat() * p)).coerceIn(0f, 1f)),
            radius = (0.8f + (i % 3) * 0.5f) * k,
            center = Offset(entry.x * p, y0 + (entry.y - y0) * p * p),
            blendMode = BlendMode.Plus,
        )
    }

    ripples(t, ring, h, k)

    val rainbow = listOf(Color(0xFFFF6B9A), Color(0xFFFFC56B), Color(0xFF7CFFB2), Color(0xFF6BC6FF), Color(0xFF7D7BFF))
    rainbow.forEachIndexed { i, col ->
        val spread = (i - 2) * h * 0.05f
        val path = Path().apply {
            moveTo(exit.x, exit.y)
            quadraticTo((exit.x + ring.x) / 2f, exit.y + spread * 0.5f, ring.x - h * 0.06f, ring.y + spread)
        }
        drawPath(
            path,
            Brush.linearGradient(listOf(col.copy(alpha = (0.40f + 0.12f * sin(t * 3f + i)).coerceIn(0f, 1f)), Color(0x003F8BFF)), start = exit, end = ring),
            style = Stroke(width = 1.3f * k),
            blendMode = BlendMode.Plus,
        )
    }

    // platform
    val py = h * 0.855f
    drawOval(
        Brush.radialGradient(listOf(Color(0x734F86FF), Color(0x00274A9E)), center = Offset(cx, py), radius = w * 0.3f),
        topLeft = Offset(cx - w * 0.3f, py - w * 0.039f),
        size = Size(w * 0.6f, w * 0.078f),
    )
    val r1 = min(w * 0.21f, h * 0.36f)
    drawOval(Color(0xBF6EA0FF), Offset(cx - r1, py - h * 0.035f), Size(r1 * 2, h * 0.07f), style = Stroke(1.2f * k), blendMode = BlendMode.Plus)
    val r2 = min(w * 0.24f, h * 0.41f)
    drawOval(Color(0x59FF8ABE), Offset(cx - r2, py + 2 * k - h * 0.042f), Size(r2 * 2, h * 0.084f), style = Stroke(0.8f * k), blendMode = BlendMode.Plus)
    // glow behind the prism
    drawCircle(Brush.radialGradient(listOf(Color(0x4D4678FF), Color(0x004678FF)), center = Offset(cx, cy), radius = s * 0.55f),
        radius = s * 0.55f, center = Offset(cx, cy), blendMode = BlendMode.Plus)

    // the prism: live glass shader (square 1.25x the old picture so any turn fits), else a frame
    if (live != null && android.os.Build.VERSION.SDK_INT >= 33) {
        val sh = live as android.graphics.RuntimeShader
        val p = h * 0.80f * 1.25f
        val ox = cx - p / 2f
        val oy = cy + h * 0.018f - p / 2f
        val (rot, rotT) = spin.matrices()
        sh.setFloatUniform("uOrigin", ox, oy)
        sh.setFloatUniform("uSize", p, p)
        sh.setFloatUniform("uRot", rot)
        sh.setFloatUniform("uRotT", rotT)
        drawRect(androidx.compose.ui.graphics.ShaderBrush(sh), topLeft = Offset(ox, oy), size = Size(p, p), blendMode = BlendMode.Plus)
    } else if (frame != null) {
        val p = (h * 0.80f).toInt()
        drawImage(
            frame,
            srcOffset = IntOffset.Zero, srcSize = IntSize(frame.width, frame.height),
            dstOffset = IntOffset((cx - p / 2f).toInt(), (cy + h * 0.018f - p / 2f).toInt()),
            dstSize = IntSize(p, p),
        )
    }

    // words flying in and vanishing into the prism
    var pulse = 0f
    inLayouts.forEachIndexed { i, lay ->
        val p = frac(t * 0.15f + i.toFloat() / inLayouts.size)
        if (p > 0.9f) pulse = max(pulse, (p - 0.9f) / 0.1f)
        val y0 = h * (0.14f + 0.72f * ((i * 37) % 100) / 100f)
        val x = w * 0.03f + (entry.x - w * 0.03f) * p
        val y = y0 + (entry.y - y0) * p * p
        val absorb = ((1f - p) / 0.28f).coerceIn(0f, 1f)
        val a = (p / 0.15f).coerceIn(0f, 1f) * absorb
        if (a > 0.02f) {
            val sc = (0.35f + 0.65f * absorb) * (h / (214f * density))
            scale(sc, sc, Offset(x, y)) {
                drawText(lay, topLeft = Offset(x - lay.size.width / 2f, y - lay.size.height / 2f), alpha = a)
            }
        }
    }
    // flash where the light enters + the light passing through the glass
    val hr = (14f + 10f * pulse) * k
    drawCircle(
        Brush.radialGradient(0f to Color(0xF2FFFFFF), 0.25f to Color(0x8CFFDCF0), 1f to Color(0x00FFC8E6), center = entry, radius = hr),
        radius = hr, center = entry, blendMode = BlendMode.Plus,
    )
    val star = Color.White.copy(alpha = (0.55f + 0.35f * pulse).coerceIn(0f, 1f))
    drawLine(star, Offset(entry.x - hr * 1.3f, entry.y), Offset(entry.x + hr * 1.3f, entry.y), strokeWidth = k, blendMode = BlendMode.Plus)
    drawLine(star, Offset(entry.x, entry.y - hr * 0.8f), Offset(entry.x, entry.y + hr * 0.8f), strokeWidth = k, blendMode = BlendMode.Plus)
    val through = Brush.linearGradient(listOf(Color(0x38FFFFFF), Color(0x1A78BEFF)), start = entry, end = exit)
    drawLine(through, entry, exit, strokeWidth = 6f * k, blendMode = BlendMode.Plus)
    drawLine(through, entry, exit, strokeWidth = 1.2f * k, blendMode = BlendMode.Plus)

    // Hindi words: born at the exit, drift out and sink into the ripples
    val lanes = floatArrayOf(-0.45f, 0.25f, -0.1f, 0.45f, -0.3f, 0.1f)
    outLayouts.forEachIndexed { i, lay ->
        val p = frac(t * 0.14f + i.toFloat() / outLayouts.size)
        val lane = lanes[i % lanes.size]
        val tx = ring.x + lane * h * 0.12f
        val ty = ring.y + lane * h * 0.62f
        val e = ease(p, 1.7f)
        val x = exit.x + (tx - exit.x) * e
        val y = exit.y + (ty - exit.y) * e - sin(PI.toFloat() * p) * h * 0.04f
        val born = (p / 0.18f).coerceIn(0f, 1f)
        val sink = ((1f - p) / 0.3f).coerceIn(0f, 1f)
        val a = born * sink
        if (a > 0.02f) {
            val sc = (0.45f + 0.55f * born) * (0.85f + 0.15f * sink) * (h / (214f * density))
            scale(sc, sc, Offset(x, y)) {
                drawText(lay, topLeft = Offset(x - lay.size.width / 2f, y - lay.size.height / 2f), alpha = a)
            }
        }
    }
}

/** Water-drop ripples: start small and fast, slow down, thin out and fade, with an echo ring. */
private fun DrawScope.ripples(t: Float, c: Offset, h: Float, k: Float) {
    val period = 0.85f
    val life = 3.4f
    val rMax = h * 0.62f
    var n = floor((t - life) / period).toInt()
    val last = floor(t / period).toInt()
    while (n <= last) {
        val age = t - n * period
        if (age in 0f..life) {
            val p = age / life
            val r = rMax * (0.08f + 0.92f * ease(p))
            val a = (1f - p).pow(1.6f)
            val wob = 0.012f * sin(age * 9f + n)
            for (layer in 0..1) {
                val dr = if (layer == 0) 0f else -h * 0.045f
                val wd = if (layer == 0) 2.2f else 1.0f
                val al = if (layer == 0) 1f else 0.5f
                val rr = r + dr * (1f - p * 0.5f)
                if (rr <= 2f) continue
                val rx = rr * (0.72f + wob)
                val ry = rr * (1f - wob)
                drawOval(Color(0xFF3FA3FF).copy(alpha = (0.10f * a * al).coerceIn(0f, 1f)), Offset(c.x - rx, c.y - ry), Size(rx * 2, ry * 2),
                    style = Stroke(wd * 4.5f * k), blendMode = BlendMode.Plus)
                drawOval(Color(0xFF6EBEFF).copy(alpha = (0.75f * a * al).coerceIn(0f, 1f)), Offset(c.x - rx, c.y - ry), Size(rx * 2, ry * 2),
                    style = Stroke(wd * k * (1f - p * 0.5f)), blendMode = BlendMode.Plus)
            }
        }
        n++
    }
    drawCircle(Brush.radialGradient(listOf(Color(0x4D3FD3FF), Color(0x003FD3FF)), center = c, radius = h * 0.16f),
        radius = h * 0.16f, center = c, blendMode = BlendMode.Plus)
}

/** "कोई भी भाषा → हिंदी ⌄": opens the dub-language picker. */
@Composable
private fun LanguageButton(sourceLabel: String, targetLabel: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier
            .clip(RoundedCornerShape(50))
            .background(Color(0xD10E1530), RoundedCornerShape(50))
            .border(1.2.dp, Brush.horizontalGradient(listOf(Color(0xFF6E8BFF), Color(0xFFB98CFF), Color(0xFFFF8A9E))), RoundedCornerShape(50))
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("$sourceLabel → $targetLabel", style = MaterialTheme.typography.labelLarge, color = VdTokens.Text)
        Spacer(Modifier.width(6.dp))
        androidx.compose.material3.Icon(androidx.compose.material.icons.Icons.Filled.KeyboardArrowDown, "भाषा बदलें", tint = VdTokens.Text, modifier = Modifier.size(18.dp))
    }
}
