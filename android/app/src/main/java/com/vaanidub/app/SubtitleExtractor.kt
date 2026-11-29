package com.vaanidub.app

import android.content.Context
import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.nio.charset.Charset
import java.util.zip.Inflater
import kotlin.coroutines.coroutineContext
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

data class SubtitleCue(
    val start: Double,
    var end: Double,
    val text: String,
    val displayText: String = text,
    val speakable: Boolean = true,
)

data class ExtractedSubtitles(
    val trackId: String,
    val language: String?,
    val cues: List<SubtitleCue>,
    val availableTracks: List<SubtitleTrackOption> = emptyList(),
)

data class SubtitleCatalog(
    val textTracks: List<SubtitleTrackOption>,
    val imageTracks: List<SubtitleTrackOption>,
) {
    val hasTextSubtitles: Boolean get() = textTracks.isNotEmpty()
    val hasImageSubtitles: Boolean get() = imageTracks.isNotEmpty()
}

/**
 * Extracts text subtitles (sidecar .srt/.vtt/.ass/.ssa or embedded Matroska .mkv/.webm S_TEXT/* tracks),
 * lists text & image (PGS/VobSub) tracks, extracts image-subtitle packet timestamps, and reads MKV duration.
 */
object SubtitleExtractor {
    private val textCodecs = setOf(
        "S_TEXT/UTF8", "S_UTF8", "S_TEXT/ASS", "S_ASS",
        "S_TEXT/SSA", "S_SSA", "S_TEXT/WEBVTT", "S_WEBVTT",
    )
    private val imageCodecs = setOf(
        "S_HDMV/PGS", "S_VOBSUB", "S_DVBSUB", "S_HDMV/TEXTST", "S_KATE",
    )
    private val subExts = setOf("srt", "vtt", "ass", "ssa")

    private val iso3to2 = mapOf(
        "eng" to "en", "hin" to "hi", "jpn" to "ja", "chi" to "zh", "zho" to "zh",
        "spa" to "es", "fra" to "fr", "fre" to "fr", "deu" to "de", "ger" to "de",
        "rus" to "ru", "kor" to "ko", "por" to "pt", "ita" to "it", "ara" to "ar",
        "tur" to "tr", "ind" to "id", "vie" to "vi", "tha" to "th", "tam" to "ta",
        "tel" to "te", "ben" to "bn", "mar" to "mr", "urd" to "ur", "guj" to "gu",
        "kan" to "kn", "mal" to "ml", "pan" to "pa",
    )

    fun normalizeIso(raw: String?): String? {
        val c = raw?.trim { it.isWhitespace() || it == '\u0000' }?.lowercase() ?: return null
        if (c.isEmpty() || c == "und" || c == "mul" || c == "zxx") return null
        val base = c.split('-', '_', '.').firstOrNull() ?: c
        iso3to2[base]?.let { return it }
        return if (base.length == 2 && base.all { it.isLetter() }) base else null
    }

    /** Fast header-only duration lookup for .mkv / .webm files (reads first <= 512 KB). */
    fun mkvDuration(file: File): Double? {
        val ext = file.extension.lowercase()
        if (ext !in setOf("mkv", "mk3d", "webm", "mka") || !file.isFile) return null
        val reader = EBMLReader.open(file) ?: return null
        return try {
            val fileEnd = min(reader.fileSize, 512L * 1024L)
            var scale = 1_000_000L
            var rawDuration: Double? = null
            while (reader.position < fileEnd) {
                val el = reader.readElementHeader() ?: break
                val contentStart = reader.position
                val contentEnd = if (el.unknownSize) fileEnd else min(reader.fileSize, contentStart + el.size)
                when (el.id) {
                    0x18538067L, 0x1549A966L -> continue // Segment, Info
                    0x2AD7B1L -> {
                        reader.readUInt(el.size.toInt())?.let { scale = it }
                        reader.seek(contentEnd)
                    }
                    0x4489L -> {
                        rawDuration = reader.readFloat(el.size.toInt())
                        reader.seek(contentEnd)
                    }
                    0x1F43B675L -> { // Cluster
                        return rawDuration?.let { (it * scale) / 1_000_000_000.0 }?.takeIf { it.isFinite() && it > 0 }
                    }
                    else -> {
                        if (el.unknownSize) continue
                        reader.seek(contentEnd)
                    }
                }
            }
            rawDuration?.let { (it * scale) / 1_000_000_000.0 }?.takeIf { it.isFinite() && it > 0 }
        } finally {
            reader.close()
        }
    }

