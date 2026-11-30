package com.vaanidub.app

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat as AndroidMediaFormat
import android.media.MediaMuxer
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import kotlin.coroutines.coroutineContext

enum class YouTubeDownloadMode(
    val title: String,
    val subtitle: String,
    val icon: ImageVector,
) {
    VIDEO_AUDIO_MUXED(
        "वीडियो + ऑडियो (एक फ़ाइल)",
        "एक ही MP4 फ़ाइल में वीडियो और आवाज़",
        Icons.Filled.Movie,
    ),
    VIDEO_ONLY(
        "सिर्फ़ वीडियो",
        "बिना आवाज़ के सिर्फ़ वीडियो MP4",
        Icons.Filled.Videocam,
    ),
    AUDIO_ONLY(
        "सिर्फ़ ऑडियो (m4a)",
        "सिर्फ़ ऑडियो फ़ाइल (.m4a)",
        Icons.Filled.Audiotrack,
    ),
    SEPARATE_FILES(
        "वीडियो और ऑडियो अलग-अलग",
        "वीडियो (.mp4) और ऑडियो (.m4a) दो अलग फ़ाइलें",
        Icons.Filled.Layers,
    ),
}

enum class YouTubeQualityOption(val title: String, val maxHeight: Int) {
    P360("360p", 360),
    P720("720p", 720),
    P1080("1080p", 1080),
    BEST("सर्वश्रेष्ठ", 4320),
}

data class YouTubeStreamFormat(
    val itag: Int,
    val url: String,
    val mimeType: String,
    val codecs: String,
    val width: Int,
    val height: Int,
    val bitrate: Int,
    val contentLength: Long,
    val isProgressive: Boolean,
    val isVideo: Boolean,
    val isAudio: Boolean,
) {
    val isMp4: Boolean get() = mimeType.contains("mp4", ignoreCase = true)
    val isH264: Boolean get() = codecs.contains("avc1", ignoreCase = true)
    val isAac: Boolean get() = codecs.contains("mp4a", ignoreCase = true)
}

data class YouTubeVideoInfo(
    val videoId: String,
    val title: String,
    val author: String,
    val durationSeconds: Int,
    val progressiveStreams: List<YouTubeStreamFormat>,
    val videoStreams: List<YouTubeStreamFormat>,
    val audioStreams: List<YouTubeStreamFormat>,
    val userAgent: String,
)

object YouTubeExtractor {
    private data class ClientSpec(
        val userAgent: String,
        val clientJson: JSONObject,
    )

