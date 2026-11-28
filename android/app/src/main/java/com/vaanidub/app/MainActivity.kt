package com.vaanidub.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.lifecycleScope
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

private val Accent = Color(0xFF21C7A8)
private val Deep = Color(0xFF08222A)
private val Card = Color(0xFF0F3436)
private val Gold = Color(0xFFFAC759)

class MainActivity : ComponentActivity() {
    private lateinit var prefs: Prefs
    private val route = mutableStateOf<Route>(Route.Home)
    private val banner = mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        SystemTts.init(this)
        Hinglish.init(this)
        handle(intent)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Accent, background = Deep, surface = Deep)) {
                Surface(Modifier.fillMaxSize(), color = Deep) { App() }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    /** Videos shared from Telegram/WhatsApp/gallery, "Open with", and shared links. */
    private fun handle(intent: Intent?) {
        intent ?: return
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri: Uri? = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
                if (uri != null) importAndOpen(uri)
                else intent.getStringExtra(Intent.EXTRA_TEXT)?.let { t -> LinkRouter.firstUrl(t)?.let { route.value = LinkRouter.route(it) } }
            }
            Intent.ACTION_VIEW -> intent.data?.let { importAndOpen(it) }
        }
    }

    private fun importAndOpen(uri: Uri) {
        lifecycleScope.launch {
            banner.value = "वीडियो खोल रहा हूँ…"
            val f = runCatching { withContext(Dispatchers.IO) { Library.import(this@MainActivity, uri) } }
            banner.value = null
            f.onSuccess { route.value = Route.Local(it.absolutePath) }
                .onFailure { banner.value = "फाइल नहीं खुल पाई: ${it.message}" }
        }
    }

    @Composable
    private fun App() {
        val r by route
        BackHandler(enabled = r != Route.Home) { route.value = Route.Home }
        when (val x = r) {
            Route.Home -> HomeScreen(prefs, { route.value = it }, { importAndOpen(it) })
            Route.Settings -> SettingsScreen(prefs) { route.value = Route.Home }
            is Route.Local -> key(x.path) { LocalScreen(prefs, x.path) { route.value = Route.Home } }
            is Route.YouTube -> key(x.id) { YouTubeScreen(prefs, x.id) { route.value = Route.Home } }
            is Route.Web -> key(x.url) { WebScreen(prefs, x.url, { route.value = it }) { route.value = Route.Home } }
            is Route.Download -> key(x.url) { DownloadScreen(x.url, { route.value = Route.Local(it) }) { route.value = Route.Home } }
        }
        banner.value?.let { b ->
            AlertDialog(onDismissRequest = { banner.value = null }, confirmButton = {
                TextButton(onClick = { banner.value = null }) { Text("ठीक है") }
            }, text = { Text(b) })
        }
    }
}

/** The app's own video folder. */
object Library {
    fun folder(context: android.content.Context) = File(context.filesDir, "videos").apply { mkdirs() }

    fun import(context: android.content.Context, uri: Uri): File {
        var name = "video-${System.currentTimeMillis()}.mp4"
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0)?.let { name = it.replace('/', '_') }
        }
        var dest = File(folder(context), name)
        if (dest.exists()) dest = File(folder(context), "${System.currentTimeMillis()}-$name")
        context.contentResolver.openInputStream(uri)!!.use { input -> dest.outputStream().use { input.copyTo(it) } }
        return dest
    }

    fun list(context: android.content.Context): List<File> =
        (folder(context).listFiles() ?: emptyArray()).filter { it.isFile }.sortedByDescending { it.lastModified() }
}

@Composable
private fun TopBar(title: String, onBack: () -> Unit, actions: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "वापस", tint = Color.White) }
        Text(title, color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 1, modifier = Modifier.weight(1f))
        actions()
    }
}

