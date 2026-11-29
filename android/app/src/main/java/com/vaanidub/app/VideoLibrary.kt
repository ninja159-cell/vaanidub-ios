package com.vaanidub.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.LruCache
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.coroutineContext

data class LibraryItem(
    val id: String,          // stable key (absolutePath or content URI string)
    val source: String,      // path or content:// URI passed to Route.Local
    val title: String,
    val sizeBytes: Long,
    val modifiedMs: Long,
    val sourceLabel: String, // "डाउनलोड / ऐप" or folder name
    val isAppInternal: Boolean,
)

data class VideoMetadata(
    val thumbnail: Bitmap?,
    val durationSec: Double,
)

/**
 * मेरी वीडियो library: scans app videos (downloads & shared) plus user-picked SAF folders.
 * "Delete from library" ONLY removes the entry from VaaniDub's list — never deletes the user's file.
 */
object VideoLibrary {
    fun appFolder(context: Context): File = File(context.filesDir, "videos").apply { mkdirs() }

    /** Copies a transient shared/opened URI into app videos folder (with low-storage check). */
    fun importUri(context: Context, uri: Uri): Pair<String, String> {
        var name = "video-${System.currentTimeMillis()}.mp4"
        var size = -1L
        runCatching {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { c ->
                if (c.moveToFirst()) {
                    c.getString(0)?.takeIf { it.isNotBlank() }?.let { name = it.replace('/', '_') }
                    if (!c.isNull(1)) size = c.getLong(1)
                }
            }
        }
        val folder = appFolder(context)
        if (size > 0 && SystemInfo.availableBytes(folder) < size + 16L * 1024 * 1024) {
            error("फोन में स्टोरेज कम है (${SystemInfo.formatBytes(size)} खाली जगह चाहिए)।")
        }
        var dest = File(folder, name)
        if (dest.exists()) dest = File(folder, "${System.currentTimeMillis()}-$name")
        context.contentResolver.openInputStream(uri)?.use { input ->
            dest.outputStream().use { out ->
                val buf = ByteArray(1 shl 16)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                }
            }
        } ?: error("फाइल पढ़ी नहीं जा सकी")
        return dest.absolutePath to dest.nameWithoutExtension
    }

    /** Returns display name for a content URI or file path. */
    fun displayNameFor(context: Context, source: String): String {
        if (!source.startsWith("content://") && !source.startsWith("file://")) {
            return File(source).nameWithoutExtension.ifBlank { "वीडियो" }
        }
        val uri = Uri.parse(source)
        runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val n = c.getString(0)
                    if (!n.isNullOrBlank()) return n.substringBeforeLast('.')
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')?.substringBeforeLast('.')?.ifBlank { "वीडियो" } ?: "वीडियो"
    }

    /** Scans app videos + all user-picked SAF folders, excluding entries removed from library. */
    suspend fun scanAll(context: Context, prefs: Prefs): List<LibraryItem> = withContext(Dispatchers.IO) {
        val hidden = prefs.removedLibraryIds()
        val out = ArrayList<LibraryItem>()
        val seen = HashSet<String>()

        // 1. App-internal videos (downloads + shared imports)
        val internal = appFolder(context).listFiles()?.filter { it.isFile && !it.name.endsWith(".part") } ?: emptyList()
        for (f in internal) {
            val id = f.absolutePath
            if (id in hidden || !seen.add(id)) continue
            out.add(
                LibraryItem(
                    id = id,
                    source = id,
                    title = f.nameWithoutExtension,
                    sizeBytes = f.length(),
                    modifiedMs = f.lastModified(),
                    sourceLabel = "ऐप / डाउनलोड",
                    isAppInternal = true,
                )
            )
        }

        // 2. User-picked SAF folders (DocumentsContract)
        for (treeStr in prefs.safFolders()) {
            runCatching {
                val treeUri = Uri.parse(treeStr)
                val folderName = resolveTreeName(context, treeUri)
                scanSafTree(context, treeUri, DocumentsContract.getTreeDocumentId(treeUri), folderName, 0, hidden, seen, out)
            }
        }

        out.sortedByDescending { it.modifiedMs }
    }

    private fun resolveTreeName(context: Context, treeUri: Uri): String {
        val docId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull() ?: return "फोल्डर"
        return docId.substringAfterLast(':').substringAfterLast('/').ifBlank { "फोल्डर" }
    }

    private fun scanSafTree(
        context: Context,
        treeUri: Uri,
        parentDocId: String,
        folderLabel: String,
        depth: Int,
        hidden: Set<String>,
        seen: MutableSet<String>,
        out: MutableList<LibraryItem>,
    ) {
        if (depth > 2 || out.size >= 400) return
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        runCatching {
            context.contentResolver.query(childrenUri, projection, null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    val docId = c.getString(0) ?: continue
                    val name = c.getString(1) ?: continue
                    val mime = c.getString(2) ?: ""
                    val size = if (!c.isNull(3)) c.getLong(3) else 0L
                    val mod = if (!c.isNull(4)) c.getLong(4) else 0L

                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (!name.startsWith(".")) {
                            scanSafTree(context, treeUri, docId, name, depth + 1, hidden, seen, out)
                        }
                    } else if (mime.startsWith("video/") || mime.startsWith("audio/") || MediaFormat.isPlayableName(name)) {
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId).toString()
                        if (docUri in hidden || !seen.add(docUri)) continue
                        out.add(
                            LibraryItem(
                                id = docUri,
                                source = docUri,
                                title = name.substringBeforeLast('.'),
                                sizeBytes = size,
                                modifiedMs = mod,
                                sourceLabel = folderLabel,
                                isAppInternal = false,
                            )
                        )
                    }
                }
            }
        }
    }

    /** Removes an entry from मेरी वीडियो library ONLY — never deletes the user's underlying file. */
    fun removeFromLibrary(prefs: Prefs, item: LibraryItem) {
        prefs.hideLibraryEntry(item.id)
        prefs.clearWatchProgress(item.source)
    }

    /** Saves a base64 blob extracted from WebView into app videos folder. */
    suspend fun saveBlob(context: Context, prefs: Prefs, b64: String, nameHint: String): File =
        withContext(Dispatchers.IO) {
            val bytes = android.util.Base64.decode(b64, android.util.Base64.DEFAULT)
            val safe = nameHint.replace(Regex("[^a-zA-Z0-9._-]"), "_").ifBlank { "web-video.mp4" }
            var dest = File(appFolder(context), safe)
            if (dest.exists()) dest = File(appFolder(context), "${System.currentTimeMillis()}-$safe")
            if (SystemInfo.availableBytes(appFolder(context)) < bytes.size + 16L * 1024 * 1024) {
                error("स्टोरेज कम है।")
            }
            dest.writeBytes(bytes)
            prefs.bumpLibraryVersion()
            dest
        }
}