    private fun clients(): List<ClientSpec> = listOf(
        ClientSpec(
            userAgent = "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            clientJson = JSONObject().apply {
                put("clientName", "ANDROID_VR")
                put("clientVersion", "1.60.19")
                put("deviceMake", "Oculus")
                put("deviceModel", "Quest 3")
                put("osName", "Android")
                put("osVersion", "12L")
                put("androidSdkVersion", 32)
                put("hl", "hi")
                put("gl", "IN")
            },
        ),
        ClientSpec(
            userAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            clientJson = JSONObject().apply {
                put("clientName", "IOS")
                put("clientVersion", "20.10.4")
                put("deviceMake", "Apple")
                put("deviceModel", "iPhone16,2")
                put("osName", "iPhone")
                put("osVersion", "18.3.2.22D82")
                put("hl", "hi")
                put("gl", "IN")
            },
        ),
        ClientSpec(
            userAgent = "com.google.android.youtube/20.10.38 (Linux; U; Android 15) gzip",
            clientJson = JSONObject().apply {
                put("clientName", "ANDROID")
                put("clientVersion", "20.10.38")
                put("androidSdkVersion", 35)
                put("hl", "hi")
                put("gl", "IN")
            },
        ),
    )

    suspend fun fetchInfo(videoId: String): YouTubeVideoInfo = withContext(Dispatchers.IO) {
        var lastBlockReason: String? = null
        val endpoint = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"

        for (spec in clients()) {
            coroutineContext.ensureActive()
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    doOutput = true
                    connectTimeout = 20_000
                    readTimeout = 25_000
                    setRequestProperty("Content-Type", "application/json")
                    setRequestProperty("User-Agent", spec.userAgent)
                    setRequestProperty("Origin", "https://www.youtube.com")
                }
                val payload = JSONObject().apply {
                    put("context", JSONObject().put("client", spec.clientJson))
                    put("videoId", videoId)
                    put("contentCheckOk", true)
                    put("racyCheckOk", true)
                }
                conn.outputStream.use { it.write(payload.toString().toByteArray(Charsets.UTF_8)) }

                val code = conn.responseCode
                if (code !in 200..299) {
                    lastBlockReason = "HTTP $code"
                    continue
                }
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                val root = JSONObject(body)

                val playability = root.optJSONObject("playabilityStatus")
                val status = playability?.optString("status") ?: ""
                if (status != "OK") {
                    val reason = playability?.optString("reason")?.takeIf { it.isNotBlank() }
                        ?: playability?.optJSONArray("messages")?.optString(0)?.takeIf { it.isNotBlank() }
                        ?: status
                    if (reason.isNotBlank()) lastBlockReason = reason
                    continue
                }

                val info = parsePlayerResponse(root, videoId, spec.userAgent)
                if (info != null && (info.progressiveStreams.isNotEmpty() || info.videoStreams.isNotEmpty() || info.audioStreams.isNotEmpty())) {
                    return@withContext info
                }
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                lastBlockReason = t.message
            } finally {
                runCatching { conn?.disconnect() }
            }
        }

        if (!lastBlockReason.isNullOrBlank()) {
            error("YouTube ने इस वीडियो का डाउनलोड ब्लॉक किया है ($lastBlockReason)। आप इसे YouTube डब प्लेयर में लाइव देख सकते हैं।")
        }
        error("YouTube से इस वीडियो के डाउनलोड योग्य फॉर्मैट नहीं मिले। कृपया YouTube डब प्लेयर में चलाकर देखें।")
    }

    private fun parsePlayerResponse(root: JSONObject, videoId: String, ua: String): YouTubeVideoInfo? {
        val details = root.optJSONObject("videoDetails")
        val title = details?.optString("title")?.trim().orEmpty().ifBlank { "YouTube-$videoId" }
        val author = details?.optString("author")?.trim().orEmpty()
        val durationSec = details?.optString("lengthSeconds")?.toIntOrNull() ?: 0

        val streaming = root.optJSONObject("streamingData") ?: return null
        val prog = parseFormatArray(streaming.optJSONArray("formats"), isProgressive = true)
        val adapt = parseFormatArray(streaming.optJSONArray("adaptiveFormats"), isProgressive = false)

        return YouTubeVideoInfo(
            videoId = videoId,
            title = title,
            author = author,
            durationSeconds = durationSec,
            progressiveStreams = prog,
            videoStreams = adapt.filter { it.isVideo && !it.isAudio },
            audioStreams = adapt.filter { it.isAudio && !it.isVideo },
            userAgent = ua,
        )
    }

    private fun parseFormatArray(arr: JSONArray?, isProgressive: Boolean): List<YouTubeStreamFormat> {
        if (arr == null) return emptyList()
        val out = ArrayList<YouTubeStreamFormat>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val url = o.optString("url")
            if (url.isBlank()) continue
            val fullMime = o.optString("mimeType")
            val parts = fullMime.split(';', limit = 2)
            val mime = parts.firstOrNull()?.trim()?.lowercase() ?: ""
            val codecs = parts.getOrNull(1) ?: ""
            val isVideo = mime.startsWith("video/")
            val isAudio = mime.startsWith("audio/") || isProgressive
            out.add(
                YouTubeStreamFormat(
                    itag = o.optInt("itag", 0),
                    url = url,
                    mimeType = mime,
                    codecs = codecs,
                    width = o.optInt("width", 0),
                    height = o.optInt("height", 0),
                    bitrate = o.optInt("bitrate", o.optInt("averageBitrate", 0)),
                    contentLength = o.optString("contentLength").toLongOrNull() ?: o.optLong("contentLength", -1L),
                    isProgressive = isProgressive,
                    isVideo = isVideo,
                    isAudio = isAudio,
                )
            )
        }
        return out
    }

    fun pickProgressive(info: YouTubeVideoInfo, quality: YouTubeQualityOption): YouTubeStreamFormat? {
        val mp4 = info.progressiveStreams.filter { it.isMp4 }
        val pool = mp4.ifEmpty { info.progressiveStreams }
        if (pool.isEmpty()) return null
        val capped = if (quality == YouTubeQualityOption.BEST) pool else pool.filter { it.height <= quality.maxHeight }.ifEmpty { pool }
        return capped.maxWithOrNull(compareBy<YouTubeStreamFormat> { it.height }.thenBy { it.bitrate })
    }

    fun pickAdaptiveVideo(info: YouTubeVideoInfo, quality: YouTubeQualityOption): YouTubeStreamFormat? {
        // Prefer MP4 H.264 (avc1) for universal Android MediaMuxer + ExoPlayer compatibility
        val h264 = info.videoStreams.filter { it.isMp4 && it.isH264 }
        val mp4 = info.videoStreams.filter { it.isMp4 }
        val pool = h264.ifEmpty { mp4.ifEmpty { info.videoStreams } }
        if (pool.isEmpty()) return null
        val capped = pool.filter { it.height <= quality.maxHeight }.ifEmpty { pool }
        return capped.maxWithOrNull(compareBy<YouTubeStreamFormat> { it.height }.thenBy { it.bitrate })
    }

    fun pickAudio(info: YouTubeVideoInfo): YouTubeStreamFormat? {
        val aac = info.audioStreams.filter { it.isMp4 && it.isAac }
        val mp4 = info.audioStreams.filter { it.isMp4 }
        val pool = aac.ifEmpty { mp4.ifEmpty { info.audioStreams } }
        return pool.maxByOrNull { it.bitrate }
    }

    fun sanitizedStem(raw: String): String {
        val cleaned = raw
            .replace(Regex("[^\\p{L}\\p{N}._\\- ]+"), " ")
            .replace(Regex("\\s+"), " ")
            .trim()
        return cleaned.ifBlank { "YouTube-Video" }.take(56)
    }
}