    /** Header-only discovery of sidecar & embedded MKV text + image subtitle tracks for a local file. */
    suspend fun discoverTracks(file: File): SubtitleCatalog = withContext(Dispatchers.IO) {
        discoverTracksSync(file)
    }

    private fun discoverTracksSync(file: File): SubtitleCatalog {
        if (!file.isFile) return SubtitleCatalog(emptyList(), emptyList())
        val textTracks = ArrayList<SubtitleTrackOption>()
        val imageTracks = ArrayList<SubtitleTrackOption>()

        val sidecars = findSidecarFiles(file)
        val stem = file.nameWithoutExtension.lowercase()
        for (u in sidecars) {
            val ext = u.extension.uppercase()
            val mid = u.nameWithoutExtension
            val suffix = if (mid.length > stem.length) mid.substring(stem.length + 1) else ""
            val lang = normalizeIso(suffix)
            val langLabel = lang?.let { LangUtil.displayName(it) } ?: suffix.ifEmpty { "फाइल" }
            textTracks.add(
                SubtitleTrackOption(
                    id = "sidecar:${u.absolutePath}",
                    title = "$langLabel ($ext)",
                    language = lang,
                    isImageTrack = false,
                )
            )
        }

        if (file.extension.lowercase() in setOf("mkv", "mk3d", "webm")) {
            val mkvTracks = inspectMkvTracks(file)
            for (t in mkvTracks) {
                val langLabel = t.language?.let { LangUtil.displayName(it) } ?: "ट्रैक ${t.number}"
                val detail = if (t.name.isEmpty()) shortCodecLabel(t.codecId) else "${t.name} · ${shortCodecLabel(t.codecId)}"
                val title = "$langLabel ($detail)"
                when {
                    t.codecId in textCodecs -> textTracks.add(
                        SubtitleTrackOption("mkv:${t.number}", title, t.language, isImageTrack = false)
                    )
                    t.codecId in imageCodecs -> imageTracks.add(
                        SubtitleTrackOption("mkv-img:${t.number}", title, t.language, isImageTrack = true)
                    )
                }
            }
        }
        return SubtitleCatalog(textTracks, imageTracks)
    }

    /** Extracts sidecar or embedded MKV text subtitles (or a specific trackId). */
    suspend fun extract(file: File, preferredLang: String, trackId: String? = null): ExtractedSubtitles? =
        withContext(Dispatchers.IO) {
            if (!file.isFile) return@withContext null
            val catalog = discoverTracksSync(file)
            if (trackId != null) {
                if (trackId.startsWith("sidecar:")) {
                    val f = File(trackId.removePrefix("sidecar:"))
                    return@withContext parseSidecarFile(f, file.nameWithoutExtension.lowercase())
                        ?.copy(availableTracks = catalog.textTracks)
                }
                if (trackId.startsWith("mkv:")) {
                    val num = trackId.removePrefix("mkv:").toLongOrNull() ?: return@withContext null
                    return@withContext extractMkv(file, preferredLang, num)
                        ?.copy(availableTracks = catalog.textTracks)
                }
            }
            findBestSidecar(file, preferredLang)?.let {
                return@withContext it.copy(availableTracks = catalog.textTracks)
            }
            if (file.extension.lowercase() in setOf("mkv", "mk3d", "webm")) {
                extractMkv(file, preferredLang, null)?.let {
                    return@withContext it.copy(availableTracks = catalog.textTracks)
                }
            }
            null
        }

    /** Parse a user-picked external subtitle URI (`.srt`, `.vtt`, `.ass`, `.ssa`). */
    suspend fun parseSubtitleUri(context: Context, uri: Uri, displayName: String): ExtractedSubtitles? =
        withContext(Dispatchers.IO) {
            val raw = runCatching {
                context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
            }.getOrNull() ?: return@withContext null
            val text = decodeText(raw)
            val ext = displayName.substringAfterLast('.', "").lowercase()
            val cues = if (ext == "ass" || ext == "ssa") parseASSFile(text) else parseSRTorVTT(text)
            if (cues.isEmpty()) return@withContext null
            val lang = normalizeIso(displayName.substringBeforeLast('.').substringAfterLast('.', ""))
            ExtractedSubtitles(
                trackId = "uri:$uri",
                language = lang,
                cues = mergeShortCues(cues),
            )
        }