/** While on screen, stops the phone from dimming or locking during playback. */
@Composable
private fun KeepScreenOn() {
    val context = LocalContext.current
    DisposableEffect(Unit) {
        val window = (context as? android.app.Activity)?.window
        window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose { window?.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
    }
}

@Composable
fun HomeScreen(prefs: Prefs, go: (Route) -> Unit, openFile: (Uri) -> Unit) {
    val context = LocalContext.current
    var link by remember { mutableStateOf("") }
    var recent by remember { mutableStateOf(Library.list(context)) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let(openFile) }

    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.GraphicEq, null, tint = Accent, modifier = Modifier.size(34.dp))
            Spacer(Modifier.width(8.dp))
            Text("VaaniDub", color = Color.White, fontSize = 32.sp, fontWeight = FontWeight.Black, modifier = Modifier.weight(1f))
            IconButton(onClick = { go(Route.Settings) }) { Icon(Icons.Filled.Settings, "सेटिंग्स", tint = Color.White) }
        }
        Text("किसी भी भाषा का वीडियो, अपनी भाषा में सुनें। सब कुछ फोन पर ही होता है।", color = Color.White.copy(alpha = 0.75f))

        Text("किस भाषा में सुनना है?", color = Color.White, fontWeight = FontWeight.SemiBold)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            DubLanguage.entries.forEach { l ->
                FilterChip(selected = prefs.target == l, onClick = { prefs.changeTarget(l) }, label = { Text(l.title) })
            }
        }

        Text("लिंक से चलाएँ", color = Color.White, fontWeight = FontWeight.SemiBold)
        OutlinedTextField(value = link, onValueChange = { link = it }, singleLine = true, modifier = Modifier.fillMaxWidth(),
            placeholder = { Text("YouTube या किसी भी वीडियो का लिंक") })
        Button(onClick = { LinkRouter.normalize(link)?.let { go(LinkRouter.route(it)) } }, enabled = link.isNotBlank(),
            modifier = Modifier.fillMaxWidth()) { Text("चलाओ और डब करो") }

        Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(14.dp)).clickable { picker.launch(arrayOf("video/*", "audio/*")) }
            .padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Folder, null, tint = Color.White)
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text("फाइल से चलाएँ", color = Color.White, fontWeight = FontWeight.SemiBold)
                Text("फोन में सेव या डाउनलोड किए वीडियो", color = Color.White.copy(alpha = 0.7f), fontSize = 12.sp)
            }
        }

        if (recent.isNotEmpty()) {
            Text("आपके वीडियो", color = Color.White, fontWeight = FontWeight.SemiBold)
            recent.take(12).forEach { f ->
                Row(Modifier.fillMaxWidth().clickable { go(Route.Local(f.absolutePath)) }.padding(vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.PlayCircle, null, tint = Accent)
                    Spacer(Modifier.width(8.dp))
                    Text(f.nameWithoutExtension, color = Color.White, maxLines = 1, modifier = Modifier.weight(1f))
                    IconButton(onClick = { f.delete(); recent = Library.list(context) }) { Icon(Icons.Filled.Delete, "हटाएँ", tint = Color.White.copy(alpha = 0.5f)) }
                }
            }
        }
        Column(Modifier.fillMaxWidth().background(Card.copy(alpha = 0.6f), RoundedCornerShape(14.dp)).padding(14.dp)) {
            Text("Telegram, WhatsApp या किसी और ऐप से", color = Color.White, fontWeight = FontWeight.SemiBold)
            Text("वीडियो खोलें → Share → VaaniDub चुनें। वीडियो सीधा यहाँ खुलकर डब होगा।", color = Color.White.copy(alpha = 0.7f), fontSize = 13.sp)
        }
    }
}

@Composable
private fun DubStrip(engine: DubEngine, status: String, warning: String?, note: String? = null) {
    val cur by engine.current.collectAsState()
    val slowed by engine.slowed.collectAsState()
    Column(Modifier.fillMaxWidth().background(Deep).padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        when {
            cur != null -> Row(verticalAlignment = Alignment.Top) {
                Icon(Icons.Filled.GraphicEq, null, tint = Accent)
                Spacer(Modifier.width(8.dp))
                Text(cur!!.text, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                if (slowed) Text("0.9×", color = Color.Black, modifier = Modifier.background(Gold, RoundedCornerShape(8.dp)).padding(horizontal = 6.dp))
            }
            status.isNotBlank() -> Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Accent)
                Spacer(Modifier.width(8.dp))
                Text(status, color = Color.White.copy(alpha = 0.85f), fontSize = 14.sp)
            }
            else -> Text("डब तैयार — वीडियो चलाइए", color = Color.White.copy(alpha = 0.6f), fontSize = 14.sp)
        }
        warning?.let { Text("⚠ $it", color = Gold, fontSize = 13.sp) }
        note?.let { Text(it, color = Color.White.copy(alpha = 0.8f), fontSize = 13.sp) }
    }
}