/** On-device zero-reencode MP4 muxer combining adaptive video (.mp4) + audio (.m4a) using Android MediaMuxer. */
object YouTubeMediaMuxer {
    suspend fun mux(videoFile: File, audioFile: File, outputFile: File) = withContext(Dispatchers.IO) {
        val videoExtractor = MediaExtractor()
        val audioExtractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        var started = false
        try {
            videoExtractor.setDataSource(videoFile.absolutePath)
            audioExtractor.setDataSource(audioFile.absolutePath)

            val vTrackIdx = findTrack(videoExtractor, "video/")
                ?: error("वीडियो ट्रैक नहीं मिला।")
            val aTrackIdx = findTrack(audioExtractor, "audio/")
                ?: error("ऑडियो ट्रैक नहीं मिला।")

            videoExtractor.selectTrack(vTrackIdx)
            audioExtractor.selectTrack(aTrackIdx)

            val vFormat = videoExtractor.getTrackFormat(vTrackIdx)
            val aFormat = audioExtractor.getTrackFormat(aTrackIdx)

            if (outputFile.exists()) outputFile.delete()
            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            if (vFormat.containsKey(AndroidMediaFormat.KEY_ROTATION)) {
                runCatching { muxer.setOrientationHint(vFormat.getInteger(AndroidMediaFormat.KEY_ROTATION)) }
            }
            val outV = muxer.addTrack(vFormat)
            val outA = muxer.addTrack(aFormat)
            muxer.start()
            started = true

            val buffer = ByteBuffer.allocate(1024 * 1024)
            val info = MediaCodec.BufferInfo()

            copySamples(videoExtractor, muxer, outV, buffer, info)
            copySamples(audioExtractor, muxer, outA, buffer, info)
        } finally {
            runCatching { videoExtractor.release() }
            runCatching { audioExtractor.release() }
            if (muxer != null) {
                if (started) runCatching { muxer.stop() }
                runCatching { muxer.release() }
            }
        }
    }

    private fun findTrack(extractor: MediaExtractor, mimePrefix: String): Int? {
        for (i in 0 until extractor.trackCount) {
            val fmt = extractor.getTrackFormat(i)
            val mime = fmt.getString(AndroidMediaFormat.KEY_MIME) ?: ""
            if (mime.startsWith(mimePrefix)) return i
        }
        return null
    }

    private suspend fun copySamples(
        extractor: MediaExtractor,
        muxer: MediaMuxer,
        outTrack: Int,
        buffer: ByteBuffer,
        info: MediaCodec.BufferInfo,
    ) {
        while (true) {
            coroutineContext.ensureActive()
            buffer.clear()
            val sampleSize = extractor.readSampleData(buffer, 0)
            if (sampleSize < 0) break
            info.offset = 0
            info.size = sampleSize
            info.presentationTimeUs = extractor.sampleTime.coerceAtLeast(0L)
            info.flags = extractor.sampleFlags
            muxer.writeSampleData(outTrack, buffer, info)
            if (!extractor.advance()) break
        }
    }
}

