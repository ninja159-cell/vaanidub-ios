package com.vaanidub.app

import androidx.compose.foundation.Canvas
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The concept's hero: words in many scripts stream into a slowly turning 3D glass prism and come
 * out the other side as Hindi, riding blue sound rings. Drawn on one Canvas with a tiny 3D
 * projection (no OpenGL), ~60 fps while visible, nothing at all when the screen is not shown.
 */
@Composable
fun PrismHero(
    sourceLabel: String,
    targetLabel: String,
    modifier: Modifier = Modifier,
) {
    val time by produceState(0f) {
        val start = androidx.compose.runtime.withFrameNanos { it }
        while (true) {
            androidx.compose.runtime.withFrameNanos { now -> value = (now - start) / 1_000_000_000f }
        }
    }
    val measurer = rememberTextMeasurer()
    val inGlyphs = remember { listOf("A", "あ", "中", "A", "あ", "中", "A", "中", "あ", "A") }
    val inColors = remember { listOf(Color.White, Color(0xFFFF9EC7), Color(0xFF8FB4FF), Color(0xFFBFD3FF), Color(0xFFFFB3D1)) }
    val outGlyphs = remember { listOf("अ", "हिं", "व", "व", "नी", "अ") }
    val inLayouts = remember {
        inGlyphs.mapIndexed { i, g ->
            measurer.measure(
                g,
                TextStyle(
                    color = Color.White,
                    fontSize = (14 + (i % 4) * 5).sp,
                    fontWeight = FontWeight.SemiBold,
                    shadow = Shadow(inColors[i % inColors.size].copy(alpha = 0.9f), blurRadius = 14f),
                ),
            )
        }
    }
    val outLayouts = remember {
        outGlyphs.mapIndexed { i, g ->
            measurer.measure(
                g,
                TextStyle(
                    color = Color(0xFFDDF4FF),
                    fontSize = (26 + (i % 3) * 6).sp,
                    fontFamily = Baloo,
                    fontWeight = FontWeight.ExtraBold,
                    shadow = Shadow(VdTokens.Cyan, blurRadius = 22f),
                ),
            )
        }
    }

    Box(
        modifier
            .fillMaxWidth()
            .height(210.dp)
            .clip26()
            .background(
                Brush.radialGradient(
                    listOf(Color(0xFF1B2D63), Color(0xFF0E1834), Color(0xFF0A1022)),
                ),
            )
            .border(1.dp, Brush.verticalGradient(listOf(Color(0x55A9C4FF), Color(0x22A9C4FF))), RoundedCornerShape(26.dp)),
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val w = size.width
            val h = size.height
            val cx = w * 0.5f
            val cy = h * 0.46f
            val prismLeft = Offset(cx - w * 0.11f, cy + h * 0.02f)
            val prismRight = Offset(cx + w * 0.10f, cy - h * 0.02f)

            drawInStreams(time, w, h, prismLeft)
            drawRings(time, Offset(w * 0.80f, cy), h)
            drawPlatform(Offset(cx, h * 0.80f), w)
            drawPrism(time, Offset(cx, cy), h * 0.62f)
            drawOutBeams(time, prismRight, Offset(w * 0.80f, cy), h)

            // glyphs flowing in from the left, converging on the prism
            inLayouts.forEachIndexed { i, lay ->
                val n = inLayouts.size
                val p = ((time * 0.16f) + i.toFloat() / n) % 1f
                val startY = h * (0.12f + 0.76f * ((i * 37) % 100) / 100f)
                val x = w * 0.04f + (prismLeft.x - w * 0.04f) * p
                val y = startY + (prismLeft.y - startY) * (p * p)
                val a = sin(PI.toFloat() * p).coerceIn(0f, 1f) * (1f - p * 0.35f)
                drawGlyph(lay, Offset(x - lay.size.width / 2f, y - lay.size.height / 2f), a)
            }
            // Hindi glyphs floating on the rings to the right
            val spots = listOf(
                Offset(0.68f, 0.20f), Offset(0.62f, 0.44f), Offset(0.84f, 0.36f),
                Offset(0.64f, 0.66f), Offset(0.78f, 0.62f), Offset(0.74f, 0.86f),
            )
            outLayouts.forEachIndexed { i, lay ->
                val s = spots[i]
                val bob = sin(time * 1.6f + i * 1.3f) * h * 0.025f
                val a = 0.75f + 0.25f * sin(time * 2.1f + i)
                drawGlyph(lay, Offset(w * s.x - lay.size.width / 2f, h * s.y - lay.size.height / 2f + bob), a)
            }
        }
        LivePill(sourceLabel, targetLabel, Modifier.align(Alignment.BottomCenter).padding(bottom = 12.dp))
    }
}

private fun Modifier.clip26(): Modifier = this.then(Modifier.clipShape(RoundedCornerShape(26.dp)))
private fun Modifier.clipShape(shape: androidx.compose.ui.graphics.Shape): Modifier =
    androidx.compose.ui.draw.clip(this, shape)

