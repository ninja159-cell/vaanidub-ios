package com.vaanidub.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.graphics.RectF
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.webkit.WebView
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest
import kotlin.coroutines.coroutineContext
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

data class OcrRecognitionResult(
    val text: String,
    val confidence: Double,
    val detectedLanguage: String?,
)

/**
 * Unbundled Play-services ML Kit Text Recognition (Latin + Devanagari).
 * Falls back gracefully (sets [available] = false) when Google Play Services is absent or offline module fails.
 */
object MlKitOcr {
    @Volatile private var latinClient: TextRecognizer? = null
    @Volatile private var devanagariClient: TextRecognizer? = null
    @Volatile private var playServicesChecked = false
    @Volatile var available: Boolean = true
        private set

    fun checkAvailable(context: Context): Boolean {
        if (!playServicesChecked) {
            playServicesChecked = true
            val code = runCatching {
                GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context.applicationContext)
            }.getOrDefault(ConnectionResult.SERVICE_MISSING)
            available = code == ConnectionResult.SUCCESS
        }
        return available
    }

    @Synchronized
    private fun getLatin(): TextRecognizer {
        return latinClient ?: TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS).also { latinClient = it }
    }

    @Synchronized
    private fun getDevanagari(): TextRecognizer {
        return devanagariClient ?: TextRecognition.getClient(DevanagariTextRecognizerOptions.Builder().build()).also {
            devanagariClient = it
        }
    }

    @Synchronized
    fun closeAll() {
        runCatching { latinClient?.close() }
        runCatching { devanagariClient?.close() }
        latinClient = null
        devanagariClient = null
    }

    suspend fun recognize(
        context: Context,
        bitmap: Bitmap,
        language: OCRLanguageOption,
    ): OcrRecognitionResult? = withContext(Dispatchers.Default) {
        if (!checkAvailable(context)) return@withContext null
        val image = InputImage.fromBitmap(bitmap, 0)
        val useDevanagariFirst = language == OCRLanguageOption.HI

        suspend fun runClient(client: TextRecognizer): Text? {
            return try {
                client.process(image).await()
            } catch (e: Throwable) {
                val msg = (e.message ?: "").lowercase()
                if ("play services" in msg || "service_missing" in msg || "unavailable" in msg || "module" in msg) {
                    // Unbundled model unavailable (e.g. Play Services missing or first download offline)
                    if (client === latinClient) available = false
                }
                null
            }
        }

        val firstText = if (useDevanagariFirst) runClient(getDevanagari()) else runClient(getLatin())
        var parsed = firstText?.let { extractCleaned(it, language) }

        // In AUTO mode, if Latin returned nothing plausible, try Devanagari recognizer as well.
        if (parsed == null && language == OCRLanguageOption.AUTO && available) {
            parsed = runClient(getDevanagari())?.let { extractCleaned(it, language) }
        } else if (parsed == null && language == OCRLanguageOption.HI && available) {
            // Fallback to Latin if Hindi frame actually had English subtitles
            parsed = runClient(getLatin())?.let { extractCleaned(it, language) }
        }
        parsed
    }

    private fun extractCleaned(result: Text, language: OCRLanguageOption): OcrRecognitionResult? {
        val boxLines = ArrayList<OCRBoxLine>()
        var confSum = 0.0
        var confCount = 0

        for (block in result.textBlocks) {
            for (line in block.lines) {
                val raw = line.text.trim()
                if (raw.isEmpty()) continue
                val box = line.boundingBox ?: Rect(0, 0, 10, 10)
                val words = line.elements.mapNotNull { el ->
                    val wt = el.text.trim()
                    if (wt.isEmpty()) return@mapNotNull null
                    val eb = el.boundingBox
                    OCRBoxWord(
                        text = wt,
                        x = (eb?.left ?: box.left).toDouble(),
                        w = (eb?.width() ?: 8).toDouble(),
                    )
                }.takeIf { it.isNotEmpty() }
                boxLines.add(
                    OCRBoxLine(
                        text = raw,
                        x = box.left.toDouble(),
                        y = box.top.toDouble(),
                        w = box.width().toDouble(),
                        h = max(1, box.height()).toDouble(),
                        words = words,
                    )
                )
                confSum += (line.confidence?.toDouble() ?: 0.85)
                confCount++
            }
        }
        if (boxLines.isEmpty()) return null
        val cleaned = OCRCore.cleanOcrText(boxLines)
        if (cleaned.isEmpty() || !OCRCore.isPlausibleSubtitle(cleaned, language.plausibilityCode)) return null
        val avgConf = if (confCount > 0) confSum / confCount else 0.85
        val inferred = if (language != OCRLanguageOption.AUTO) language.id else LangUtil.inferFromText(cleaned, "en")
        return OcrRecognitionResult(cleaned, avgConf, inferred)
    }
}