@Composable
fun LocalScreen(prefs: Prefs, path: String, back: () -> Unit) {
    val context = LocalContext.current
    var dubLang by remember { mutableStateOf(prefs.target) }
    val session = remember(dubLang) { LocalDubSession(context, prefs, path) }
    KeepScreenOn()
    DisposableEffect(session) { session.start(); onDispose { session.close() } }
    val caps by session.usingCaptions.collectAsState()
    val status by session.status.collectAsState()
    val warning by session.warning.collectAsState()
    val done by session.finished.collectAsState()
    val until by session.processedUntil.collectAsState()
    val dur by session.duration.collectAsState()
    val lang by session.sourceLanguage.collectAsState()
    val lines by session.engine.lines.collectAsState()
    val cur by session.engine.current.collectAsState()

    Column(Modifier.fillMaxSize()) {
        TopBar(File(path).nameWithoutExtension, back)
        AndroidView(factory = { c -> PlayerView(c).apply { player = session.player } },
            modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Color.Black))
        if (!done && dur > 0) LinearProgressIndicator(progress = { (until / dur).toFloat().coerceIn(0f, 1f) },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp), color = Accent)
        DubStrip(session.engine, status, warning)
        Text(listOfNotNull(lang?.let { "वीडियो की भाषा: ${LangUtil.displayName(it)}" }, if (caps) "सबटाइटल से (तेज़)" else null).joinToString(" · "),
            color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp, modifier = Modifier.padding(horizontal = 14.dp))
        // Dub language, changeable right here.
        Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("डब भाषा:", color = Color.White.copy(alpha = 0.7f), fontSize = 13.sp)
            DubLanguage.entries.forEach { l ->
                val sel = dubLang == l
                Text(l.hindiName,
                    color = if (sel) Accent else Color.White.copy(alpha = 0.75f),
                    fontWeight = if (sel) FontWeight.Bold else FontWeight.Normal, fontSize = 13.sp,
                    modifier = Modifier.clickable { if (l != dubLang) { prefs.changeTarget(l); dubLang = l } })
            }
        }
        LazyColumn(Modifier.fillMaxSize().padding(horizontal = 14.dp)) {
            items(lines, key = { it.id }) { l ->
                Column(Modifier.padding(vertical = 4.dp)) {
                    Text(LocalDubSession.clock(l.start), color = Color.White.copy(alpha = 0.5f), fontSize = 11.sp)
                    Text(l.text, color = Color.White, fontWeight = if (cur?.id == l.id) FontWeight.Bold else FontWeight.Normal)
                }
            }
        }
    }
}

@Composable
fun YouTubeScreen(prefs: Prefs, id: String, back: () -> Unit) {
    val context = LocalContext.current
    val session = remember { YouTubeDubSession(context, prefs, id) }
    KeepScreenOn()
    DisposableEffect(Unit) { onDispose { session.close() } }
    val status by session.status.collectAsState()
    val warning by session.warning.collectAsState()
    val none by session.noCaptions.collectAsState()
    Column(Modifier.fillMaxSize()) {
        TopBar("YouTube · ${prefs.target.hindiName}", back)
        AndroidView(factory = { session.makeWebView() }, modifier = Modifier.weight(1f).fillMaxWidth())
        DubStrip(session.engine, status, warning,
            if (none) "इस वीडियो में सबटाइटल नहीं हैं। वीडियो डाउनलोड करके “फाइल से चलाएँ” से खोलें — तब फोन खुद सुनकर अनुवाद करेगा।" else null)
    }
}

