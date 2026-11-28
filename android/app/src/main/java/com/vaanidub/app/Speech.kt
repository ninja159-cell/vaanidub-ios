package com.vaanidub.app

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineWhisperModelConfig
import com.k2fsa.sherpa.onnx.SileroVadModelConfig
import com.k2fsa.sherpa.onnx.Vad
import com.k2fsa.sherpa.onnx.VadModelConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withContext
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.coroutines.coroutineContext
import kotlin.math.max
import kotlin.math.min

/** Decodes the first audio track of a video/audio file to 16 kHz mono floats. */
object AudioDecode {
    const val RATE = 16000

    suspend fun decode16k(path: String): FloatArray = withContext(Dispatchers.Default) {
        val ex = MediaExtractor()
        ex.setDataSource(path)
        val track = (0 until ex.trackCount).firstOrNull {
            ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        } ?: error("इस वीडियो में आवाज़ (audio) नहीं मिली।")
        ex.selectTrack(track)
        val fmt = ex.getTrackFormat(track)
        val codec = MediaCodec.createDecoderByType(fmt.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(fmt, null, null, 0)
        codec.start()
        var srcRate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var pcmFloat = false
        val mono = FloatList()
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        while (!outputDone) {
            coroutineContext.ensureActive()
            if (!inputDone) {
                val i = codec.dequeueInputBuffer(10_000)
                if (i >= 0) {
                    val buf = codec.getInputBuffer(i)!!
                    val n = ex.readSampleData(buf, 0)
                    if (n < 0) {
                        codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(i, 0, n, ex.sampleTime, 0)
                        ex.advance()
                    }
                }
            }
            val o = codec.dequeueOutputBuffer(info, 10_000)
            when {
                o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val f = codec.outputFormat
                    srcRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    pcmFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        f.getInteger(MediaFormat.KEY_PCM_ENCODING) == android.media.AudioFormat.ENCODING_PCM_FLOAT
                }
                o >= 0 -> {
                    val out = codec.getOutputBuffer(o)!!
                    out.position(info.offset); out.limit(info.offset + info.size)
                    val bb = out.slice().order(ByteOrder.nativeOrder())
                    appendMono(bb, channels, pcmFloat, mono)
                    codec.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                }
            }
        }
        codec.stop(); codec.release(); ex.release()
        resample(mono.toArray(), srcRate, RATE)
    }

    private fun appendMono(bb: ByteBuffer, ch: Int, isFloat: Boolean, out: FloatList) {
        if (isFloat) {
            val fb = bb.asFloatBuffer()
            val frames = fb.remaining() / ch
            for (f in 0 until frames) {
                var s = 0f
                for (c in 0 until ch) s += fb.get(f * ch + c)
                out.add(s / ch)
            }
        } else {
            val sb = bb.asShortBuffer()
            val frames = sb.remaining() / ch
            for (f in 0 until frames) {
                var s = 0f
                for (c in 0 until ch) s += sb.get(f * ch + c) / 32768f
                out.add(s / ch)
            }
        }
    }

    private fun resample(x: FloatArray, from: Int, to: Int): FloatArray {
        if (from == to || x.isEmpty()) return x
        val n = (x.size.toLong() * to / from).toInt()
        val out = FloatArray(n)
        val step = from.toDouble() / to
        for (i in 0 until n) {
            val p = i * step
            val a = p.toInt()
            val b = min(a + 1, x.size - 1)
            val t = (p - a).toFloat()
            out[i] = x[a] * (1 - t) + x[b] * t
        }
        return out
    }

    /** Median pitch (Hz) of a stretch, or null if not voiced (for "किरदार के हिसाब से"). */
    fun medianPitch(s: FloatArray, from: Int, to: Int): Double? {
        val frame = 1024; val minLag = RATE / 400; val maxLag = RATE / 70
        val f0s = ArrayList<Double>()
        var i = max(0, from)
        val end = min(to, s.size)
        while (i + frame + maxLag < end) {
            var r0 = 0f
            for (j in i until i + frame) r0 += s[j] * s[j]
            if (r0 / frame > 1e-4f) {
                var best = 0; var bestR = 0f
                for (lag in minLag..maxLag) {
                    var r = 0f
                    for (j in i until i + frame) r += s[j] * s[j + lag]
                    if (r > bestR) { bestR = r; best = lag }
                }
                if (best > 0 && bestR / r0 > 0.45f) f0s.add(RATE.toDouble() / best)
            }
            i += 2048
        }
        if (f0s.size < 3) return null
        f0s.sort()
        return f0s[f0s.size / 2]
    }
}