private suspend fun downloadStreamToFile(
    urlStr: String,
    expectedBytes: Long,
    userAgent: String,
    dest: File,
    onProgress: (Float) -> Unit,
) = withContext(Dispatchers.IO) {
    val part = File(dest.absolutePath + ".part")
    if (part.exists()) part.delete()
    var conn: HttpURLConnection? = null
    try {
        var cur = urlStr
        var hops = 0
        while (true) {
            val c = (URL(cur).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = true
                connectTimeout = 25_000
                readTimeout = 60_000
                setRequestProperty("User-Agent", userAgent)
                setRequestProperty("Referer", "https://www.youtube.com/")
            }
            val code = c.responseCode
            if (code in 300..399 && hops++ < 6) {
                val loc = c.getHeaderField("Location") ?: break
                c.disconnect()
                cur = URL(URL(cur), loc).toString()
            } else {
                conn = c
                break
            }
        }
        val activeConn = conn ?: error("कनेक्शन नहीं बना।")
        if (activeConn.responseCode !in 200..299) {
            error("YouTube ने अनुरोध अस्वीकार किया (HTTP ${activeConn.responseCode})")
        }
        val total = activeConn.contentLengthLong.takeIf { it > 0L } ?: expectedBytes
        activeConn.inputStream.use { input ->
            part.outputStream().use { out ->
                val buf = ByteArray(1 shl 16)
                var got = 0L
                var lastReport = 0L
                while (true) {
                    coroutineContext.ensureActive()
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    got += n
                    val now = System.currentTimeMillis()
                    if (now - lastReport >= 150L) {
                        lastReport = now
                        val frac = if (total > 0L) (got.toFloat() / total.toFloat()).coerceIn(0f, 0.99f) else 0f
                        onProgress(frac)
                    }
                }
            }
        }
        if (dest.exists()) dest.delete()
        if (!part.renameTo(dest)) {
            part.copyTo(dest, overwrite = true)
            part.delete()
        }
        onProgress(1f)
    } catch (e: Throwable) {
        part.delete()
        throw e
    } finally {
        runCatching { conn?.disconnect() }
    }
}

private fun uniqueDownloadFile(context: Context, stem: String, ext: String): File {
    val dir = VideoLibrary.appFolder(context)
    var f = File(dir, "$stem.$ext")
    if (f.exists()) f = File(dir, "$stem-${System.currentTimeMillis()}.$ext")
    return f
}