    /** Extracts packet timestamps for an MKV PGS/VobSub track for OCR snapping. */
    suspend fun extractMkvImagePackets(file: File, preferredLang: String, specificTrack: Long? = null): List<SubtitlePacketTime>? =
        withContext(Dispatchers.IO) {
            if (!file.isFile || file.extension.lowercase() !in setOf("mkv", "mk3d", "webm")) return@withContext null
            val reader = EBMLReader.open(file) ?: return@withContext null
            try {
                var scale = 1_000_000L
                val tracks = ArrayList<MkvTrack>()
                var chosen: MkvTrack? = null
                var clusterTime = 0L
                val packets = ArrayList<SubtitlePacketTime>()

                while (!reader.atEOF) {
                    coroutineContext.ensureActive()
                    val el = reader.readElementHeader() ?: break
                    val contentStart = reader.position
                    val contentEnd = if (el.unknownSize) reader.fileSize else min(reader.fileSize, contentStart + el.size)
                    when (el.id) {
                        0x18538067L, 0x1549A966L, 0x1654AE6BL -> continue
                        0x2AD7B1L -> {
                            reader.readUInt(el.size.toInt())?.let { scale = it }
                            reader.seek(contentEnd)
                        }
                        0xAEL -> {
                            parseTrackEntry(reader, contentEnd)?.let { t ->
                                if (t.type == 0x11L && t.codecId in imageCodecs) tracks.add(t)
                            }
                            reader.seek(contentEnd)
                        }
                        0x1F43B675L -> {
                            if (chosen == null) {
                                chosen = if (specificTrack != null) tracks.firstOrNull { it.number == specificTrack }
                                else pickBestTrack(tracks, preferredLang)
                                if (chosen == null) return@withContext null
                            }
                            continue
                        }
                        0xE7L -> {
                            reader.readUInt(el.size.toInt())?.let { clusterTime = it }
                            reader.seek(contentEnd)
                        }
                        0xA3L -> {
                            chosen?.let { tr ->
                                readImagePacket(reader, contentEnd, tr.number, clusterTime, scale, null, packets)
                            }
                            reader.seek(contentEnd)
                        }
                        0xA0L -> {
                            chosen?.let { tr ->
                                parseImageBlockGroup(reader, contentEnd, tr.number, clusterTime, scale, packets)
                            }
                            reader.seek(contentEnd)
                        }
                        else -> {
                            if (el.unknownSize) continue
                            reader.seek(contentEnd)
                        }
                    }
                }
                if (packets.isEmpty()) null else packets.sortedBy { it.t }
            } finally {
                reader.close()
            }
        }

    // --- Sidecar parsing ---

    private fun findSidecarFiles(videoFile: File): List<File> {
        val dir = videoFile.parentFile ?: return emptyList()
        val stem = videoFile.nameWithoutExtension.lowercase()
        val list = dir.listFiles() ?: return emptyList()
        return list.filter { f ->
            f.isFile && f.extension.lowercase() in subExts && run {
                val n = f.nameWithoutExtension.lowercase()
                n == stem || n.startsWith("$stem.") || n.startsWith("${stem}_")
            }
        }.sortedBy { it.name }
    }

    private fun findBestSidecar(videoFile: File, preferredLang: String): ExtractedSubtitles? {
        val stem = videoFile.nameWithoutExtension.lowercase()
        val matches = findSidecarFiles(videoFile)
        if (matches.isEmpty()) return null
        val chosen = matches.maxByOrNull { scoreSidecar(it, stem, preferredLang) } ?: return null
        return parseSidecarFile(chosen, stem)
    }

    private fun scoreSidecar(file: File, stem: String, preferredLang: String): Int {
        val n = file.nameWithoutExtension.lowercase()
        val suffix = if (n.length > stem.length) n.substring(stem.length + 1) else ""
        val lang = normalizeIso(suffix) ?: ""
        return when {
            LangUtil.same(lang, preferredLang) -> 100
            LangUtil.same(lang, "en") -> 80
            suffix.isEmpty() -> 60
            else -> 40
        }
    }