/** Async thumbnail & duration loader with memory + disk cache (all work off main thread). */
object VideoMetaCache {
    private val mem = object : LruCache<String, VideoMetadata>(48) {}

    fun peek(source: String): VideoMetadata? = mem.get(source)

    suspend fun load(context: Context, source: String): VideoMetadata = withContext(Dispatchers.IO) {
        mem.get(source)?.let { return@withContext it }

        val key = sha1(source)
        val thumbDir = File(context.cacheDir, "thumbs").apply { mkdirs() }
        val thumbFile = File(thumbDir, "$key.jpg")
        val durFile = File(thumbDir, "$key.dur")

        var bmp: Bitmap? = if (thumbFile.isFile) runCatching { BitmapFactory.decodeFile(thumbFile.absolutePath) }.getOrNull() else null
        var dur: Double = if (durFile.isFile) runCatching { durFile.readText().toDouble() }.getOrDefault(0.0) else 0.0

        if (bmp == null || dur <= 0.0) {
            val retriever = MediaMetadataRetriever()
            try {
                OcrBitmapUtil.setDataSource(retriever, context, source)
                if (dur <= 0.0) {
                    val ms = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                    if (ms > 0L) dur = ms / 1000.0
                }
                if (bmp == null) {
                    val atUs = if (dur > 4.0) 2_000_000L else 500_000L
                    val raw = OcrBitmapUtil.getScaledFrame(retriever, atUs, 320, 180)
                        ?: OcrBitmapUtil.getScaledFrame(retriever, 0L, 320, 180)
                    if (raw != null) {
                        bmp = raw
                        runCatching {
                            thumbFile.outputStream().use { raw.compress(Bitmap.CompressFormat.JPEG, 78, it) }
                        }
                    }
                }
            } catch (_: Throwable) {
                // Fallback duration for MKV if MediaMetadataRetriever couldn't parse it
                if (dur <= 0.0 && !source.startsWith("content://")) {
                    SubtitleExtractor.mkvDuration(File(source))?.let { dur = it }
                }
            } finally {
                runCatching { retriever.release() }
            }
            if (dur > 0.0) runCatching { durFile.writeText(dur.toString()) }
        }

        VideoMetadata(bmp, dur).also { mem.put(source, it) }
    }

    private fun sha1(s: String): String =
        MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }
}

data class ActiveVideoDownload(
    val id: String,
    val url: String,
    val title: String,
    val downloadedBytes: Long,
    val totalBytes: Long,
    val donePath: String? = null,
    val error: String? = null,
    val cancelled: Boolean = false,
) {
    val progress: Float
        get() = if (totalBytes > 0L) (downloadedBytes.toFloat() / totalBytes.toFloat()).coerceIn(0f, 1f) else -1f
    val isRunning: Boolean get() = donePath == null && error == null && !cancelled
}

/**
 * Downloads videos by direct link or picked web URL into filesDir/videos/ so they appear in मेरी वीडियो.
 * Supports progress, cancel, and low-storage protection.
 */