private suspend fun runYouTubeDownload(
    context: Context,
    info: YouTubeVideoInfo,
    mode: YouTubeDownloadMode,
    quality: YouTubeQualityOption,
    onStatus: (String) -> Unit,
    onProgress: (Float) -> Unit,
): List<File> = withContext(Dispatchers.IO) {
    if (!SystemInfo.hasNetwork(context)) error("इंटरनेट कनेक्शन नहीं है।")
    val folder = VideoLibrary.appFolder(context)
    if (SystemInfo.availableBytes(folder) < 32L * 1024 * 1024) {
        error("फोन में स्टोरेज कम है (कम से कम 32 MB खाली जगह चाहिए)।")
    }
    val stem = YouTubeExtractor.sanitizedStem(info.title)
    val ua = info.userAgent

    when (mode) {
        YouTubeDownloadMode.AUDIO_ONLY -> {
            val audio = YouTubeExtractor.pickAudio(info) ?: error("इस वीडियो का ऑडियो स्ट्रीम नहीं मिला।")
            val ext = if (audio.isMp4) "m4a" else "webm"
            val dest = uniqueDownloadFile(context, "$stem-audio", ext)
            onStatus("ऑडियो (m4a) डाउनलोड हो रहा है…")
            downloadStreamToFile(audio.url, audio.contentLength, ua, dest, onProgress)
            listOf(dest)
        }

        YouTubeDownloadMode.VIDEO_ONLY -> {
            val video = YouTubeExtractor.pickAdaptiveVideo(info, quality)
                ?: YouTubeExtractor.pickProgressive(info, quality)
                ?: error("इस वीडियो का स्ट्रीम नहीं मिला।")
            val ext = if (video.isMp4) "mp4" else "webm"
            val qTag = if (video.height > 0) "${video.height}p" else quality.title
            val dest = uniqueDownloadFile(context, "$stem-$qTag-video", ext)
            onStatus("वीडियो ($qTag) डाउनलोड हो रहा है…")
            downloadStreamToFile(video.url, video.contentLength, ua, dest, onProgress)
            listOf(dest)
        }

        YouTubeDownloadMode.SEPARATE_FILES -> {
            val video = YouTubeExtractor.pickAdaptiveVideo(info, quality)
                ?: YouTubeExtractor.pickProgressive(info, quality)
                ?: error("वीडियो स्ट्रीम नहीं मिला।")
            val audio = YouTubeExtractor.pickAudio(info) ?: error("ऑडियो स्ट्रीम नहीं मिला।")
            val vExt = if (video.isMp4) "mp4" else "webm"
            val aExt = if (audio.isMp4) "m4a" else "webm"
            val qTag = if (video.height > 0) "${video.height}p" else quality.title
            val vDest = uniqueDownloadFile(context, "$stem-$qTag-video", vExt)
            val aDest = uniqueDownloadFile(context, "$stem-audio", aExt)

            onStatus("वीडियो ($qTag) डाउनलोड हो रहा है (1/2)…")
            downloadStreamToFile(video.url, video.contentLength, ua, vDest) { onProgress(it * 0.75f) }

            onStatus("ऑडियो (m4a) डाउनलोड हो रहा है (2/2)…")
            downloadStreamToFile(audio.url, audio.contentLength, ua, aDest) { onProgress(0.75f + it * 0.25f) }
            listOf(vDest, aDest)
        }

        YouTubeDownloadMode.VIDEO_AUDIO_MUXED -> {
            val prog = YouTubeExtractor.pickProgressive(info, quality)
            val adaptV = YouTubeExtractor.pickAdaptiveVideo(info, quality)
            val adaptA = YouTubeExtractor.pickAudio(info)

            if (prog != null && (
                    quality == YouTubeQualityOption.P360 ||
                        adaptV == null ||
                        adaptA == null ||
                        !adaptV.isMp4 ||
                        !adaptA.isMp4 ||
                        prog.height >= adaptV.height
                    )
            ) {
                val qTag = if (prog.height > 0) "${prog.height}p" else quality.title
                val dest = uniqueDownloadFile(context, "$stem-$qTag", "mp4")
                onStatus("वीडियो + ऑडियो ($qTag) डाउनलोड हो रहा है…")
                downloadStreamToFile(prog.url, prog.contentLength, ua, dest, onProgress)
                return@withContext listOf(dest)
            }

            val video = adaptV ?: error("वीडियो स्ट्रीम नहीं मिला।")
            val audio = adaptA ?: error("ऑडियो स्ट्रीम नहीं मिला।")
            val tmpV = File(context.cacheDir, "vd_yt_v_${System.currentTimeMillis()}.mp4")
            val tmpA = File(context.cacheDir, "vd_yt_a_${System.currentTimeMillis()}.m4a")
            try {
                val qTag = if (video.height > 0) "${video.height}p" else quality.title
                onStatus("वीडियो ($qTag) डाउनलोड हो रहा है…")
                downloadStreamToFile(video.url, video.contentLength, ua, tmpV) { onProgress(it * 0.72f) }

                onStatus("ऑडियो (m4a) डाउनलोड हो रहा है…")
                downloadStreamToFile(audio.url, audio.contentLength, ua, tmpA) { onProgress(0.72f + it * 0.18f) }

                onStatus("वीडियो और ऑडियो जोड़े जा रहे हैं…")
                onProgress(0.92f)
                val dest = uniqueDownloadFile(context, "$stem-$qTag", "mp4")
                YouTubeMediaMuxer.mux(tmpV, tmpA, dest)
                onProgress(1f)
                listOf(dest)
            } finally {
                tmpV.delete()
                tmpA.delete()
            }
        }
    }
}

/**
 * In-window two-choice overlay shown when a YouTube URL is entered, pasted, or shared in:
 * "देखें और डब करें" or "डाउनलोड". Renders inside the Activity root Box (not a separate Dialog
 * window) so it always stays above any WebView/YouTube view and never pauses a playing video.
 */