    private fun parseSidecarFile(file: File, videoStem: String): ExtractedSubtitles? {
        val bytes = runCatching { file.readBytes() }.getOrNull() ?: return null
        val text = decodeText(bytes)
        val ext = file.extension.lowercase()
        val cues = if (ext == "ass" || ext == "ssa") parseASSFile(text) else parseSRTorVTT(text)
        if (cues.isEmpty()) return null
        val mid = file.nameWithoutExtension
        val suffix = if (mid.length > videoStem.length) mid.substring(videoStem.length + 1) else ""
        val lang = normalizeIso(suffix)
        return ExtractedSubtitles(
            trackId = "sidecar:${file.absolutePath}",
            language = lang,
            cues = mergeShortCues(cues),
        )
    }

    private fun decodeText(bytes: ByteArray): String {
        if (bytes.size >= 2) {
            if (bytes[0] == 0xFF.toByte() && bytes[1] == 0xFE.toByte()) return String(bytes, Charsets.UTF_16LE)
            if (bytes[0] == 0xFE.toByte() && bytes[1] == 0xFF.toByte()) return String(bytes, Charsets.UTF_16BE)
        }
        val utf8 = String(bytes, Charsets.UTF_8)
        return if ('\uFFFD' in utf8) String(bytes, Charset.forName("ISO-8859-1")) else utf8.removePrefix("\uFEFF")
    }

    fun parseSRTorVTT(raw: String): List<SubtitleCue> {
        val lines = raw.replace("\r\n", "\n").replace("\r", "\n").split('\n')
        val cues = ArrayList<SubtitleCue>()
        var i = 0
        while (i < lines.size) {
            val line = lines[i].trim()
            if ("-->" in line) {
                val parts = line.split("-->")
                if (parts.size >= 2) {
                    val start = parseTimestamp(parts[0])
                    val end = parseTimestamp(parts[1].trim().split(' ', '\t').firstOrNull() ?: parts[1])
                    if (start != null && end != null) {
                        i++
                        val body = ArrayList<String>()
                        while (i < lines.size && lines[i].trim().isNotEmpty()) {
                            body.add(lines[i])
                            i++
                        }
                        if (end > start) {
                            SubtitleTextCleaner.cleanSRTorVTT(body.joinToString("\n"))?.let { c ->
                                cues.add(SubtitleCue(start, end, c.speechText, c.displayText, !c.isTagOnly))
                            }
                        }
                        continue
                    }
                }
            }
            i++
        }
        return cues.sortedBy { it.start }
    }

    fun parseASSFile(raw: String): List<SubtitleCue> {
        val meta = ASSMetadata.parse(raw)
        val lines = raw.replace("\r\n", "\n").replace("\r", "\n").split('\n')
        val cues = ArrayList<SubtitleCue>()
        for (line in lines) {
            if (!line.startsWith("Dialogue:")) continue
            val rest = line.substring("Dialogue:".length).trim()
            val fields = splitCsv(rest, 9) ?: continue
            if (fields.size != 10) continue
            val start = parseTimestamp(fields[1]) ?: continue
            val end = parseTimestamp(fields[2]) ?: continue
            if (end <= start) continue
            val cleaned = SubtitleTextCleaner.cleanASS(fields[9], fields[3], meta) ?: continue
            cues.add(SubtitleCue(start, end, cleaned.speechText, cleaned.displayText, !cleaned.isTagOnly))
        }
        return cues.sortedBy { it.start }
    }

    private fun parseTimestamp(s: String): Double? {
        val parts = s.trim().replace(',', '.').split(':')
        return when (parts.size) {
            3 -> {
                val h = parts[0].toDoubleOrNull() ?: return null
                val m = parts[1].toDoubleOrNull() ?: return null
                val sec = parts[2].toDoubleOrNull() ?: return null
                h * 3600 + m * 60 + sec
            }
            2 -> {
                val m = parts[0].toDoubleOrNull() ?: return null
                val sec = parts[1].toDoubleOrNull() ?: return null
                m * 60 + sec
            }
            else -> null
        }
    }

    // --- Embedded Matroska (.mkv / .webm) ---

    private data class MkvTrack(
        var number: Long = 0,
        var type: Long = 0,
        var codecId: String = "",
        var language: String? = null,
        var name: String = "",
        var zlibCompressed: Boolean = false,
        var assMetadata: ASSMetadata? = null,
    )