@Composable
fun WebScreen(prefs: Prefs, url: String, go: (Route) -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    val finder = remember { WebFinder(context, url) }
    val live = remember { LiveDubSession(context, prefs, finder) }
    KeepScreenOn()
    DisposableEffect(Unit) { onDispose { live.close() } }
    val videos by finder.videos.collectAsState()
    val streams by finder.onlyStreams.collectAsState()
    val picked by finder.picked.collectAsState()
    val vcount by finder.count.collectAsState()
    val yt by finder.youtubeId.collectAsState()
    val active by live.active.collectAsState()
    val status by live.status.collectAsState()
    val warning by live.warning.collectAsState()
    LaunchedEffect(yt) { yt?.let { go(Route.YouTube(it)) } }
    Column(Modifier.fillMaxSize()) {
        TopBar(Uri.parse(url).host ?: "वेब", back)
        AndroidView(factory = { finder.makeWebView() }, modifier = Modifier.weight(1f).fillMaxWidth())
        if (active) DubStrip(live.engine, status, warning)
        Column(Modifier.fillMaxWidth().background(Deep).padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (active) {
                OutlinedButton(onClick = { live.stop() }, modifier = Modifier.fillMaxWidth()) { Text("लाइव डब बंद करें") }
            } else {
                Button(onClick = { live.start() }, modifier = Modifier.fillMaxWidth()) { Text("लाइव ${prefs.target.hindiName} डब शुरू करें") }
                if (videos.isNotEmpty()) OutlinedButton(onClick = { go(Route.Download(videos.first())) }, modifier = Modifier.fillMaxWidth()) {
                    Text("पूरा वीडियो डाउनलोड करके डब करें")
                }
                Text(if (streams || videos.isEmpty()) "वीडियो चलाइए और “लाइव डब” दबाइए — बोलने के एक-दो सेकंड बाद ${prefs.target.hindiName} आवाज़ आएगी।"
                     else "इस पेज का वीडियो डाउनलोड करके भी पूरा डब हो सकता है।",
                    color = Color.White.copy(alpha = 0.7f), fontSize = 13.sp)
                warning?.let { Text("⚠ $it", color = Gold, fontSize = 13.sp) }
            }
            // Point at the exact video when ads / several videos confuse the app (works during live dub too).
            if (vcount > 1 || streams) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { finder.pickVideo() }) {
                        Text(if (picked) "दूसरी वीडियो चुनें" else "वीडियो खुद चुनें (टैप करें)")
                    }
                    if (picked) OutlinedButton(onClick = { finder.clearPick() }) { Text("अपने-आप") }
                }
                Text(if (picked) "आपकी चुनी हुई वीडियो ली जा रही है।" else "अगर यह ऐड या गलत वीडियो पकड़ ले, तो सही वीडियो पर टैप करें।",
                    color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp)
            }
        }
    }
}