@Composable
fun YouTubeChoiceOverlay(
    videoId: String,
    onWatchAndDub: () -> Unit,
    onDownload: () -> Unit,
    onDismiss: () -> Unit,
) {
    BackHandler(onBack = onDismiss)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .zIndex(1000f)
            .background(Color.Black.copy(alpha = 0.50f))
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = onDismiss,
            ),
        contentAlignment = Alignment.BottomCenter,
    ) {
        Surface(
            shape = RoundedCornerShape(20.dp),
            color = VdColors.CardBg,
            border = BorderStroke(1.dp, VdColors.Accent.copy(alpha = 0.4f)),
            shadowElevation = 18.dp,
            modifier = Modifier
                .padding(horizontal = 14.dp, vertical = 16.dp)
                .navigationBarsPadding()
                .widthIn(max = 480.dp)
                .fillMaxWidth()
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {},
                ),
        ) {
            Column(
                Modifier.padding(18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Icon(Icons.Filled.SmartDisplay, null, tint = VdColors.Accent, modifier = Modifier.size(26.dp))
                    Column(Modifier.weight(1f)) {
                        Text("YouTube लिंक", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 16.sp)
                        Text("आप क्या करना चाहते हैं?", color = VdColors.TextSecondary, fontSize = 12.sp)
                    }
                    IconButton(onClick = onDismiss) {
                        Icon(Icons.Filled.Close, "बंद करें", tint = Color.White.copy(alpha = 0.8f))
                    }
                }

                Button(
                    onClick = onWatchAndDub,
                    colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp),
                    shape = RoundedCornerShape(12.dp),
                ) {
                    Icon(Icons.Filled.PlayArrow, null, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("देखें और डब करें", fontWeight = FontWeight.Bold, fontSize = 15.sp)
                }

                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = VdColors.Elevated,
                    border = BorderStroke(1.2.dp, VdColors.Accent.copy(alpha = 0.6f)),
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 56.dp)
                        .clickable(onClick = onDownload),
                ) {
                    Column(
                        Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Icon(Icons.Filled.Download, null, tint = VdColors.Accent, modifier = Modifier.size(20.dp))
                            Text("डाउनलोड", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 15.sp)
                        }
                        Text(
                            "वीडियो+ऑडियो · सिर्फ़ वीडियो · सिर्फ़ ऑडियो · अलग-अलग",
                            color = VdColors.TextSecondary,
                            fontSize = 11.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

/**
 * In-window non-modal bottom sheet overlay for the 4-mode YouTube downloader.
 * Renders directly inside MainActivity's root Box (above any WebView / YouTube / customFullscreenView)
 * without opening a Dialog window, so it NEVER steals focus or pauses the playing video.
 */
@Composable
fun YouTubeDownloadSheet(
    prefs: Prefs,
    videoId: String,
    onDismiss: () -> Unit,
    onOpenLocal: (path: String, title: String) -> Unit,
    onOpenYouTubePlayer: (videoId: String) -> Unit,
    onOpenMyVideos: () -> Unit,
) {
    BackHandler(onBack = onDismiss)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .zIndex(1001f)
            .background(Color.Black.copy(alpha = 0.52f))
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = onDismiss,
            ),
        contentAlignment = Alignment.BottomCenter,
    ) {
        Surface(
            shape = RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp),
            color = VdColors.Deep,
            border = BorderStroke(1.dp, VdColors.Accent.copy(alpha = 0.35f)),
            shadowElevation = 20.dp,
            modifier = Modifier
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .fillMaxHeight(0.88f)
                .navigationBarsPadding()
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {},
                ),
        ) {
            Column(Modifier.fillMaxSize()) {
                // Sticky header bar
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(VdColors.CardBg)
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Filled.Download, null, tint = VdColors.Accent, modifier = Modifier.size(20.dp))
                    Text(
                        "YouTube डाउनलोड",
                        color = Color.White,
                        fontWeight = FontWeight.Bold,
                        fontSize = 16.sp,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = onDismiss) {
                        Text("बंद करें", color = VdColors.Accent, fontWeight = FontWeight.SemiBold)
                    }
                }
                HorizontalDivider(color = VdColors.Border)

                Box(Modifier.weight(1f).fillMaxWidth()) {
                    YouTubeDownloadContent(
                        prefs = prefs,
                        videoId = videoId,
                        onDismiss = onDismiss,
                        onOpenLocal = onOpenLocal,
                        onOpenYouTubePlayer = onOpenYouTubePlayer,
                        onOpenMyVideos = onOpenMyVideos,
                    )
                }
            }
        }
    }
}