    private fun inspectMkvTracks(file: File): List<MkvTrack> {
        val reader = EBMLReader.open(file) ?: return emptyList()
        return try {
            val tracks = ArrayList<MkvTrack>()
            while (!reader.atEOF) {
                val el = reader.readElementHeader() ?: break
                val cStart = reader.position
                val cEnd = if (el.unknownSize) reader.fileSize else min(reader.fileSize, cStart + el.size)
                when (el.id) {
                    0x18538067L, 0x1654AE6BL -> continue
                    0xAEL -> {
                        parseTrackEntry(reader, cEnd)?.let { if (it.type == 0x11L) tracks.add(it) }
                        reader.seek(cEnd)
                    }
                    0x1F43B675L -> return tracks
                    else -> {
                        if (el.unknownSize) continue
                        reader.seek(cEnd)
                    }
                }
            }
            tracks
        } finally {
            reader.close()
        }
    }

    private suspend fun extractMkv(file: File, preferredLang: String, specificTrack: Long?): ExtractedSubtitles? {
        val reader = EBMLReader.open(file) ?: return null
        return try {
            var scale = 1_000_000L
            val tracks = ArrayList<MkvTrack>()
            var chosen: MkvTrack? = null
            var clusterTime = 0L
            val cues = ArrayList<SubtitleCue>()

            while (!reader.atEOF) {
                coroutineContext.ensureActive()
                val el = reader.readElementHeader() ?: break
                val cStart = reader.position
                val cEnd = if (el.unknownSize) reader.fileSize else min(reader.fileSize, cStart + el.size)
                when (el.id) {
                    0x18538067L, 0x1549A966L, 0x1654AE6BL -> continue
                    0x2AD7B1L -> {
                        reader.readUInt(el.size.toInt())?.let { scale = it }
                        reader.seek(cEnd)
                    }
                    0xAEL -> {
                        parseTrackEntry(reader, cEnd)?.let { t ->
                            if (t.type == 0x11L && t.codecId in textCodecs) tracks.add(t)
                        }
                        reader.seek(cEnd)
                    }
                    0x1F43B675L -> {
                        if (chosen == null) {
                            chosen = if (specificTrack != null) tracks.firstOrNull { it.number == specificTrack }
                            else pickBestTrack(tracks, preferredLang)
                            if (chosen == null) return null
                        }
                        continue
                    }
                    0xE7L -> {
                        reader.readUInt(el.size.toInt())?.let { clusterTime = it }
                        reader.seek(cEnd)
                    }
                    0xA3L -> {
                        chosen?.let { tr ->
                            readSubtitleBlock(reader, cEnd, tr, clusterTime, scale, null, cues)
                        }
                        reader.seek(cEnd)
                    }
                    0xA0L -> {
                        chosen?.let { tr ->
                            parseBlockGroup(reader, cEnd, tr, clusterTime, scale, cues)
                        }
                        reader.seek(cEnd)
                    }
                    else -> {
                        if (el.unknownSize) continue
                        reader.seek(cEnd)
                    }
                }
            }
            val track = chosen ?: return null
            if (cues.isEmpty()) return null
            cues.sortBy { it.start }
            for (i in 0 until cues.size - 1) {
                if (cues[i].end > cues[i + 1].start && cues[i + 1].start > cues[i].start + 0.25) {
                    cues[i].end = cues[i + 1].start
                }
            }
            ExtractedSubtitles(
                trackId = "mkv:${track.number}",
                language = track.language,
                cues = mergeShortCues(cues),
            )
        } finally {
            reader.close()
        }
    }