object VideoDownloadManager {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val jobs = ConcurrentHashMap<String, Job>()
    private val _downloads = MutableStateFlow<List<ActiveVideoDownload>>(emptyList())
    val downloads: StateFlow<List<ActiveVideoDownload>> = _downloads

    fun start(context: Context, prefs: Prefs, url: String, suggestedName: String? = null): String {
        val id = "dl-${System.currentTimeMillis()}-${url.hashCode()}"
        val rawName = suggestedName?.takeIf { it.isNotBlank() }
            ?: Uri.parse(url).lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
            ?: "video.mp4"
        var cleanName = rawName.replace(Regex("[^a-zA-Z0-9._\\-\\u0900-\\u097F ]"), "_").trim()
        if (!cleanName.contains('.')) cleanName += ".mp4"
        val title = cleanName.substringBeforeLast('.')

        val initial = ActiveVideoDownload(id, url, title, 0L, -1L)
        _downloads.value = listOf(initial) + _downloads.value

        val appCtx = context.applicationContext
        val job = scope.launch {
            val folder = VideoLibrary.appFolder(appCtx)
            var dest = File(folder, cleanName)
            if (dest.exists()) dest = File(folder, "${System.currentTimeMillis()}-$cleanName")
            val part = File(dest.path + ".part")
            var conn: HttpURLConnection? = null
            try {
                if (!SystemInfo.hasNetwork(appCtx)) {
                    error("इंटरनेट कनेक्शन नहीं है।")
                }
                if (SystemInfo.availableBytes(folder) < 32L * 1024 * 1024) {
                    error("फोन में स्टोरेज कम है (कम से कम 32 MB खाली जगह चाहिए)।")
                }
                conn = openUrl(url)
                if (conn.responseCode !in 200..299) {
                    error("सर्वर से फाइल नहीं मिली (HTTP ${conn.responseCode})।")
                }
                val total = conn.contentLengthLong
                if (total > 0L && SystemInfo.availableBytes(folder) < total + 20L * 1024 * 1024) {
                    error("स्टोरेज कम है — इस वीडियो के लिए ${SystemInfo.formatBytes(total)} खाली जगह चाहिए।")
                }
                update(id) { it.copy(totalBytes = total) }

                conn.inputStream.use { input ->
                    part.outputStream().use { out ->
                        val buf = ByteArray(1 shl 16)
                        var got = 0L
                        var lastUi = 0L
                        while (true) {
                            coroutineContext.ensureActive()
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            got += n
                            val now = System.currentTimeMillis()
                            if (now - lastUi > 180) {
                                lastUi = now
                                update(id) { it.copy(downloadedBytes = got, totalBytes = total) }
                            }
                        }
                        update(id) { it.copy(downloadedBytes = got, totalBytes = total) }
                    }
                }
                if (!part.renameTo(dest)) {
                    part.copyTo(dest, overwrite = true)
                    part.delete()
                }
                prefs.unhideLibraryEntry(dest.absolutePath)
                prefs.bumpLibraryVersion()
                update(id) { it.copy(donePath = dest.absolutePath) }
            } catch (e: CancellationException) {
                part.delete()
                update(id) { it.copy(cancelled = true) }
                throw e
            } catch (t: Throwable) {
                part.delete()
                val msg = if (t.message?.contains("ENOSPC", true) == true) {
                    "फोन की स्टोरेज भर गई — डाउनलोड रुक गया।"
                } else {
                    t.message ?: "डाउनलोड नहीं हुआ।"
                }
                update(id) { it.copy(error = msg) }
            } finally {
                runCatching { conn?.disconnect() }
                jobs.remove(id)
            }
        }
        jobs[id] = job
        return id
    }

    fun cancel(id: String) {
        jobs.remove(id)?.cancel()
        update(id) { it.copy(cancelled = true) }
    }

    fun dismiss(id: String) {
        if (jobs.containsKey(id)) cancel(id)
        _downloads.value = _downloads.value.filterNot { it.id == id }
    }

    private fun update(id: String, fn: (ActiveVideoDownload) -> ActiveVideoDownload) {
        _downloads.value = _downloads.value.map { if (it.id == id) fn(it) else it }
    }

    private fun openUrl(startUrl: String): HttpURLConnection {
        var cur = startUrl
        var hops = 0
        while (true) {
            val conn = URL(cur).openConnection() as HttpURLConnection
            conn.instanceFollowRedirects = true
            conn.connectTimeout = 20_000
            conn.readTimeout = 60_000
            conn.setRequestProperty(
                "User-Agent",
                "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36",
            )
            val code = conn.responseCode
            if (code in 300..399 && hops++ < 6) {
                val loc = conn.getHeaderField("Location") ?: return conn
                conn.disconnect()
                cur = URL(URL(cur), loc).toString()
            } else {
                return conn
            }
        }
    }
}