@Composable
fun YouTubeDownloadContent(
    prefs: Prefs,
    videoId: String,
    onDismiss: () -> Unit,
    onOpenLocal: (path: String, title: String) -> Unit,
    onOpenYouTubePlayer: (videoId: String) -> Unit,
    onOpenMyVideos: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var loading by remember(videoId) { mutableStateOf(true) }
    var info by remember(videoId) { mutableStateOf<YouTubeVideoInfo?>(null) }
    var errorText by remember(videoId) { mutableStateOf<String?>(null) }
    var mode by remember(videoId) { mutableStateOf(YouTubeDownloadMode.VIDEO_AUDIO_MUXED) }
    var quality by remember(videoId) { mutableStateOf(YouTubeQualityOption.P720) }
    var isDownloading by remember(videoId) { mutableStateOf(false) }
    var progress by remember(videoId) { mutableFloatStateOf(0f) }
    var statusText by remember(videoId) { mutableStateOf("YouTube फॉर्मैट ला रहा हूँ…") }
    var savedFiles by remember(videoId) { mutableStateOf<List<File>>(emptyList()) }
    var activeJob by remember(videoId) { mutableStateOf<Job?>(null) }
    var reloadNonce by remember(videoId) { mutableIntStateOf(0) }

    LaunchedEffect(videoId, reloadNonce) {
        loading = true
        errorText = null
        statusText = "YouTube फॉर्मैट ला रहा हूँ…"
        runCatching { YouTubeExtractor.fetchInfo(videoId) }
            .onSuccess {
                info = it
                loading = false
                statusText = ""
            }
            .onFailure {
                loading = false
                errorText = it.message ?: "YouTube फॉर्मैट लोड नहीं हो पाए।"
            }
    }

    DisposableEffect(Unit) {
        onDispose { activeJob?.cancel() }
    }

    Column(
        Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Download, null, tint = VdColors.Accent, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(8.dp))
            Text("YouTube डाउनलोड", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 18.sp, modifier = Modifier.weight(1f))
            IconButton(onClick = { activeJob?.cancel(); onDismiss() }) {
                Icon(Icons.Filled.Close, "बंद करें", tint = Color.White.copy(alpha = 0.8f))
            }
        }

        // One-line permission notice
        Surface(
            shape = RoundedCornerShape(10.dp),
            color = VdColors.CardBg,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Filled.Info, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                Text("सिर्फ़ वही वीडियो डाउनलोड करें जिनकी आपको अनुमति है", color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp)
            }
        }

        when {
            loading -> {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 28.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    CircularProgressIndicator(color = VdColors.Accent)
                    Text(statusText, color = VdColors.TextSecondary, fontSize = 13.sp)
                }
            }

            errorText != null && info == null -> {
                YouTubeErrorCard(
                    error = errorText!!,
                    onRetry = { reloadNonce++ },
                    onOpenPlayer = { onDismiss(); onOpenYouTubePlayer(videoId) },
                )
            }

            info != null -> {
                val vidInfo = info!!
                Surface(shape = RoundedCornerShape(12.dp), color = VdColors.CardBg, modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(vidInfo.title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.5.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        val meta = listOfNotNull(
                            vidInfo.author.takeIf { it.isNotBlank() },
                            if (vidInfo.durationSeconds > 0) SystemInfo.formatClock(vidInfo.durationSeconds.toDouble()) else null,
                        ).joinToString(" · ")
                        if (meta.isNotBlank()) Text(meta, color = VdColors.TextSecondary, fontSize = 12.sp)
                    }
                }

                // 4 Download options
                Text("डाउनलोड विकल्प चुनें", color = VdColors.Accent, fontWeight = FontWeight.Bold, fontSize = 13.sp)
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    YouTubeDownloadMode.entries.forEach { opt ->
                        val selected = mode == opt
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = VdColors.CardBg,
                            border = BorderStroke(if (selected) 1.4.dp else 1.dp, if (selected) VdColors.Accent else VdColors.Border),
                            modifier = Modifier.fillMaxWidth().clickable(enabled = !isDownloading) { mode = opt },
                        ) {
                            Row(
                                Modifier.padding(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Box(
                                    Modifier.size(34.dp).clip(CircleShape).background(if (selected) VdColors.Accent else VdColors.Elevated),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(opt.icon, null, tint = if (selected) VdColors.OnAccent else VdColors.Accent, modifier = Modifier.size(18.dp))
                                }
                                Column(Modifier.weight(1f)) {
                                    Text(opt.title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
                                    Text(opt.subtitle, color = VdColors.TextSecondary, fontSize = 11.5.sp)
                                }
                                Icon(
                                    if (selected) Icons.Filled.CheckCircle else Icons.Filled.RadioButtonUnchecked,
                                    null,
                                    tint = if (selected) VdColors.Accent else Color.White.copy(alpha = 0.35f),
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                    }
                }

                // Quality picker
                if (mode != YouTubeDownloadMode.AUDIO_ONLY) {
                    Text("वीडियो क्वालिटी", color = VdColors.Accent, fontWeight = FontWeight.Bold, fontSize = 13.sp)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        YouTubeQualityOption.entries.forEach { q ->
                            val sel = quality == q
                            Box(
                                Modifier
                                    .weight(1f)
                                    .heightIn(min = 42.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(if (sel) VdColors.Accent else VdColors.Elevated)
                                    .clickable(enabled = !isDownloading) { quality = q }
                                    .padding(horizontal = 6.dp, vertical = 9.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(q.title, color = if (sel) VdColors.OnAccent else Color.White, fontWeight = FontWeight.Bold, fontSize = 12.sp)
                            }
                        }
                    }
                } else {
                    Surface(shape = RoundedCornerShape(10.dp), color = VdColors.CardBg, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Icon(Icons.Filled.Audiotrack, null, tint = VdColors.Accent, modifier = Modifier.size(18.dp))
                            Text("ऑडियो फॉर्मैट: M4A (उच्च गुणवत्ता)", color = Color.White.copy(alpha = 0.9f), fontSize = 12.5.sp)
                        }
                    }
                }

                // Progress / Result / Action
                when {
                    isDownloading -> {
                        Surface(shape = RoundedCornerShape(12.dp), color = VdColors.CardBg, modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                LinearProgressIndicator(
                                    progress = { progress.coerceIn(0f, 1f) },
                                    modifier = Modifier.fillMaxWidth(),
                                    color = VdColors.Accent,
                                    trackColor = VdColors.Elevated,
                                )
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(statusText, color = Color.White.copy(alpha = 0.9f), fontSize = 12.sp, modifier = Modifier.weight(1f))
                                    Text("${(progress * 100).toInt()}%", color = VdColors.Accent, fontWeight = FontWeight.Bold, fontSize = 12.sp)
                                }
                                OutlinedButton(
                                    onClick = {
                                        activeJob?.cancel()
                                        isDownloading = false
                                        statusText = "डाउनलोड रद्द किया गया"
                                    },
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Text("रद्द करें", color = VdColors.Gold)
                                }
                            }
                        }
                    }

                    savedFiles.isNotEmpty() -> {
                        Surface(shape = RoundedCornerShape(12.dp), color = VdColors.CardBg, modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Icon(Icons.Filled.CheckCircle, null, tint = VdColors.Accent, modifier = Modifier.size(18.dp))
                                    Text("डाउनलोड पूरा — मेरी वीडियो में सेव हो गया!", color = VdColors.Accent, fontWeight = FontWeight.Bold, fontSize = 13.5.sp)
                                }
                                savedFiles.forEach { f ->
                                    Text("• ${f.name}", color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                                    val first = savedFiles.first()
                                    Button(
                                        onClick = { onDismiss(); onOpenLocal(first.absolutePath, first.nameWithoutExtension) },
                                        colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                                        modifier = Modifier.weight(1f),
                                    ) {
                                        Text("चलाएँ और डब करें", fontWeight = FontWeight.Bold)
                                    }
                                    OutlinedButton(onClick = { onDismiss(); onOpenMyVideos() }) {
                                        Text("मेरी वीडियो")
                                    }
                                }
                            }
                        }
                    }

                    else -> {
                        errorText?.let { err ->
                            YouTubeErrorCard(
                                error = err,
                                onRetry = { reloadNonce++ },
                                onOpenPlayer = { onDismiss(); onOpenYouTubePlayer(videoId) },
                            )
                        }
                        Button(
                            onClick = {
                                isDownloading = true
                                errorText = null
                                progress = 0f
                                savedFiles = emptyList()
                                activeJob = scope.launch {
                                    try {
                                        val files = runYouTubeDownload(
                                            context = context,
                                            info = vidInfo,
                                            mode = mode,
                                            quality = quality,
                                            onStatus = { statusText = it },
                                            onProgress = { progress = it },
                                        )
                                        files.forEach { prefs.unhideLibraryEntry(it.absolutePath) }
                                        prefs.bumpLibraryVersion()
                                        savedFiles = files
                                        progress = 1f
                                    } catch (_: CancellationException) {
                                        statusText = "डाउनलोड रद्द किया गया"
                                    } catch (t: Throwable) {
                                        errorText = t.message ?: "डाउनलोड पूरा नहीं हो पाया।"
                                    } finally {
                                        isDownloading = false
                                    }
                                }
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                        ) {
                            Icon(Icons.Filled.Download, null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("डाउनलोड शुरू करें", fontWeight = FontWeight.Bold, fontSize = 15.sp)
                        }
                    }
                }
            }
        }

        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun YouTubeErrorCard(
    error: String,
    onRetry: () -> Unit,
    onOpenPlayer: () -> Unit,
) {
    Surface(shape = RoundedCornerShape(12.dp), color = VdColors.CardBg, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("⚠ $error", color = VdColors.Gold, fontSize = 13.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = onRetry) { Text("फिर से कोशिश करें") }
                Button(
                    onClick = onOpenPlayer,
                    colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                ) {
                    Text("YouTube प्लेयर में खोलें", fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}