    private fun parseTrackEntry(reader: EBMLReader, end: Long): MkvTrack? {
        val t = MkvTrack()
        var lang3: String? = null
        var langBcp: String? = null
        var codecPrivate: ByteArray? = null

        while (reader.position < end) {
            val el = reader.readElementHeader() ?: break
            val cStart = reader.position
            val cEnd = if (el.unknownSize) end else min(end, cStart + el.size)
            when (el.id) {
                0xD7L -> reader.readUInt(el.size.toInt())?.let { t.number = it }
                0x83L -> reader.readUInt(el.size.toInt())?.let { t.type = it }
                0x86L -> t.codecId = reader.readString(el.size.toInt()) ?: ""
                0x536EL -> t.name = reader.readString(el.size.toInt()) ?: ""
                0x22B59CL -> lang3 = reader.readString(el.size.toInt())
                0x22B59DL -> langBcp = reader.readString(el.size.toInt())
                0x63A2L -> if (el.size in 1..262_144) codecPrivate = reader.readBytes(el.size.toInt())
                0x6D80L, 0x6240L -> continue
                0x5034L -> {
                    if (el.size == 0L) t.zlibCompressed = true else continue
                }
                0x4254L -> if ((reader.readUInt(el.size.toInt()) ?: 0L) == 0L) t.zlibCompressed = true
            }
            reader.seek(cEnd)
        }
        t.language = normalizeIso(langBcp) ?: normalizeIso(lang3)
        if (("ASS" in t.codecId || "SSA" in t.codecId) && codecPrivate != null) {
            t.assMetadata = ASSMetadata.parse(decodeText(codecPrivate))
        }
        return if (t.number > 0) t else null
    }

    private fun shortCodecLabel(codecId: String): String = when {
        "ASS" in codecId -> "ASS"
        "SSA" in codecId -> "SSA"
        "WEBVTT" in codecId -> "VTT"
        "UTF8" in codecId -> "SRT"
        "PGS" in codecId -> "PGS"
        "VOBSUB" in codecId -> "VobSub"
        "DVBSUB" in codecId -> "DVB"
        else -> codecId
    }

    private fun pickBestTrack(tracks: List<MkvTrack>, preferredLang: String): MkvTrack? =
        tracks.maxByOrNull { t ->
            var s = 50
            val lname = t.name.lowercase()
            if ("sign" in lname || "song" in lname) s -= 35
            if ("forced" in lname) s -= 25
            if ("full" in lname || "dialogue" in lname) s += 15
            t.language?.let { lang ->
                if (LangUtil.same(lang, preferredLang)) s += 100
                else if (LangUtil.same(lang, "en")) s += 60
            }
            s
        }

    private fun parseBlockGroup(
        reader: EBMLReader,
        groupEnd: Long,
        track: MkvTrack,
        clusterTime: Long,
        scale: Long,
        cues: MutableList<SubtitleCue>,
    ) {
        var blockOffset: Long? = null
        var blockEnd = 0L
        var durTicks: Long? = null
        while (reader.position < groupEnd) {
            val el = reader.readElementHeader() ?: break
            val cStart = reader.position
            val cEnd = if (el.unknownSize) groupEnd else min(groupEnd, cStart + el.size)
            if (el.id == 0xA1L) {
                val tn = reader.readVintValue()
                if (tn != track.number) {
                    reader.seek(groupEnd)
                    return
                }
                blockOffset = cStart
                blockEnd = cEnd
            } else if (el.id == 0x9BL) {
                durTicks = reader.readUInt(el.size.toInt())
            }
            reader.seek(cEnd)
        }
        if (blockOffset != null) {
            reader.seek(blockOffset)
            val durSec = durTicks?.let { it.toDouble() * scale.toDouble() / 1_000_000_000.0 }
            readSubtitleBlock(reader, blockEnd, track, clusterTime, scale, durSec, cues)
        }
    }

    private fun readSubtitleBlock(
        reader: EBMLReader,
        blockEnd: Long,
        track: MkvTrack,
        clusterTime: Long,
        scale: Long,
        explicitDuration: Double?,
        cues: MutableList<SubtitleCue>,
    ) {
        val tn = reader.readVintValue() ?: return
        if (tn != track.number) return
        if (reader.position + 3 > blockEnd) return
        val hdr = reader.readBytes(3) ?: return
        val relTime = ((hdr[0].toInt() and 0xFF) shl 8 or (hdr[1].toInt() and 0xFF)).toShort().toInt()
        val lacing = (hdr[2].toInt() and 0x06) shr 1
        if (lacing != 0) return

        val remaining = (blockEnd - reader.position).toInt()
        if (remaining <= 0 || remaining >= 65_536) return
        var payload = reader.readBytes(remaining) ?: return
        if (track.zlibCompressed) {
            decompressZlib(payload)?.let { payload = it }
        }
        val rawStr = String(payload, Charsets.UTF_8)
        val isAss = "ASS" in track.codecId || "SSA" in track.codecId
        val cleaned = if (isAss) {
            val trimmed = rawStr.trim { it.isWhitespace() || it == '\u0000' }
            val fields = splitCsv(trimmed, 8)
            if (fields != null && fields.size == 9) {
                SubtitleTextCleaner.cleanASS(fields[8], fields[2], track.assMetadata)
            } else {
                SubtitleTextCleaner.cleanASS(trimmed, null, track.assMetadata)
            }
        } else {
            SubtitleTextCleaner.cleanSRTorVTT(rawStr)
        } ?: return
        if (cleaned.isEmpty) return

        val absTicks = max(0L, clusterTime + relTime.toLong())
        val startSec = absTicks.toDouble() * scale.toDouble() / 1_000_000_000.0
        val charLen = max(cleaned.speechText.length, cleaned.displayText.length)
        val dur = max(0.8, min(10.0, explicitDuration ?: max(1.8, charLen / 14.0)))
        cues.add(SubtitleCue(startSec, startSec + dur, cleaned.speechText, cleaned.displayText, !cleaned.isTagOnly))
    }