/** Per-file OCR cache in filesDir/ocr-cache (SHA-256 of size + mtime + head/mid/tail 64 KB + ocrLanguage). */
data class CachedOCRResult(
    val ocrLanguage: String,
    val detectedLanguage: String?,
    val duration: Double,
    val complete: Boolean,
    val cues: List<OCRCue>,
)

object OCRCache {
    private const val VERSION = 1

    private fun dir(context: Context): File = File(context.filesDir, "ocr-cache").apply { mkdirs() }

    private fun fingerprint(source: String, ocrLanguage: OCRLanguageOption): String? {
        val md = MessageDigest.getInstance("SHA-256")
        val f = File(source)
        if (f.isFile) {
            val size = f.length()
            val mtime = f.lastModified() / 1000L
            md.update("v$VERSION|${ocrLanguage.id}|$size|$mtime|".toByteArray())
            runCatching {
                RandomAccessFile(f, "r").use { raf ->
                    val sample = 65_536
                    val offsets = if (size <= sample * 3L) longArrayOf(0L)
                    else longArrayOf(0L, size / 2L, size - sample)
                    val buf = ByteArray(sample)
                    for (off in offsets) {
                        raf.seek(off)
                        val n = raf.read(buf)
                        if (n > 0) md.update(buf, 0, n)
                    }
                }
            }
        } else {
            md.update("v$VERSION|${ocrLanguage.id}|uri|$source".toByteArray())
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    fun load(context: Context, source: String, ocrLanguage: OCRLanguageOption): CachedOCRResult? {
        val key = fingerprint(source, ocrLanguage) ?: return null
        val file = File(dir(context), "$key.json")
        if (!file.isFile) return null
        return runCatching {
            val o = JSONObject(file.readText())
            if (o.optInt("version") != VERSION) return null
            val arr = o.optJSONArray("cues") ?: return null
            val cues = ArrayList<OCRCue>(arr.length())
            for (i in 0 until arr.length()) {
                val c = arr.optJSONObject(i) ?: continue
                cues.add(
                    OCRCue(
                        start = c.optDouble("s"),
                        end = c.optDouble("e"),
                        text = c.optString("t"),
                        isTop = c.optBoolean("top", false),
                    )
                )
            }
            if (cues.isEmpty()) return null
            CachedOCRResult(
                ocrLanguage = o.optString("ocrLanguage"),
                detectedLanguage = o.optString("detectedLanguage").ifBlank { null },
                duration = o.optDouble("duration", 0.0),
                complete = o.optBoolean("complete", false),
                cues = cues,
            )
        }.getOrNull()
    }

    fun save(
        context: Context,
        source: String,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage: String?,
        duration: Double,
        complete: Boolean,
        cues: List<OCRCue>,
    ) {
        if (cues.isEmpty()) return
        val key = fingerprint(source, ocrLanguage) ?: return
        runCatching {
            val arr = JSONArray()
            for (c in cues) {
                arr.put(JSONObject().apply {
                    put("s", c.start)
                    put("e", c.end)
                    put("t", c.text)
                    if (c.isTop) put("top", true)
                })
            }
            val obj = JSONObject().apply {
                put("version", VERSION)
                put("ocrLanguage", ocrLanguage.id)
                if (detectedLanguage != null) put("detectedLanguage", detectedLanguage)
                put("duration", duration)
                put("complete", complete)
                put("cues", arr)
            }
            val target = File(dir(context), "$key.json")
            val tmp = File(target.path + ".tmp")
            tmp.writeText(obj.toString())
            tmp.renameTo(target)
        }
    }
}

/** Thread-safe playhead/seek anchor for ahead-of-playback OCR scanning. */
class OCRScanAnchor {
    @Volatile private var playhead: Double = 0.0
    @Volatile private var seekRequest: Double? = null

    fun updatePlayhead(t: Double) { playhead = max(0.0, t) }

    fun requestSeek(t: Double) {
        val c = max(0.0, t)
        playhead = c
        seekRequest = c
    }

    @Synchronized
    fun consumeSeekRequest(): Double? {
        val r = seekRequest
        seekRequest = null
        return r
    }

    fun currentPlayhead(): Double = playhead
}

/** Bitmap helpers for band cropping and overlay masking. */
object OcrBitmapUtil {
    fun cropBand(src: Bitmap, topFraction: Double, heightFraction: Double): Bitmap? {
        val w = src.width
        val h = src.height
        if (w < 16 || h < 16) return null
        val y0 = floor(h * topFraction).toInt().coerceIn(0, h - 1)
        val bh = ceil(h * heightFraction).toInt().coerceIn(8, h - y0)
        return runCatching { Bitmap.createBitmap(src, 0, y0, w, bh) }.getOrNull()
    }

    fun extractArgb(bmp: Bitmap): IntArray {
        val out = IntArray(bmp.width * bmp.height)
        bmp.getPixels(out, 0, bmp.width, 0, 0, bmp.width, bmp.height)
        return out
    }

    /** Neutralizes our own overlay rects to mid-gray (110) so OCR never reads our captions or orb. */
    fun maskOutRects(rects: List<RectF>, argb: IntArray, w: Int, h: Int) {
        if (rects.isEmpty() || w <= 0 || h <= 0) return
        val gray = 0xFF6E6E6E.toInt()
        for (r in rects) {
            val x0 = floor(r.left.toDouble()).toInt().coerceIn(0, w - 1)
            val y0 = floor(r.top.toDouble()).toInt().coerceIn(0, h - 1)
            val x1 = ceil(r.right.toDouble()).toInt().coerceIn(0, w - 1)
            val y1 = ceil(r.bottom.toDouble()).toInt().coerceIn(0, h - 1)
            if (x0 > x1 || y0 > y1) continue
            for (y in y0..y1) {
                val off = y * w
                for (x in x0..x1) argb[off + x] = gray
            }
        }
    }

    fun cropRawRegion(argb: IntArray, w: Int, h: Int, rect: OCRRect, pad: Int = 12): Bitmap? {
        val x0 = max(0, rect.x - pad)
        val y0 = max(0, rect.y - pad)
        val x1 = min(w - 1, rect.x + rect.w - 1 + pad)
        val y1 = min(h - 1, rect.y + rect.h - 1 + pad)
        val cw = x1 - x0 + 1
        val ch = y1 - y0 + 1
        if (cw < 8 || ch < 8) return null
        val out = IntArray(cw * ch)
        for (y in 0 until ch) {
            System.arraycopy(argb, (y0 + y) * w + x0, out, y * cw, cw)
        }
        return Bitmap.createBitmap(out, cw, ch, Bitmap.Config.ARGB_8888)
    }

    fun setDataSource(retriever: MediaMetadataRetriever, context: Context, source: String) {
        if (source.startsWith("content://") || source.startsWith("file://")) {
            retriever.setDataSource(context, Uri.parse(source))
        } else {
            retriever.setDataSource(source)
        }
    }

    fun getScaledFrame(retriever: MediaMetadataRetriever, timeUs: Long, maxW: Int = 960, maxH: Int = 540): Bitmap? {
        return runCatching {
            if (Build.VERSION.SDK_INT >= 27) {
                retriever.getScaledFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST, maxW, maxH)
            } else {
                retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)?.let { bmp ->
                    if (bmp.width > maxW) {
                        val nh = max(1, (bmp.height * (maxW.toFloat() / bmp.width)).roundToInt())
                        val scaled = Bitmap.createScaledBitmap(bmp, maxW, nh, true)
                        if (scaled !== bmp) bmp.recycle()
                        scaled
                    } else bmp
                }
            }
        }.getOrNull()
    }
}