@Composable
fun DownloadScreen(url: String, done: (String) -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    var progress by remember { mutableStateOf(-1f) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(url) {
        runCatching {
            withContext(Dispatchers.IO) {
                val conn = URL(url).openConnection() as HttpURLConnection
                conn.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36")
                conn.instanceFollowRedirects = true
                val total = conn.contentLengthLong
                var name = Uri.parse(url).lastPathSegment?.replace('/', '_') ?: "video.mp4"
                if (!name.contains('.')) name += ".mp4"
                var f = File(Library.folder(context), name)
                if (f.exists()) f = File(Library.folder(context), "${System.currentTimeMillis()}-$name")
                conn.inputStream.use { input ->
                    f.outputStream().use { out ->
                        val buf = ByteArray(1 shl 16); var got = 0L
                        while (true) {
                            val n = input.read(buf); if (n < 0) break
                            out.write(buf, 0, n); got += n
                            if (total > 0) progress = got.toFloat() / total
                        }
                    }
                }
                f.absolutePath
            }
        }.onSuccess(done).onFailure { error = it.message }
    }
    Column(Modifier.fillMaxSize()) {
        TopBar("डाउनलोड", back)
        Column(Modifier.fillMaxSize().padding(30.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
            Text("वीडियो डाउनलोड हो रहा है…", color = Color.White, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(16.dp))
            if (progress >= 0) LinearProgressIndicator(progress = { progress }, color = Accent, modifier = Modifier.fillMaxWidth())
            else CircularProgressIndicator(color = Accent)
            error?.let { Spacer(Modifier.height(12.dp)); Text("डाउनलोड नहीं हुआ: $it", color = Gold) }
        }
    }
}

@Composable
fun SettingsScreen(prefs: Prefs, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var packs by remember { mutableStateOf(VoiceLibrary.packs(context)) }
    var msg by remember { mutableStateOf<String?>(null) }
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        scope.launch {
            msg = "आवाज़ पैक जोड़ रहा हूँ…"
            msg = VoiceLibrary.importZip(context, uri).fold({ "$it फाइलें जुड़ गईं" }, { "नहीं जुड़ा: ${it.message}" })
            packs = VoiceLibrary.packs(context)
        }
    }
    val lang = prefs.target
    var voice by remember(lang, prefs.voiceVersion) { mutableStateOf(prefs.voiceId(lang)) }
    val sysVoices = remember(lang) { SystemTts.voices(lang) }
    val preview = remember { PcmPlayer() }

    Column(Modifier.fillMaxSize()) {
        TopBar("सेटिंग्स", back)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("डब की भाषा", color = Accent, fontWeight = FontWeight.SemiBold)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                DubLanguage.entries.forEach { l -> FilterChip(selected = lang == l, onClick = { prefs.changeTarget(l) }, label = { Text(l.title) }) }
            }
            Text("आवाज़ का तरीका", color = Accent, fontWeight = FontWeight.SemiBold)
            VoiceMode.entries.forEach { m ->
                Row(Modifier.fillMaxWidth().clickable { prefs.changeVoiceMode(m) }, verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = prefs.voiceMode == m, onClick = { prefs.changeVoiceMode(m) }); Text(m.title, color = Color.White)
                }
            }

            Text("${lang.hindiName} की आवाज़ (कहानीकार)", color = Accent, fontWeight = FontWeight.SemiBold)
            @Composable
            fun option(id: String, title: String) {
                Row(Modifier.fillMaxWidth().clickable { voice = id; prefs.setVoiceId(lang, id) }, verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = voice == id, onClick = { voice = id; prefs.setVoiceId(lang, id) }); Text(title, color = Color.White)
                }
            }
            option("", "अपने आप (सबसे अच्छी)")
            if (lang == DubLanguage.HI) packs.forEach { p -> p.speakers.forEach { sp -> option(sp.id, sp.title) } }
            sysVoices.forEach { v -> option("sys:${v.name}", SystemTts.label(v)) }
            OutlinedButton(onClick = {
                val text = mapOf(DubLanguage.HI to "नमस्ते दोस्तों, आज हम एक नई कहानी शुरू करते हैं।", DubLanguage.EN to "Hello friends, today we begin a new story.",
                    DubLanguage.JA to "みなさん、こんにちは。今日は新しい物語を始めます。", DubLanguage.ZH to "朋友们好，今天我们开始一个新的故事。")[lang]!!
                val pv = if (lang == DubLanguage.HI) (VoiceLibrary.resolve(context, voice) ?: if (voice.isEmpty()) VoiceLibrary.defaultNarrator(context) else null) else null
                if (pv != null) scope.launch { pv.first.synthesize(text, pv.second, 1f)?.let { preview.play(it.first, it.second) {} } }
                else SystemTts.speak(text, sysVoices.firstOrNull { "sys:${it.name}" == voice } ?: sysVoices.firstOrNull(), lang, 1f, 1f, {}, {})
            }) { Text("आवाज़ सुनें") }
            if (sysVoices.isEmpty()) Text("Android की ${lang.hindiName} आवाज़ नहीं मिली: Settings → Text-to-speech → Google → Install voice data से डाउनलोड करें।", color = Gold, fontSize = 13.sp)

            if (lang == DubLanguage.HI) {
                Text("आवाज़ पैक (आदमी/औरत की असली-जैसी आवाज़ें)", color = Accent, fontWeight = FontWeight.SemiBold)
                Text(if (packs.isEmpty()) "कोई पैक नहीं लगा।" else "लगे पैक: " + packs.joinToString { it.name }, color = Color.White.copy(alpha = 0.8f), fontSize = 13.sp)
                OutlinedButton(onClick = { importer.launch(arrayOf("application/zip", "application/octet-stream", "*/*")) }) { Text("आवाज़ पैक (zip) जोड़ें") }
                msg?.let { Text(it, color = Gold, fontSize = 13.sp) }
            }

            Text("मूल आवाज़ (डब बोलते समय): ${(prefs.origVolume * 100).toInt()}%", color = Accent, fontWeight = FontWeight.SemiBold)
            Slider(value = prefs.origVolume, onValueChange = { prefs.changeOrigVolume(it) })
            Row(verticalAlignment = Alignment.CenterVertically) {
                Switch(checked = prefs.autoSlow, onCheckedChange = { prefs.changeAutoSlow(it) }); Spacer(Modifier.width(8.dp))
                Text("डब पीछे रहे तो वीडियो थोड़ा धीमा करें", color = Color.White)
            }
            if (lang == DubLanguage.HI) Row(verticalAlignment = Alignment.CenterVertically) {
                Switch(checked = prefs.hinglish, onCheckedChange = { prefs.changeHinglish(it) }); Spacer(Modifier.width(8.dp))
                Text("आम बोलचाल वाली हिंदी (Hinglish)", color = Color.White)
            }

            Text("बोली पहचानना (फाइल वाले वीडियो)", color = Accent, fontWeight = FontWeight.SemiBold)
            WhisperModel.entries.forEach { m ->
                Row(Modifier.fillMaxWidth().clickable { prefs.changeModel(m) }, verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = prefs.model == m, onClick = { prefs.changeModel(m) }); Text(m.title, color = Color.White)
                }
            }
            Text("पहली बार मॉडल इंटरनेट से डाउनलोड होता है, फिर बिना इंटरनेट चलता है। अनुवाद Google ML Kit फोन पर ही करता है।",
                color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp)
        }
    }
}