    private fun parseImageBlockGroup(
        reader: EBMLReader,
        groupEnd: Long,
        trackNum: Long,
        clusterTime: Long,
        scale: Long,
        out: MutableList<SubtitlePacketTime>,
    ) {
        var blockOffset: Long? = null
        var blockEnd = 0L
        var durTicks: Long? = null
        while (reader.position < groupEnd) {
            val el = reader.readElementHeader() ?: break
            val cStart = reader.position
            val cEnd = if (el.unknownSize) groupEnd else min(groupEnd, cStart + el.size)
            if (el.id == 0xA1L) {
                if (reader.readVintValue() != trackNum) {
                    reader.seek(groupEnd)
                    return
                }
                blockOffset = cStart
                blockEnd = cEnd
            } else if (el.id == 0x9BL) {
                durTicks = reader.readUInt(el.size.toInt())
            }
            reader.seek(cEnd)
        }
        if (blockOffset != null) {
            reader.seek(blockOffset)
            val durSec = durTicks?.let { it.toDouble() * scale.toDouble() / 1_000_000_000.0 }
            readImagePacket(reader, blockEnd, trackNum, clusterTime, scale, durSec, out)
        }
    }

    private fun readImagePacket(
        reader: EBMLReader,
        blockEnd: Long,
        trackNum: Long,
        clusterTime: Long,
        scale: Long,
        explicitDuration: Double?,
        out: MutableList<SubtitlePacketTime>,
    ) {
        if (reader.readVintValue() != trackNum) return
        if (reader.position + 3 > blockEnd) return
        val hdr = reader.readBytes(3) ?: return
        val relTime = ((hdr[0].toInt() and 0xFF) shl 8 or (hdr[1].toInt() and 0xFF)).toShort().toInt()
        val remaining = (blockEnd - reader.position).toInt()
        val absTicks = max(0L, clusterTime + relTime.toLong())
        val tSec = absTicks.toDouble() * scale.toDouble() / 1_000_000_000.0
        out.add(SubtitlePacketTime(tSec, explicitDuration ?: 0.0, max(0, remaining)))
    }

    private fun splitCsv(s: String, maxSplits: Int): List<String>? {
        val out = ArrayList<String>(maxSplits + 1)
        var cur = 0
        repeat(maxSplits) {
            val idx = s.indexOf(',', cur)
            if (idx < 0) return null
            out.add(s.substring(cur, idx))
            cur = idx + 1
        }
        out.add(s.substring(cur))
        return out
    }

    private fun mergeShortCues(cues: List<SubtitleCue>): List<SubtitleCue> {
        val out = ArrayList<SubtitleCue>(cues.size)
        for (c in cues) {
            val last = out.lastOrNull()
            if (last != null && last.speakable == c.speakable &&
                last.displayText == c.displayText && last.text == c.text &&
                abs(c.start - last.end) < 0.5
            ) {
                last.end = max(last.end, c.end)
            } else {
                out.add(c.copy())
            }
        }
        return out
    }

    private fun decompressZlib(data: ByteArray): ByteArray? = runCatching {
        val inflater = Inflater()
        try {
            inflater.setInput(data)
            val baos = ByteArrayOutputStream(max(256, data.size * 4))
            val buf = ByteArray(4096)
            while (!inflater.finished()) {
                val n = inflater.inflate(buf)
                if (n <= 0) {
                    if (inflater.needsInput() || inflater.needsDictionary()) break
                } else {
                    baos.write(buf, 0, n)
                }
            }
            baos.toByteArray().takeIf { it.isNotEmpty() }
        } finally {
            inflater.end()
        }
    }.getOrNull()