/** Growable float array without boxing. */
class FloatList {
    private var a = FloatArray(1 shl 16)
    var size = 0
        private set
    fun add(v: Float) { if (size == a.size) a = a.copyOf(a.size * 2); a[size++] = v }
    fun toArray(): FloatArray = a.copyOf(size)
}

data class Heard(val start: Double, val end: Double, val text: String, val samplesFrom: Int, val samplesTo: Int)

/**
 * On-device speech recognition: Silero VAD finds the speech, Whisper (sherpa-onnx, int8) writes it.
 * Models download once from the sherpa-onnx releases, then work offline.
 */
object Asr {
    private const val BASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
    private val lock = Mutex()
    private var recognizer: OfflineRecognizer? = null
    private var translateRecognizer: OfflineRecognizer? = null
    private var loadedModel = ""
    private var vadPath = ""

    private fun modelsDir(context: Context) = File(context.filesDir, "models").apply { mkdirs() }

    fun isDownloaded(context: Context, model: WhisperModel): Boolean =
        File(modelsDir(context), "whisper-${model.id}/tokens.txt").exists()

    suspend fun ensure(context: Context, model: WhisperModel, progress: (String) -> Unit) = lock.withLock {
        withContext(Dispatchers.IO) {
            val dir = modelsDir(context)
            val vad = File(dir, "silero_vad.onnx")
            if (!vad.exists()) download(BASE + "silero_vad.onnx", vad) { }
            vadPath = vad.absolutePath
            val wdir = File(dir, "whisper-${model.id}")
            if (!File(wdir, "tokens.txt").exists()) {
                val tar = File(dir, "whisper-${model.id}.tar.bz2")
                download(BASE + "sherpa-onnx-whisper-${model.id}.tar.bz2", tar) { p ->
                    progress("आवाज़ पहचानने वाला मॉडल डाउनलोड हो रहा है (सिर्फ़ पहली बार)… $p%")
                }
                progress("मॉडल खोल रहा हूँ…")
                extractWhisper(tar, wdir, model.id)
                tar.delete()
            }
            if (recognizer == null || loadedModel != model.id) {
                progress("आवाज़ पहचानने वाला मॉडल तैयार हो रहा है…")
                recognizer?.release(); translateRecognizer?.release(); translateRecognizer = null
                recognizer = OfflineRecognizer(config = config(wdir, "transcribe"))
                loadedModel = model.id
            }
        }
    }

    private fun config(wdir: File, task: String) = OfflineRecognizerConfig(
        featConfig = FeatureConfig(sampleRate = 16000, featureDim = 80),
        modelConfig = OfflineModelConfig(
            whisper = OfflineWhisperModelConfig(
                encoder = File(wdir, "encoder.onnx").absolutePath,
                decoder = File(wdir, "decoder.onnx").absolutePath,
                language = "", // detect
                task = task,
                tailPaddings = 1000,
            ),
            tokens = File(wdir, "tokens.txt").absolutePath,
            numThreads = 4,
            modelType = "whisper",
        ),
    )

    private fun download(url: String, to: File, progress: (Int) -> Unit) {
        val tmp = File(to.path + ".part")
        var conn = URL(url).openConnection() as HttpURLConnection
        conn.instanceFollowRedirects = true
        conn.connectTimeout = 20_000; conn.readTimeout = 60_000
        // follow cross-host redirects (github -> objects.githubusercontent.com)
        var hops = 0
        while (conn.responseCode in 300..399 && hops++ < 5) {
            val loc = conn.getHeaderField("Location"); conn.disconnect()
            conn = URL(URL(url), loc).openConnection() as HttpURLConnection
        }
        if (conn.responseCode != 200) error("डाउनलोड नहीं हुआ (${conn.responseCode})")
        val total = conn.contentLengthLong
        conn.inputStream.use { input ->
            tmp.outputStream().use { out ->
                val buf = ByteArray(1 shl 16); var done = 0L; var last = -1
                while (true) {
                    val n = input.read(buf); if (n < 0) break
                    out.write(buf, 0, n); done += n
                    if (total > 0) { val p = (done * 100 / total).toInt(); if (p != last) { last = p; progress(p) } }
                }
            }
        }
        tmp.renameTo(to)
    }