/**
 * Local video ahead-of-playback OCR pre-scanner using MediaMetadataRetriever (~4.5 fps),
 * checking bottom ~30% band + top ~20% band with mask + signature + OCRCueTracker.
 */
object LocalVideoOCRScanner {
    suspend fun probe(
        context: Context,
        source: String,
        ocrLanguage: OCRLanguageOption,
    ): Boolean = withContext(Dispatchers.Default) {
        if (!MlKitOcr.checkAvailable(context)) return@withContext false
        if (OCRCache.load(context, source, ocrLanguage) != null) return@withContext true

        val retriever = MediaMetadataRetriever()
        try {
            OcrBitmapUtil.setDataSource(retriever, context, source)
            val durMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val dur = durMs / 1000.0
            if (dur <= 0.4) return@withContext false

            val sampleTimes = buildProbeTimes(dur)
            var hits = 0
            var lastText = ""

            for (sec in sampleTimes) {
                coroutineContext.ensureActive()
                val frame = OcrBitmapUtil.getScaledFrame(retriever, (sec * 1_000_000L).toLong(), 960, 540) ?: continue
                try {
                    val band = OcrBitmapUtil.cropBand(frame, 0.70, 0.30) ?: continue
                    try {
                        val argb = OcrBitmapUtil.extractArgb(band)
                        val bw = band.width
                        val bh = band.height
                        val mask = OCRCore.buildTextMask(argb, bw, bh, frame.height, OCRMaskMode.OUTLINED)
                        OCRCore.cleanMaskRows(mask, max(6, bw / 130), max(6, bh / 35))
                        if (mask.count < max(32, (bw * bh) / 4200)) continue
                        val ocrBmp = OCRCore.maskToOcrBitmap(mask, argb) ?: continue
                        try {
                            val res = MlKitOcr.recognize(context, ocrBmp, ocrLanguage) ?: continue
                            val words = res.text.split(Regex("\\s+")).size
                            if (words >= 2 || OCRCore.containsCjk(res.text) || OCRCore.containsDevanagari(res.text)) {
                                if (lastText.isEmpty() || OCRCore.textSimilarity(res.text, lastText) < 0.72) {
                                    hits++
                                    lastText = res.text
                                } else if (dur < 25.0) {
                                    hits++
                                }
                                if (hits >= 2 || (dur < 18.0 && hits >= 1)) return@withContext true
                            }
                        } finally {
                            ocrBmp.recycle()
                        }
                    } finally {
                        band.recycle()
                    }
                } finally {
                    frame.recycle()
                }
            }
            hits >= 1 && dur < 25.0
        } catch (_: Throwable) {
            false
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun buildProbeTimes(duration: Double): List<Double> {
        val cap = min(duration - 0.2, 120.0)
        if (cap <= 0.3) return listOf(max(0.0, duration * 0.5))
        if (cap <= 20.0) {
            val out = ArrayList<Double>()
            var t = min(0.8, cap * 0.1)
            val step = max(0.8, cap / 12.0)
            while (t < cap) { out.add(t); t += step }
            return out
        }
        return listOf(1.5, 3.0, 5.5, 8.5, 12.0, 17.0, 24.0, 34.0, 48.0, 65.0, 85.0, 108.0).filter { it < cap }
    }

    data class ScanOutcome(
        val cues: List<OCRCue>,
        val detectedLanguage: String?,
        val completedFull: Boolean,
    )

    suspend fun scan(
        context: Context,
        source: String,
        providedDuration: Double,
        startTime: Double,
        ocrLanguage: OCRLanguageOption,
        anchor: OCRScanAnchor,
        imagePackets: List<SubtitlePacketTime>? = null,
        onProgress: suspend (newCues: List<OCRCue>, safeUntil: Double, detectedLang: String?) -> Unit,
    ): ScanOutcome = withContext(Dispatchers.Default) {
        if (!MlKitOcr.checkAvailable(context)) return@withContext ScanOutcome(emptyList(), null, false)

        val retriever = MediaMetadataRetriever()
        try {
            OcrBitmapUtil.setDataSource(retriever, context, source)
            val durMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val duration = if (durMs > 100L) durMs / 1000.0 else providedDuration
            if (duration <= 0.1) return@withContext ScanOutcome(emptyList(), null, false)

            val step = 0.22 // ~4.5 fps
            var t = startTime.coerceIn(0.0, max(0.0, duration - 0.05))
            var scannedFullFromZero = t <= 1.0
            var detectedLang: String? = null

            val bottomTracker = OCRCueTracker(minDur = 0.3, maxDur = 10.0, mergeSim = 0.72, sigThreshold = 0.16, isTopBand = false)
            val topTracker = OCRCueTracker(minDur = 0.3, maxDur = 10.0, mergeSim = 0.72, sigThreshold = 0.16, isTopBand = true)
            var emittedBottom = 0
            var emittedTop = 0
            var lastReportT = t
            var frameIdx = 0

            while (t <= duration) {
                coroutineContext.ensureActive()

                anchor.consumeSeekRequest()?.let { seekT ->
                    if (seekT > t + 3.0 || seekT < startTime - 2.0) {
                        bottomTracker.flush(t)
                        topTracker.flush(t)
                        bottomTracker.reset()
                        topTracker.reset()
                        emittedBottom = 0
                        emittedTop = 0
                        t = (seekT - 0.8).coerceIn(0.0, max(0.0, duration - 0.05))
                        scannedFullFromZero = false
                        lastReportT = t
                    }
                }

                val frame = OcrBitmapUtil.getScaledFrame(retriever, (t * 1_000_000L).toLong(), 960, 540)
                if (frame != null) {
                    try {
                        val frameH = frame.height
                        // 1. Bottom ~30% band
                        OcrBitmapUtil.cropBand(frame, 0.70, 0.30)?.let { band ->
                            try {
                                val hit = processBand(context, band, frameH, t, bottomTracker, ocrLanguage)
                                if (detectedLang == null && hit != null) detectedLang = hit
                            } finally {
                                band.recycle()
                            }
                        }
                        // 2. Top ~20% band (every 2nd frame)
                        if (frameIdx % 2 == 0) {
                            OcrBitmapUtil.cropBand(frame, 0.0, 0.20)?.let { band ->
                                try {
                                    val hit = processBand(context, band, frameH, t, topTracker, ocrLanguage)
                                    if (detectedLang == null && hit != null) detectedLang = hit
                                } finally {
                                    band.recycle()
                                }
                            }
                        }
                    } finally {
                        frame.recycle()
                    }
                }

                val pending = ArrayList<OCRCue>()
                if (bottomTracker.cues.size > emittedBottom) {
                    pending.addAll(bottomTracker.cues.subList(emittedBottom, bottomTracker.cues.size))
                    emittedBottom = bottomTracker.cues.size
                }
                if (topTracker.cues.size > emittedTop) {
                    val newTops = topTracker.cues.subList(emittedTop, topTracker.cues.size)
                    emittedTop = topTracker.cues.size
                    for (tc in newTops) {
                        val overlaps = bottomTracker.cues.any { b -> b.start < tc.end - 0.1 && tc.start < b.end - 0.1 }
                        if (!overlaps && !bottomTracker.hasActiveCue) pending.add(tc)
                    }
                }

                val safeT = bottomTracker.safeUntil(t)
                if (pending.isNotEmpty() || t - lastReportT >= 1.2) {
                    val batch = if (!imagePackets.isNullOrEmpty() && pending.isNotEmpty()) {
                        OCRCore.snapCuesToPackets(pending, imagePackets)
                    } else pending
                    lastReportT = t
                    onProgress(batch.sortedBy { it.start }, safeT, detectedLang)
                }

                // Gentle thermal/battery pacing once >75 s ahead of playhead
                if (t > anchor.currentPlayhead() + 75.0) {
                    delay(15)
                } else if (frameIdx % 6 == 0) {
                    yield()
                }
                t += step
                frameIdx++
            }

            bottomTracker.flush(duration)
            topTracker.flush(duration)

            val tail = ArrayList<OCRCue>()
            if (bottomTracker.cues.size > emittedBottom) {
                tail.addAll(bottomTracker.cues.subList(emittedBottom, bottomTracker.cues.size))
            }
            if (topTracker.cues.size > emittedTop) {
                for (tc in topTracker.cues.subList(emittedTop, topTracker.cues.size)) {
                    val overlaps = bottomTracker.cues.any { b -> b.start < tc.end - 0.1 && tc.start < b.end - 0.1 }
                    if (!overlaps) tail.add(tc)
                }
            }
            val snappedTail = if (!imagePackets.isNullOrEmpty() && tail.isNotEmpty()) {
                OCRCore.snapCuesToPackets(tail, imagePackets)
            } else tail
            onProgress(snappedTail.sortedBy { it.start }, duration + 1.0, detectedLang)

            var merged = OCRCore.mergeBandCues(bottomTracker.cues, topTracker.cues)
            if (!imagePackets.isNullOrEmpty()) merged = OCRCore.snapCuesToPackets(merged, imagePackets)
            if (scannedFullFromZero && merged.isNotEmpty()) {
                OCRCache.save(context, source, ocrLanguage, detectedLang, duration, true, merged)
            }
            ScanOutcome(merged, detectedLang, scannedFullFromZero)
        } finally {
            runCatching { retriever.release() }
        }
    }

    private suspend fun processBand(
        context: Context,
        band: Bitmap,
        fullFrameH: Int,
        t: Double,
        tracker: OCRCueTracker,
        ocrLanguage: OCRLanguageOption,
    ): String? {
        val bw = band.width
        val bh = band.height
        val argb = OcrBitmapUtil.extractArgb(band)
        val mask = OCRCore.buildTextMask(argb, bw, bh, fullFrameH, OCRMaskMode.OUTLINED)
        OCRCore.cleanMaskRows(mask, max(6, bw / 130), max(6, bh / 35))

        val minPixels = max(28, (bw * bh) / 4500)
        if (mask.count < minPixels) {
            tracker.gap(t)
            return null
        }
        val sig = OCRCore.maskSignature(mask, 8)
        if (tracker.sameAsCurrent(sig)) {
            tracker.extend(t, sig)
            return null
        }
        if (tracker.sameAsJunk(sig)) {
            tracker.gap(t, junkSig = sig)
            return null
        }

        var result: OcrRecognitionResult? = null
        OCRCore.maskToOcrBitmap(mask, argb)?.let { ocrBmp ->
            try {
                result = MlKitOcr.recognize(context, ocrBmp, ocrLanguage)
            } finally {
                ocrBmp.recycle()
            }
        }
        if (result == null) {
            mask.bbox?.let { bb ->
                OcrBitmapUtil.cropRawRegion(argb, bw, bh, bb, 12)?.let { rawCrop ->
                    try {
                        result = MlKitOcr.recognize(context, rawCrop, ocrLanguage)
                    } finally {
                        rawCrop.recycle()
                    }
                }
            }
        }

        val res = result
        return if (res != null) {
            tracker.text(t, res.text, sig, max(0.2, res.confidence))
            res.detectedLanguage
        } else {
            tracker.gap(t, junkSig = sig)
            null
        }
    }
}

/** Direct OCR on Media3 bitmap Cues (PGS / VobSub image subtitles -> exact timing). */
object PgsBitmapOCR {
    suspend fun recognizeBitmap(
        context: Context,
        bitmap: Bitmap,
        ocrLanguage: OCRLanguageOption,
    ): OcrRecognitionResult? = withContext(Dispatchers.Default) {
        if (!MlKitOcr.checkAvailable(context)) return@withContext null
        val safeBmp = if (bitmap.config == Bitmap.Config.ARGB_8888) bitmap
        else bitmap.copy(Bitmap.Config.ARGB_8888, false) ?: return@withContext null
        try {
            val w = safeBmp.width
            val h = safeBmp.height
            if (w < 8 || h < 8) return@withContext null
            val argb = OcrBitmapUtil.extractArgb(safeBmp)
            val mask = OCRCore.buildTextMask(argb, w, h, max(h, 480), OCRMaskMode.BRIGHT)
            OCRCore.cleanMaskRows(mask, minRowPixels = 4, minLineH = 5)

            var res: OcrRecognitionResult? = null
            if (mask.count >= 16) {
                OCRCore.maskToOcrBitmap(mask, argb, pad = 16, minLinePx = 38)?.let { ocrBmp ->
                    try {
                        res = MlKitOcr.recognize(context, ocrBmp, ocrLanguage)
                    } finally {
                        ocrBmp.recycle()
                    }
                }
            }
            if (res == null) {
                res = MlKitOcr.recognize(context, safeBmp, ocrLanguage)
            }
            res
        } finally {
            if (safeBmp !== bitmap) safeBmp.recycle()
        }
    }
}

/** Live ~3 fps on-screen OCR emitter for WebView & YouTube (masks out our own caption/orb overlays). */
class LiveOCREmitter {
    private data class BandState(
        var lastSig: IntArray? = null,
        var lastText: String = "",
        var staticSince: Double? = null,
        var junkSig: IntArray? = null,
    )

    private val bottom = BandState()
    private val top = BandState()
    private val staticJunk = HashSet<String>()
    private val recentEmitted = ArrayList<Pair<String, Double>>()
    private var frameCounter = 0

    fun reset() {
        bottom.lastSig = null; bottom.lastText = ""; bottom.staticSince = null; bottom.junkSig = null
        top.lastSig = null; top.lastText = ""; top.staticSince = null; top.junkSig = null
        recentEmitted.clear()
        frameCounter = 0
    }

    suspend fun processBandBitmap(
        context: Context,
        bandBmp: Bitmap,
        fullVideoH: Int,
        t: Double,
        isTop: Boolean,
        ocrLanguage: OCRLanguageOption,
        excludedRects: List<RectF> = emptyList(),
    ): Pair<OCRCue?, String?> = withContext(Dispatchers.Default) {
        val bw = bandBmp.width
        val bh = bandBmp.height
        if (bw < 24 || bh < 12) return@withContext null to null
        val argb = OcrBitmapUtil.extractArgb(bandBmp)
        if (excludedRects.isNotEmpty()) {
            OcrBitmapUtil.maskOutRects(excludedRects, argb, bw, bh)
        }
        val mask = OCRCore.buildTextMask(argb, bw, bh, fullVideoH, OCRMaskMode.OUTLINED)
        OCRCore.cleanMaskRows(mask, max(6, bw / 130), max(6, bh / 35))

        val state = if (isTop) top else bottom
        val minPixels = max(28, (bw * bh) / 4500)
        if (mask.count < minPixels) {
            state.lastSig = null; state.lastText = ""; state.staticSince = null; state.junkSig = null
            return@withContext null to null
        }

        val sig = OCRCore.maskSignature(mask, 8)
        if (state.lastSig != null && OCRCore.sigDiff(sig, state.lastSig) < 0.16) {
            val since = state.staticSince
            if (since != null && t - since > 10.0 && state.lastText.isNotEmpty()) {
                val n = OCRCore.normForCompare(state.lastText)
                if (n.isNotEmpty()) staticJunk.add(n)
            }
            return@withContext null to null
        }
        if (state.junkSig != null && OCRCore.sigDiff(sig, state.junkSig) < 0.16) {
            return@withContext null to null
        }

        var ocrRes: OcrRecognitionResult? = null
        OCRCore.maskToOcrBitmap(mask, argb)?.let { ocrBmp ->
            try {
                ocrRes = MlKitOcr.recognize(context, ocrBmp, ocrLanguage)
            } finally {
                ocrBmp.recycle()
            }
        }
        if (ocrRes == null) {
            mask.bbox?.let { bb ->
                OcrBitmapUtil.cropRawRegion(argb, bw, bh, bb, 12)?.let { rawCrop ->
                    try {
                        ocrRes = MlKitOcr.recognize(context, rawCrop, ocrLanguage)
                    } finally {
                        rawCrop.recycle()
                    }
                }
            }
        }

        val res = ocrRes ?: run {
            state.junkSig = sig; state.lastSig = null; state.lastText = ""; state.staticSince = null
            return@withContext null to null
        }

        if (isTop) {
            val words = res.text.split(Regex("\\s+")).filter { it.isNotEmpty() }
            if (words.size < 2 && !OCRCore.containsCjk(res.text)) {
                state.junkSig = sig
                return@withContext null to null
            }
        }

        val norm = OCRCore.normForCompare(res.text)
        if (norm.isNotEmpty() && norm in staticJunk) {
            state.junkSig = sig
            return@withContext null to null
        }

        state.junkSig = null
        state.lastSig = sig
        if (state.lastText.isNotEmpty() && OCRCore.textSimilarity(res.text, state.lastText) >= 0.72) {
            val since = state.staticSince
            if (since != null && t - since > 10.0 && norm.isNotEmpty()) staticJunk.add(norm)
            return@withContext null to res.detectedLanguage
        }

        state.lastText = res.text
        state.staticSince = t

        recentEmitted.removeAll { abs(t - it.second) >= 3.0 }
        if (recentEmitted.any { OCRCore.textSimilarity(it.first, res.text) >= 0.78 }) {
            return@withContext null to res.detectedLanguage
        }
        recentEmitted.add(res.text to t)

        val estDur = max(2.0, res.text.length / 13.0)
        OCRCue(t, t + estDur, res.text, isTop) to res.detectedLanguage
    }

    /** Captures a horizontal band of the `<video>` rect from an Android WebView (must be called on Main). */
    fun captureWebViewBand(
        webView: WebView,
        videoRectCss: RectF,
        overlayRectsCss: List<RectF>,
        topFraction: Double,
        heightFraction: Double,
    ): Triple<Bitmap, Int, List<RectF>>? {
        if (webView.width < 60 || webView.height < 60) return null
        val density = webView.resources.displayMetrics.density
        val vx = videoRectCss.left * density
        val vy = videoRectCss.top * density
        val vw = videoRectCss.width() * density
        val vh = videoRectCss.height() * density
        if (vw < 80f || vh < 60f) return null

        val bandLeft = vx.coerceIn(0f, webView.width.toFloat())
        val bandTop = (vy + vh * topFraction.toFloat()).coerceIn(0f, webView.height.toFloat())
        val bandRight = (vx + vw).coerceIn(bandLeft, webView.width.toFloat())
        val bandBottom = (bandTop + vh * heightFraction.toFloat()).coerceIn(bandTop, webView.height.toFloat())
        val cw = (bandRight - bandLeft).roundToInt()
        val ch = (bandBottom - bandTop).roundToInt()
        if (cw < 48 || ch < 16) return null

        val targetW = min(720, cw)
        val scale = targetW.toFloat() / cw.toFloat()
        val targetH = max(16, (ch * scale).roundToInt())

        val bmp = Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        canvas.scale(scale, scale)
        canvas.translate(-bandLeft - webView.scrollX, -bandTop - webView.scrollY)
        webView.draw(canvas)

        val mappedOverlays = ArrayList<RectF>()
        for (ov in overlayRectsCss) {
            val ox0 = ov.left * density
            val oy0 = ov.top * density
            val ox1 = ov.right * density
            val oy1 = ov.bottom * density
            val ix0 = max(ox0, bandLeft)
            val iy0 = max(oy0, bandTop)
            val ix1 = min(ox1, bandRight)
            val iy1 = min(oy1, bandBottom)
            if (ix1 > ix0 && iy1 > iy0) {
                mappedOverlays.add(
                    RectF(
                        (ix0 - bandLeft) * scale,
                        (iy0 - bandTop) * scale,
                        (ix1 - bandLeft) * scale,
                        (iy1 - bandTop) * scale,
                    )
                )
            }
        }
        val fullVideoH = max(targetH, (vh * scale).roundToInt())
        return Triple(bmp, fullVideoH, mappedOverlays)
    }

    fun nextFrameIndex(): Int = ++frameCounter
}