    /** Buffered RandomAccessFile EBML reader. */
    private class EBMLReader private constructor(
        private val raf: RandomAccessFile,
        val fileSize: Long,
    ) {
        data class ElementHeader(val id: Long, val size: Long, val unknownSize: Boolean)

        private val chunkSize = 65_536
        private var buf = ByteArray(0)
        private var bufLen = 0
        private var bufStart = 0L
        var position = 0L
            private set

        val atEOF: Boolean get() = position >= fileSize

        fun close() { runCatching { raf.close() } }
        fun seek(offset: Long) { position = offset.coerceIn(0L, fileSize) }

        private fun readByte(): Int {
            if (position >= fileSize) return -1
            if (position < bufStart || position >= bufStart + bufLen) {
                runCatching {
                    raf.seek(position)
                    if (buf.size < chunkSize) buf = ByteArray(chunkSize)
                    val n = raf.read(buf, 0, chunkSize)
                    if (n <= 0) {
                        position = fileSize
                        return -1
                    }
                    bufStart = position
                    bufLen = n
                }.onFailure {
                    position = fileSize
                    return -1
                }
            }
            val idx = (position - bufStart).toInt()
            position++
            return buf[idx].toInt() and 0xFF
        }

        fun readBytes(count: Int): ByteArray? {
            if (count <= 0 || position + count > fileSize) return null
            if (position >= bufStart && position + count <= bufStart + bufLen) {
                val s = (position - bufStart).toInt()
                position += count
                return buf.copyOfRange(s, s + count)
            }
            return runCatching {
                raf.seek(position)
                val out = ByteArray(count)
                raf.readFully(out)
                position += count
                out
            }.getOrNull()
        }

        fun readElementHeader(): ElementHeader? {
            val b0 = readByte()
            if (b0 <= 0) return null
            val idWidth = Integer.numberOfLeadingZeros(b0) - 24 + 1
            if (idWidth !in 1..4) return null
            var id = b0.toLong()
            repeat(idWidth - 1) {
                val b = readByte()
                if (b < 0) return null
                id = (id shl 8) or b.toLong()
            }
            val s0 = readByte()
            if (s0 <= 0) return null
            val szWidth = Integer.numberOfLeadingZeros(s0) - 24 + 1
            if (szWidth !in 1..8) return null
            val mask = 0xFF ushr szWidth
            var size = (s0 and mask).toLong()
            var allOnes = (s0 and mask) == mask
            repeat(szWidth - 1) {
                val b = readByte()
                if (b < 0) return null
                if (b != 0xFF) allOnes = false
                size = (size shl 8) or b.toLong()
            }
            return ElementHeader(id, size, allOnes)
        }

        fun readVintValue(): Long? {
            val s0 = readByte()
            if (s0 <= 0) return null
            val w = Integer.numberOfLeadingZeros(s0) - 24 + 1
            if (w !in 1..8) return null
            val mask = 0xFF ushr w
            var v = (s0 and mask).toLong()
            repeat(w - 1) {
                val b = readByte()
                if (b < 0) return null
                v = (v shl 8) or b.toLong()
            }
            return v
        }

        fun readUInt(len: Int): Long? {
            if (len !in 1..8) return null
            val d = readBytes(len) ?: return null
            var v = 0L
            for (b in d) v = (v shl 8) or (b.toInt() and 0xFF).toLong()
            return v
        }

        fun readFloat(len: Int): Double? = when (len) {
            4 -> readUInt(4)?.let { Float.fromBits(it.toInt()).toDouble() }
            8 -> readUInt(8)?.let { Double.fromBits(it) }
            else -> null
        }

        fun readString(len: Int): String? {
            if (len !in 1..4096) return null
            val d = readBytes(len) ?: return null
            val end = d.indexOf(0).let { if (it < 0) d.size else it }
            return String(d, 0, end, Charsets.UTF_8)
        }

        companion object {
            fun open(file: File): EBMLReader? = runCatching {
                val raf = RandomAccessFile(file, "r")
                val sz = raf.length()
                if (sz <= 4) { raf.close(); null } else EBMLReader(raf, sz)
            }.getOrNull()
        }
    }
}