    /** Keeps only the int8 encoder/decoder and tokens (smaller, faster). */
    private fun extractWhisper(tar: File, wdir: File, id: String) {
        wdir.mkdirs()
        TarArchiveInputStream(BZip2CompressorInputStream(tar.inputStream().buffered())).use { t ->
            while (true) {
                val e = t.nextEntry ?: break
                val name = e.name.substringAfterLast('/')
                val dest = when (name) {
                    "$id-encoder.int8.onnx" -> "encoder.onnx"
                    "$id-decoder.int8.onnx" -> "decoder.onnx"
                    "$id-tokens.txt" -> "tokens.txt"
                    else -> null
                } ?: continue
                File(wdir, dest).outputStream().use { t.copyTo(it) }
            }
        }
        require(File(wdir, "encoder.onnx").exists() && File(wdir, "tokens.txt").exists()) { "मॉडल फाइल अधूरी है" }
    }

    /** A VAD for streaming (live) audio. */
    fun newVad(): Vad = Vad(config = VadModelConfig(
        sileroVadModelConfig = SileroVadModelConfig(
            model = vadPath, threshold = 0.5f, minSilenceDuration = 0.3f, minSpeechDuration = 0.25f,
            windowSize = 512, maxSpeechDuration = 8f),
        sampleRate = 16000, numThreads = 1))

    /** Speech segments of the whole file (times in seconds). */
    suspend fun segments(samples: FloatArray): List<Pair<Int, Int>> = withContext(Dispatchers.Default) {
        val vad = Vad(config = VadModelConfig(
            sileroVadModelConfig = SileroVadModelConfig(
                model = vadPath, threshold = 0.5f, minSilenceDuration = 0.35f, minSpeechDuration = 0.25f,
                windowSize = 512, maxSpeechDuration = 12f),
            sampleRate = 16000, numThreads = 1))
        val out = ArrayList<Pair<Int, Int>>()
        var i = 0
        while (i + 512 <= samples.size) {
            coroutineContext.ensureActive()
            vad.acceptWaveform(samples.copyOfRange(i, i + 512))
            while (!vad.empty()) { val s = vad.front(); out.add(s.start to s.start + s.samples.size); vad.pop() }
            i += 512
        }
        vad.flush()
        while (!vad.empty()) { val s = vad.front(); out.add(s.start to s.start + s.samples.size); vad.pop() }
        vad.release()
        out
    }

    /** Transcribes one speech segment; toEnglish = Whisper's own translation to English. */
    suspend fun transcribe(context: Context, model: WhisperModel, samples: FloatArray, toEnglish: Boolean): Pair<String, String> =
        withContext(Dispatchers.Default) {
            val rec = if (!toEnglish) recognizer!! else (translateRecognizer ?: OfflineRecognizer(
                config = config(File(modelsDir(context), "whisper-${model.id}"), "translate")).also { translateRecognizer = it })
            val stream = rec.createStream()
            stream.acceptWaveform(samples, 16000)
            rec.decode(stream)
            val r = rec.getResult(stream)
            stream.release()
            clean(r.text) to LangUtil.base(r.lang.replace("<|", "").replace("|>", ""))
        }

    fun clean(s: String): String {
        var t = s.replace(Regex("<\\|[^|]*\\|>"), "")
        t = t.replace(Regex("\\[[^\\]]*]|\\([^)]*\\)|[♪♫]+"), " ").replace(Regex("\\s+"), " ").trim()
        if (t.lowercase() in setOf("thank you.", "thanks for watching!", "you", "...", ".")) return ""
        return if (t.any { it.isLetterOrDigit() }) t else ""
    }
}

/** On-device translation with Google ML Kit (models download once per language, then offline). */
class Translate {
    private var translator: Translator? = null
    private var pair = ""

    /** false when ML Kit can't translate this source language. */
    suspend fun prepare(source: String, target: DubLanguage, progress: (String) -> Unit): Boolean {
        val src = TranslateLanguage.fromLanguageTag(LangUtil.base(source)) ?: return false
        val tgt = TranslateLanguage.fromLanguageTag(target.code) ?: return false
        val key = "$src>$tgt"
        if (key == pair && translator != null) return true
        translator?.close()
        val t = Translation.getClient(TranslatorOptions.Builder().setSourceLanguage(src).setTargetLanguage(tgt).build())
        progress("अनुवाद वाली भाषा डाउनलोड हो रही है (सिर्फ़ पहली बार)…")
        t.downloadModelIfNeeded(DownloadConditions.Builder().build()).await()
        translator = t
        pair = key
        return true
    }

    suspend fun translate(texts: List<String>): List<String> {
        val t = translator ?: return texts
        return texts.map { runCatching { t.translate(it).await() }.getOrDefault(it) }
    }

    fun close() { translator?.close(); translator = null; pair = "" }
}