@Composable
private fun LivePill(sourceLabel: String, targetLabel: String, modifier: Modifier = Modifier) {
    Box(
        modifier
            .background(Color(0xCC0E1530), RoundedCornerShape(50))
            .border(
                1.2.dp,
                Brush.horizontalGradient(listOf(Color(0xFF6E8BFF), Color(0xFFB98CFF), Color(0xFFFF8A9E))),
                RoundedCornerShape(50),
            )
            .padding(horizontal = 16.dp, vertical = 5.dp),
    ) {
        Text("$sourceLabel → $targetLabel • लाइव", style = MaterialTheme.typography.labelLarge, color = VdTokens.Text)
    }
}

private fun DrawScope.drawGlyph(lay: TextLayoutResult, at: Offset, alpha: Float) {
    if (alpha <= 0.02f) return
    drawText(lay, topLeft = at, alpha = alpha.coerceIn(0f, 1f))
}

private fun DrawScope.drawInStreams(t: Float, w: Float, h: Float, target: Offset) {
    val cols = listOf(Color(0xFFFF8FB8), Color(0xFF8FB4FF), Color.White, Color(0xFFFFC08F), Color(0xFF7FE3FF))
    for (i in 0 until 9) {
        val y0 = h * (0.15f + i * 0.085f)
        val path = Path().apply {
            moveTo(w * 0.02f, y0)
            quadraticBezierTo(w * 0.22f, y0 + (target.y - y0) * 0.35f, target.x, target.y)
        }
        val shimmer = 0.10f + 0.10f * sin(t * 2.2f + i)
        drawPath(
            path,
            Brush.horizontalGradient(listOf(Color.Transparent, cols[i % cols.size].copy(alpha = shimmer + 0.12f)), startX = w * 0.02f, endX = target.x),
            style = Stroke(width = 1.4f, cap = StrokeCap.Round),
        )
    }
    // sparkles
    for (i in 0 until 18) {
        val p = ((t * 0.22f) + i / 18f) % 1f
        val y0 = h * (0.1f + ((i * 53) % 80) / 100f)
        val x = w * 0.02f + (target.x - w * 0.02f) * p
        val y = y0 + (target.y - y0) * p * p
        drawCircle(cols[i % cols.size].copy(alpha = 0.7f * sin(PI.toFloat() * p)), radius = 1.6f + (i % 3), center = Offset(x, y))
    }
}

private fun DrawScope.drawRings(t: Float, c: Offset, h: Float) {
    val gap = h * 0.11f
    val shift = (t * gap * 0.55f) % gap
    for (k in 0 until 6) {
        val r = h * 0.10f + k * gap + shift
        val a = (1f - r / (h * 0.78f)).coerceIn(0f, 1f)
        drawOval(
            color = Color(0xFF3F8BFF).copy(alpha = 0.55f * a),
            topLeft = Offset(c.x - r * 0.62f, c.y - r),
            size = Size(r * 1.24f, r * 2f),
            style = Stroke(width = 2.2f),
        )
        drawOval(
            color = VdTokens.Cyan.copy(alpha = 0.12f * a),
            topLeft = Offset(c.x - r * 0.62f - 3f, c.y - r - 3f),
            size = Size(r * 1.24f + 6f, r * 2f + 6f),
            style = Stroke(width = 7f),
        )
    }
}

private fun DrawScope.drawPlatform(c: Offset, w: Float) {
    drawOval(
        Brush.radialGradient(listOf(Color(0x664F86FF), Color(0x00274A9E)), center = c, radius = w * 0.30f),
        topLeft = Offset(c.x - w * 0.30f, c.y - w * 0.035f),
        size = Size(w * 0.60f, w * 0.07f),
    )
    drawOval(
        Color(0xAA5C93FF),
        topLeft = Offset(c.x - w * 0.22f, c.y - w * 0.02f),
        size = Size(w * 0.44f, w * 0.04f),
        style = Stroke(width = 1.6f),
    )
}

private fun DrawScope.drawOutBeams(t: Float, from: Offset, to: Offset, h: Float) {
    val rainbow = listOf(Color(0xFFFF6B9A), Color(0xFFFFC56B), Color(0xFF7CFFB2), Color(0xFF6BC6FF), Color(0xFF7D7BFF))
    rainbow.forEachIndexed { i, col ->
        val spread = (i - 2) * h * 0.06f
        val path = Path().apply {
            moveTo(from.x, from.y)
            quadraticBezierTo((from.x + to.x) / 2f, from.y + spread * 0.5f, to.x - h * 0.15f, to.y + spread)
        }
        val a = 0.35f + 0.15f * sin(t * 3f + i)
        drawPath(path, Brush.horizontalGradient(listOf(col.copy(alpha = a), Color(0xFF3F8BFF).copy(alpha = 0.05f)), startX = from.x, endX = to.x), style = Stroke(width = 2.4f, cap = StrokeCap.Round))
    }
}

/** A triangular glass prism turning slowly in 3D, with a triangular window ("A") through it. */
private fun DrawScope.drawPrism(t: Float, c: Offset, height: Float) {
    val side = height / (sqrt(3f) / 2f) * 0.86f
    val tri = { s: Float ->
        val hh = s * sqrt(3f) / 2f
        listOf(Triple(0f, -hh * 2f / 3f, 0f), Triple(-s / 2f, hh / 3f, 0f), Triple(s / 2f, hh / 3f, 0f))
    }
    val depth = side * 0.36f
    val yaw = 0.55f * sin(t * 0.45f) + 0.25f
    val pitch = -0.18f + 0.05f * sin(t * 0.7f)
    val outer = tri(side)
    val inner = tri(side * 0.42f).map { Triple(it.first, it.second + side * 0.06f, it.third) }

    fun rot(p: Triple<Float, Float, Float>, z: Float): Triple<Float, Float, Float> {
        val x0 = p.first; val y0 = p.second; val z0 = z
        val x1 = x0 * cos(yaw) + z0 * sin(yaw)
        val z1 = -x0 * sin(yaw) + z0 * cos(yaw)
        val y2 = y0 * cos(pitch) - z1 * sin(pitch)
        val z2 = y0 * sin(pitch) + z1 * cos(pitch)
        return Triple(x1, y2, z2)
    }
    val f = height * 3.2f
    fun proj(p: Triple<Float, Float, Float>): Offset {
        val k = f / (f + p.third)
        return Offset(c.x + p.first * k, c.y + p.second * k)
    }

    val front = outer.map { rot(it, -depth / 2f) }
    val back = outer.map { rot(it, depth / 2f) }
    val frontIn = inner.map { rot(it, -depth / 2f) }

    data class Face(val pts: List<Triple<Float, Float, Float>>, val kind: Int)
    val faces = mutableListOf<Face>()
    faces += Face(back, 0)
    for (i in 0 until 3) {
        val j = (i + 1) % 3
        faces += Face(listOf(front[i], front[j], back[j], back[i]), 1 + i)
    }
    faces += Face(front, 9)
    faces.sortByDescending { f2 -> f2.pts.map { it.third }.average() }

    // glow behind the prism
    drawCircle(Brush.radialGradient(listOf(Color(0x553D7BFF), Color.Transparent), center = c, radius = height * 0.9f), radius = height * 0.9f, center = c)

    for (face in faces) {
        val pts = face.pts.map { proj(it) }
        val path = Path().apply {
            moveTo(pts[0].x, pts[0].y)
            for (k in 1 until pts.size) lineTo(pts[k].x, pts[k].y)
            close()
        }
        val avgZ = face.pts.map { it.third }.average().toFloat()
        val light = (0.5f - avgZ / (depth * 2f)).coerceIn(0.15f, 1f)
        val fill = when (face.kind) {
            9 -> Brush.linearGradient(listOf(Color.White.copy(alpha = 0.16f * light + 0.06f), Color(0xFF9FC3FF).copy(alpha = 0.10f), Color(0xFFFFB8E0).copy(alpha = 0.10f)), start = pts[0], end = pts[2])
            0 -> Brush.linearGradient(listOf(Color(0xFF6FA0FF).copy(alpha = 0.10f), Color(0xFFB98CFF).copy(alpha = 0.08f)), start = pts[0], end = pts[1])
            else -> Brush.linearGradient(listOf(Color.White.copy(alpha = 0.22f * light), Color(0xFF7FB2FF).copy(alpha = 0.12f * light), Color(0xFFFF9ED2).copy(alpha = 0.10f * light)), start = pts[0], end = pts[2])
        }
        drawPath(path, fill)
        drawPath(path, Color(0xFF9FC6FF).copy(alpha = 0.22f), style = Stroke(width = 7f))
        drawPath(path, Color.White.copy(alpha = 0.55f + 0.35f * light), style = Stroke(width = 2f))
    }

    // the triangular window through the front face, with a refraction rainbow inside it
    val win = frontIn.map { proj(it) }
    val winPath = Path().apply { moveTo(win[0].x, win[0].y); lineTo(win[1].x, win[1].y); lineTo(win[2].x, win[2].y); close() }
    drawPath(winPath, Color(0xFF0B1430).copy(alpha = 0.75f))
    drawPath(
        winPath,
        Brush.linearGradient(
            listOf(Color(0x00FF6B9A), Color(0x55FF6B9A), Color(0x55FFD36B), Color(0x557CFFB2), Color(0x556BC6FF), Color(0x00000000)),
            start = win[1], end = win[2],
        ),
    )
    drawPath(winPath, Color.White.copy(alpha = 0.85f), style = Stroke(width = 2f))

    // a bright moving glint along the front edge
    val g = (t * 0.35f) % 1f
    val e0 = proj(front[1]); val e1 = proj(front[0])
    val gp = Offset(e0.x + (e1.x - e0.x) * g, e0.y + (e1.y - e0.y) * g)
    drawCircle(Brush.radialGradient(listOf(Color.White.copy(alpha = 0.9f), Color.Transparent), center = gp, radius = 18f), radius = 18f, center = gp)
}
