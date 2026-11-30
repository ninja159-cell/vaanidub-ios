package com.vaanidub.app

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
fun HomeScreen(
    prefs: Prefs,
    onGoRoute: (Route) -> Unit,
    onSwitchTab: (AppTab) -> Unit,
    onOpenFile: (Uri) -> Unit,
    onChooseYouTube: (String) -> Unit = {},
    onDownloadYouTube: (String) -> Unit = {},
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    var link by remember { mutableStateOf("") }
    val detectedYtId = remember(link) { LinkRouter.normalize(link)?.let { LinkRouter.youtubeId(it) } }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let(onOpenFile)
    }

    val voiceDownloads by VoiceDownloader.active.collectAsState()
    val voiceError by VoiceDownloader.lastError.collectAsState()
    val videoDownloads by VideoDownloadManager.downloads.collectAsState()

    var hasHindiVoice by remember { mutableStateOf(true) }
    LaunchedEffect(prefs.voiceVersion) {
        hasHindiVoice = withContext(Dispatchers.IO) { VoiceLibrary.hasHindiPacks(context) }
    }
    val prathamEntry = remember { OfficialVoiceCatalog.byId("pratham")!! }
    val prathamDl = voiceDownloads[prathamEntry.id]

    val continueItems = remember(prefs.libraryVersion) { prefs.allWatchProgress().take(8) }

    Column(
        Modifier
            .fillMaxSize()
            .background(VdColors.Deep)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        // Header
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.GraphicEq, null, tint = VdColors.Accent, modifier = Modifier.size(34.dp))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text("VaaniDub", color = Color.White, fontSize = 28.sp, fontWeight = FontWeight.Black)
                Text("ऑन-डिवाइस हिंदी डबिंग · v${BuildConfig.VERSION_NAME}", color = VdColors.TextSecondary, fontSize = 12.sp)
            }
            IconButton(onClick = { onSwitchTab(AppTab.SETTINGS) }) {
                Icon(Icons.Filled.Settings, "सेटिंग्स", tint = Color.White)
            }
        }

        // First-launch voice download card (shown until a Hindi voice pack is installed or dismissed)
        if (!hasHindiVoice && !prefs.voiceCardDismissed) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = VdColors.CardBg,
                border = BorderStroke(1.dp, VdColors.Accent.copy(alpha = 0.5f)),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.RecordVoiceOver, null, tint = VdColors.Accent, modifier = Modifier.size(22.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(
                            "हिंदी आवाज़ डाउनलोड करें (प्रथम, ~64 MB)",
                            color = Color.White,
                            fontWeight = FontWeight.Bold,
                            fontSize = 14.5.sp,
                            modifier = Modifier.weight(1f),
                        )
                        if (prathamDl == null) {
                            IconButton(onClick = { prefs.dismissVoiceCard() }, modifier = Modifier.size(28.dp)) {
                                Icon(Icons.Filled.Close, "बंद करें", tint = VdColors.TextSecondary, modifier = Modifier.size(16.dp))
                            }
                        }
                    }
                    Text(
                        "असली-जैसी ऑफ़लाइन हिंदी आवाज़ के लिए प्रथम पैक डाउनलोड करें। तब तक Android की सिस्टम आवाज़ चलेगी।",
                        color = VdColors.TextSecondary,
                        fontSize = 12.5.sp,
                    )
                    if (prathamDl != null) {
                        if (prathamDl.progress >= 0f) {
                            LinearProgressIndicator(
                                progress = { prathamDl.progress },
                                modifier = Modifier.fillMaxWidth(),
                                color = VdColors.Accent,
                                trackColor = VdColors.Elevated,
                            )
                        } else {
                            LinearProgressIndicator(modifier = Modifier.fillMaxWidth(), color = VdColors.Accent)
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(prathamDl.statusText, color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp, modifier = Modifier.weight(1f))
                            TextButton(onClick = { VoiceDownloader.cancel(prathamEntry.id) }) {
                                Text("रद्द करें", color = VdColors.Gold)
                            }
                        }
                    } else {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(
                                onClick = { VoiceDownloader.start(context, prathamEntry, prefs) },
                                colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                            ) {
                                Icon(Icons.Filled.Download, null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("डाउनलोड करें (~64 MB)", fontWeight = FontWeight.Bold)
                            }
                            TextButton(onClick = { onSwitchTab(AppTab.SETTINGS) }) {
                                Text("सभी आवाज़ें", color = VdColors.Accent)
                            }
                        }
                    }
                    voiceError?.let { Text("⚠ $it", color = VdColors.Gold, fontSize = 12.sp) }
                }
            }
        }

        // Dub target language chips
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("किस भाषा में सुनना है?", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                DubLanguage.entries.forEach { l ->
                    FilterChip(
                        selected = prefs.target == l,
                        onClick = { prefs.changeTarget(l) },
                        label = { Text(l.title) },
                    )
                }
            }
        }

        // Continue Watching strip
        if (continueItems.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("जहाँ छोड़ा था वहाँ से देखें", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    continueItems.forEach { entry ->
                        ContinueCard(entry) { onGoRoute(Route.Local(entry.source, entry.title)) }
                    }
                }
            }
        }

        // Primary Actions Grid: Open file, मेरी वीडियो, Web, YouTube
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                HomeActionCard(
                    title = "फाइल खोलें",
                    subtitle = "MP4, MKV, AVI, MOV",
                    icon = Icons.Filled.FolderOpen,
                    modifier = Modifier.weight(1f),
                ) {
                    picker.launch(arrayOf("video/*", "audio/*", "application/octet-stream"))
                }
                HomeActionCard(
                    title = "मेरी वीडियो",
                    subtitle = "लाइब्रेरी और फोल्डर",
                    icon = Icons.Filled.VideoLibrary,
                    modifier = Modifier.weight(1f),
                ) {
                    onSwitchTab(AppTab.VIDEOS)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                HomeActionCard(
                    title = "YouTube डब",
                    subtitle = "YouTube CC + OCR",
                    icon = Icons.Filled.SmartDisplay,
                    modifier = Modifier.weight(1f),
                ) {
                    onGoRoute(Route.Web("https://m.youtube.com"))
                }
                HomeActionCard(
                    title = "वेब ब्राउज़र",
                    subtitle = "लाइव डब + डाउनलोड",
                    icon = Icons.Filled.Language,
                    modifier = Modifier.weight(1f),
                ) {
                    onSwitchTab(AppTab.WEB)
                }
            }
        }

        // Paste link card (Play/Dub OR Download directly)
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = VdColors.CardBg,
            border = if (detectedYtId != null) BorderStroke(1.dp, VdColors.Accent.copy(alpha = 0.55f)) else null,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("लिंक पेस्ट करें (YouTube / वेब / वीडियो लिंक)", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                OutlinedTextField(
                    value = link,
                    onValueChange = { link = it },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("https://youtube.com/... या वीडियो लिंक") },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = {
                        LinkRouter.normalize(link)?.let { normalized ->
                            val ytId = LinkRouter.youtubeId(normalized)
                            if (ytId != null) onChooseYouTube(ytId) else onGoRoute(LinkRouter.route(normalized))
                        }
                    }),
                    trailingIcon = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (link.isNotEmpty()) {
                                IconButton(onClick = { link = "" }, modifier = Modifier.size(34.dp)) {
                                    Icon(Icons.Filled.Close, "साफ़ करें", tint = VdColors.TextSecondary, modifier = Modifier.size(18.dp))
                                }
                            }
                            IconButton(
                                onClick = {
                                    clipboard.getText()?.text?.trim()?.takeIf { it.isNotEmpty() }?.let { link = it }
                                },
                                modifier = Modifier.size(38.dp),
                            ) {
                                Icon(Icons.Filled.ContentPaste, "पेस्ट करें", tint = VdColors.Accent, modifier = Modifier.size(20.dp))
                            }
                        }
                    },
                )
                if (detectedYtId != null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Icon(Icons.Filled.SmartDisplay, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                        Text("YouTube लिंक — विकल्प चुनें:", color = VdColors.Accent, fontWeight = FontWeight.SemiBold, fontSize = 12.5.sp)
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    Button(
                        onClick = {
                            LinkRouter.normalize(link)?.let { normalized ->
                                onGoRoute(LinkRouter.route(normalized))
                            }
                        },
                        enabled = link.isNotBlank(),
                        colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                        modifier = Modifier.weight(1f).heightIn(min = 46.dp),
                    ) {
                        Icon(Icons.Filled.PlayArrow, null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("देखें और डब करें", fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    OutlinedButton(
                        onClick = {
                            LinkRouter.normalize(link)?.let { normalized ->
                                val ytId = LinkRouter.youtubeId(normalized)
                                if (ytId != null) {
                                    onDownloadYouTube(ytId)
                                } else {
                                    onGoRoute(Route.Download(normalized))
                                }
                            }
                        },
                        enabled = link.isNotBlank(),
                        border = BorderStroke(1.dp, if (detectedYtId != null) VdColors.Accent else VdColors.Border),
                        modifier = if (detectedYtId != null) Modifier.weight(1f).heightIn(min = 46.dp) else Modifier.heightIn(min = 46.dp),
                    ) {
                        Icon(Icons.Filled.Download, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("डाउनलोड", fontWeight = FontWeight.Bold, color = Color.White, maxLines = 1)
                    }
                }
            }
        }

        // Active Downloads summary if any
        val runningDls = videoDownloads.filter { it.isRunning }
        if (runningDls.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("चल रहे डाउनलोड", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                runningDls.forEach { dl ->
                    DownloadItemCard(dl, onOpen = { path -> onGoRoute(Route.Local(path, dl.title)) })
                }
            }
        }

        // Share tip card
        Surface(
            shape = RoundedCornerShape(14.dp),
            color = VdColors.CardBg.copy(alpha = 0.72f),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(Icons.Filled.Share, null, tint = VdColors.Accent, modifier = Modifier.size(22.dp))
                Column {
                    Text("Telegram, WhatsApp या गैलरी से", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
                    Text("वीडियो खोलें → Share → VaaniDub चुनें। वीडियो सीधा यहाँ खुलकर डब होगा।", color = VdColors.TextSecondary, fontSize = 12.sp)
                }
            }
        }

        Spacer(Modifier.height(12.dp))
    }
}

@Composable
private fun HomeActionCard(
    title: String,
    subtitle: String,
    icon: ImageVector,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = VdColors.CardBg,
        border = BorderStroke(1.dp, VdColors.Border),
        modifier = modifier.clickable(onClick = onClick),
    ) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(icon, null, tint = VdColors.Accent, modifier = Modifier.size(24.dp))
            Text(title, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.5.sp, maxLines = 1)
            Text(subtitle, color = VdColors.TextSecondary, fontSize = 11.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun ContinueCard(entry: WatchProgressEntry, onClick: () -> Unit) {
    val context = LocalContext.current
    var meta by remember(entry.source) { mutableStateOf(VideoMetaCache.peek(entry.source)) }
    LaunchedEffect(entry.source) {
        if (meta == null) meta = VideoMetaCache.load(context, entry.source)
    }
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = VdColors.CardBg,
        modifier = Modifier.width(164.dp).clickable(onClick = onClick),
    ) {
        Column {
            Box(Modifier.fillMaxWidth().height(92.dp).background(Color.Black)) {
                val bmp = meta?.thumbnail
                if (bmp != null) {
                    Image(bmp.asImageBitmap(), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                } else {
                    Icon(Icons.Filled.PlayCircle, null, tint = VdColors.Accent, modifier = Modifier.size(34.dp).align(Alignment.Center))
                }
                Text(
                    SystemInfo.formatClock(entry.positionSec),
                    color = Color.White,
                    fontSize = 10.sp,
                    modifier = Modifier.align(Alignment.BottomEnd).padding(6.dp)
                        .background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(4.dp))
                        .padding(horizontal = 5.dp, vertical = 2.dp),
                )
            }
            LinearProgressIndicator(
                progress = { entry.fraction },
                modifier = Modifier.fillMaxWidth().height(3.dp),
                color = VdColors.Accent,
                trackColor = VdColors.Elevated,
            )
            Text(
                entry.title.ifBlank { "वीडियो" },
                color = Color.White,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(8.dp),
            )
        }
    }
}

/** मेरी वीडियो library screen: app videos + user-picked SAF folders, thumbnails, duration, non-destructive remove. */
@Composable
fun MyVideosScreen(
    prefs: Prefs,
    onOpenVideo: (source: String, title: String) -> Unit,
    onOpenFile: (Uri) -> Unit,
    onNotify: (String) -> Unit,
    onChooseYouTube: (String) -> Unit = {},
    onOpenYouTube: (String) -> Unit = {},
    onDownloadYouTube: (String) -> Unit = {},
    onDownloadUrl: (String) -> Unit = {},
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    var items by remember { mutableStateOf<List<LibraryItem>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var showLinkBar by remember { mutableStateOf(false) }
    var linkInput by remember { mutableStateOf("") }
    val detectedBarYtId = remember(linkInput) { LinkRouter.normalize(linkInput)?.let { LinkRouter.youtubeId(it) } }
    val downloads by VideoDownloadManager.downloads.collectAsState()

    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri == null) {
            onNotify("फोल्डर नहीं चुना गया। आप कभी भी ‘फोल्डर जोड़ें’ से वीडियो फोल्डर जोड़ सकते हैं।")
            return@rememberLauncherForActivityResult
        }
        runCatching {
            context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            prefs.addSafFolder(uri.toString())
        }.onFailure {
            onNotify("फोल्डर की अनुमति नहीं मिली: ${it.message}")
        }
    }

    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let(onOpenFile)
    }

    LaunchedEffect(prefs.libraryVersion) {
        loading = true
        items = VideoLibrary.scanAll(context, prefs)
        loading = false
    }

    val safFolders = remember(prefs.libraryVersion) { prefs.safFolders() }

    Column(Modifier.fillMaxSize().background(VdColors.Deep).statusBarsPadding()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("मेरी वीडियो", color = Color.White, fontSize = 24.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            IconButton(onClick = { showLinkBar = !showLinkBar }) {
                Icon(Icons.Filled.Download, "लिंक से डाउनलोड", tint = if (showLinkBar) VdColors.Accent else Color.White)
            }
            TextButton(onClick = { folderPicker.launch(null) }) {
                Icon(Icons.Filled.CreateNewFolder, null, tint = VdColors.Accent, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                Text("फोल्डर जोड़ें", color = VdColors.Accent)
            }
            IconButton(onClick = { filePicker.launch(arrayOf("video/*", "audio/*", "application/octet-stream")) }) {
                Icon(Icons.Filled.Add, "फाइल खोलें", tint = Color.White)
            }
        }

        if (showLinkBar) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = VdColors.CardBg,
                border = BorderStroke(1.dp, if (detectedBarYtId != null) VdColors.Accent.copy(alpha = 0.6f) else VdColors.Border),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            ) {
                Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedTextField(
                            value = linkInput,
                            onValueChange = { linkInput = it },
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                            placeholder = { Text("YouTube या वीडियो लिंक पेस्ट करें", fontSize = 12.5.sp) },
                            textStyle = LocalTextStyle.current.copy(fontSize = 13.sp, color = Color.White),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                            keyboardActions = KeyboardActions(onGo = {
                                val normalized = LinkRouter.normalize(linkInput) ?: return@KeyboardActions
                                val ytId = LinkRouter.youtubeId(normalized)
                                linkInput = ""
                                showLinkBar = false
                                if (ytId != null) onChooseYouTube(ytId) else onDownloadUrl(normalized)
                            }),
                            trailingIcon = {
                                IconButton(
                                    onClick = {
                                        clipboard.getText()?.text?.trim()?.takeIf { it.isNotEmpty() }?.let { linkInput = it }
                                    },
                                    modifier = Modifier.size(34.dp),
                                ) {
                                    Icon(Icons.Filled.ContentPaste, "पेस्ट", tint = VdColors.Accent, modifier = Modifier.size(18.dp))
                                }
                            },
                        )
                        if (detectedBarYtId == null) {
                            Button(
                                onClick = {
                                    val normalized = LinkRouter.normalize(linkInput) ?: return@Button
                                    val ytId = LinkRouter.youtubeId(normalized)
                                    linkInput = ""
                                    showLinkBar = false
                                    if (ytId != null) onDownloadYouTube(ytId) else onDownloadUrl(normalized)
                                },
                                enabled = linkInput.isNotBlank(),
                                colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                            ) {
                                Text("डाउनलोड", fontWeight = FontWeight.Bold, fontSize = 12.5.sp)
                            }
                        }
                    }

                    if (detectedBarYtId != null) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                            Button(
                                onClick = {
                                    val id = detectedBarYtId
                                    linkInput = ""
                                    showLinkBar = false
                                    onOpenYouTube(id)
                                },
                                colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                                modifier = Modifier.weight(1f),
                            ) {
                                Icon(Icons.Filled.PlayArrow, null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(4.dp))
                                Text("देखें और डब करें", fontWeight = FontWeight.Bold, fontSize = 12.5.sp, maxLines = 1)
                            }
                            OutlinedButton(
                                onClick = {
                                    val id = detectedBarYtId
                                    linkInput = ""
                                    showLinkBar = false
                                    onDownloadYouTube(id)
                                },
                                border = BorderStroke(1.dp, VdColors.Accent),
                                modifier = Modifier.weight(1f),
                            ) {
                                Icon(Icons.Filled.Download, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(4.dp))
                                Text("डाउनलोड", fontWeight = FontWeight.Bold, color = Color.White, fontSize = 12.5.sp, maxLines = 1)
                            }
                        }
                    }
                }
            }
        }

        if (safFolders.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                safFolders.forEach { f ->
                    val label = Uri.parse(f).lastPathSegment?.substringAfterLast(':')?.substringAfterLast('/') ?: "फोल्डर"
                    InputChip(
                        selected = true,
                        onClick = { prefs.removeSafFolder(f) },
                        label = { Text(label, fontSize = 12.sp) },
                        trailingIcon = { Icon(Icons.Filled.Close, "हटाएँ", modifier = Modifier.size(14.dp)) },
                    )
                }
            }
        }

        if (downloads.isNotEmpty()) {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                downloads.take(3).forEach { dl ->
                    DownloadItemCard(dl, onOpen = { path -> onOpenVideo(path, dl.title) })
                }
            }
        }

        when {
            loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = VdColors.Accent)
            }
            items.isEmpty() -> Column(
                Modifier.fillMaxSize().padding(32.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Icon(Icons.Filled.VideoLibrary, null, tint = VdColors.Accent.copy(alpha = 0.7f), modifier = Modifier.size(54.dp))
                Spacer(Modifier.height(12.dp))
                Text("अभी कोई वीडियो नहीं है", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 17.sp)
                Spacer(Modifier.height(6.dp))
                Text(
                    "अपने फोन का कोई फोल्डर जोड़ें (जैसे Movies / Downloads) या डाउनलोड किए वीडियो यहाँ अपने-आप दिखेंगे।",
                    color = VdColors.TextSecondary,
                    fontSize = 13.sp,
                )
                Spacer(Modifier.height(16.dp))
                Button(
                    onClick = { folderPicker.launch(null) },
                    colors = ButtonDefaults.buttonColors(containerColor = VdColors.Accent, contentColor = VdColors.OnAccent),
                ) {
                    Text("फोल्डर चुनें", fontWeight = FontWeight.Bold)
                }
            }
            else -> LazyColumn(
                Modifier.fillMaxSize(),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                items(items, key = { it.id }) { item ->
                    LibraryVideoRow(
                        item = item,
                        progress = prefs.watchProgress(item.source),
                        onPlay = { onOpenVideo(item.source, item.title) },
                        onRestart = {
                            prefs.clearWatchProgress(item.source)
                            onOpenVideo(item.source, item.title)
                        },
                        onRemoveFromLibrary = {
                            // Only removes entry from VaaniDub library — never deletes user's file!
                            VideoLibrary.removeFromLibrary(prefs, item)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun LibraryVideoRow(
    item: LibraryItem,
    progress: WatchProgressEntry?,
    onPlay: () -> Unit,
    onRestart: () -> Unit,
    onRemoveFromLibrary: () -> Unit,
) {
    val context = LocalContext.current
    var meta by remember(item.source) { mutableStateOf(VideoMetaCache.peek(item.source)) }
    var menuOpen by remember { mutableStateOf(false) }

    LaunchedEffect(item.source) {
        if (meta == null) meta = VideoMetaCache.load(context, item.source)
    }

    Surface(
        shape = RoundedCornerShape(12.dp),
        color = VdColors.CardBg,
        modifier = Modifier.fillMaxWidth().clickable(onClick = onPlay),
    ) {
        Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(width = 112.dp, height = 66.dp).clip(RoundedCornerShape(8.dp)).background(Color.Black)) {
                val bmp = meta?.thumbnail
                if (bmp != null) {
                    Image(bmp.asImageBitmap(), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                } else {
                    Icon(Icons.Filled.Movie, null, tint = VdColors.Accent.copy(alpha = 0.7f), modifier = Modifier.size(28.dp).align(Alignment.Center))
                }
                val dur = meta?.durationSec ?: 0.0
                if (dur > 0.5) {
                    Text(
                        SystemInfo.formatClock(dur),
                        color = Color.White,
                        fontSize = 10.sp,
                        modifier = Modifier.align(Alignment.BottomEnd).padding(4.dp)
                            .background(Color.Black.copy(alpha = 0.75f), RoundedCornerShape(4.dp))
                            .padding(horizontal = 4.dp, vertical = 1.dp),
                    )
                }
                if (progress != null && progress.fraction > 0.02f) {
                    LinearProgressIndicator(
                        progress = { progress.fraction },
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(3.dp),
                        color = VdColors.Accent,
                        trackColor = Color.White.copy(alpha = 0.2f),
                    )
                }
            }

            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(item.title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val info = listOfNotNull(
                    item.sourceLabel,
                    if (item.sizeBytes > 0) SystemInfo.formatBytes(item.sizeBytes) else null,
                ).joinToString(" · ")
                Text(info, color = VdColors.TextSecondary, fontSize = 11.5.sp, maxLines = 1)
            }

            Box {
                IconButton(onClick = { menuOpen = true }) {
                    Icon(Icons.Filled.MoreVert, "विकल्प", tint = VdColors.TextSecondary)
                }
                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }, containerColor = VdColors.CardBg) {
                    DropdownMenuItem(
                        text = { Text("चलाएँ", color = Color.White) },
                        onClick = { menuOpen = false; onPlay() },
                    )
                    if (progress != null) {
                        DropdownMenuItem(
                            text = { Text("शुरू से चलाएँ (0:00)", color = Color.White) },
                            onClick = { menuOpen = false; onRestart() },
                        )
                    }
                    DropdownMenuItem(
                        text = { Text("लाइब्रेरी से हटाएँ (फाइल सुरक्षित रहेगी)", color = VdColors.Gold) },
                        onClick = { menuOpen = false; onRemoveFromLibrary() },
                    )
                }
            }
        }
    }
}

@Composable
fun DownloadItemCard(dl: ActiveVideoDownload, onOpen: (String) -> Unit) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = VdColors.CardBg,
        border = BorderStroke(1.dp, VdColors.Border),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(dl.title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                when {
                    dl.isRunning -> TextButton(onClick = { VideoDownloadManager.cancel(dl.id) }) { Text("रद्द करें", color = VdColors.Gold, fontSize = 12.sp) }
                    dl.donePath != null -> TextButton(onClick = { onOpen(dl.donePath) }) { Text("चलाएँ", color = VdColors.Accent, fontSize = 12.sp) }
                    else -> IconButton(onClick = { VideoDownloadManager.dismiss(dl.id) }, modifier = Modifier.size(28.dp)) {
                        Icon(Icons.Filled.Close, "बंद करें", tint = VdColors.TextSecondary, modifier = Modifier.size(16.dp))
                    }
                }
            }
            if (dl.isRunning) {
                if (dl.progress >= 0f) {
                    LinearProgressIndicator(progress = { dl.progress }, modifier = Modifier.fillMaxWidth(), color = VdColors.Accent, trackColor = VdColors.Elevated)
                } else {
                    LinearProgressIndicator(modifier = Modifier.fillMaxWidth(), color = VdColors.Accent)
                }
                val bytesTxt = if (dl.totalBytes > 0) "${SystemInfo.formatBytes(dl.downloadedBytes)} / ${SystemInfo.formatBytes(dl.totalBytes)}"
                else SystemInfo.formatBytes(dl.downloadedBytes)
                Text("डाउनलोड हो रहा है… $bytesTxt", color = VdColors.TextSecondary, fontSize = 11.5.sp)
            } else if (dl.donePath != null) {
                Text("डाउनलोड पूरा — मेरी वीडियो में जुड़ गया", color = VdColors.Accent, fontSize = 12.sp)
            } else if (dl.cancelled) {
                Text("डाउनलोड रद्द किया गया", color = VdColors.TextSecondary, fontSize = 12.sp)
            } else if (dl.error != null) {
                Text("⚠ ${dl.error}", color = VdColors.Gold, fontSize = 12.sp)
            }
        }
    }
}

@Composable
fun DownloadScreen(
    prefs: Prefs,
    url: String,
    suggestedName: String?,
    onDoneOpen: (path: String, title: String) -> Unit,
    onOpenYouTubePlayer: (videoId: String) -> Unit = {},
    onOpenMyVideos: () -> Unit = {},
    onBack: () -> Unit,
) {
    val ytId = remember(url) { LinkRouter.youtubeId(url) }
    if (ytId != null) {
        Column(Modifier.fillMaxSize().background(VdColors.Deep)) {
            VdTopBar("YouTube डाउनलोड", onBack)
            YouTubeDownloadContent(
                prefs = prefs,
                videoId = ytId,
                onDismiss = onBack,
                onOpenLocal = onDoneOpen,
                onOpenYouTubePlayer = onOpenYouTubePlayer,
                onOpenMyVideos = onOpenMyVideos,
            )
        }
        return
    }

    val context = LocalContext.current
    val dlId = remember(url) { VideoDownloadManager.start(context, prefs, url, suggestedName) }
    val allDownloads by VideoDownloadManager.downloads.collectAsState()
    val dl = allDownloads.firstOrNull { it.id == dlId }

    LaunchedEffect(dl?.donePath) {
        dl?.donePath?.let { path -> onDoneOpen(path, dl.title) }
    }

    Column(Modifier.fillMaxSize().background(VdColors.Deep)) {
        VdTopBar("डाउनलोड", onBack)
        Column(
            Modifier.fillMaxSize().padding(28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Icon(Icons.Filled.CloudDownload, null, tint = VdColors.Accent, modifier = Modifier.size(48.dp))
            Spacer(Modifier.height(14.dp))
            Text(dl?.title ?: "वीडियो डाउनलोड हो रहा है…", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 17.sp)
            Spacer(Modifier.height(16.dp))
            if (dl != null && dl.isRunning) {
                if (dl.progress >= 0f) {
                    LinearProgressIndicator(progress = { dl.progress }, color = VdColors.Accent, trackColor = VdColors.Elevated, modifier = Modifier.fillMaxWidth())
                    Spacer(Modifier.height(8.dp))
                    Text("${(dl.progress * 100).toInt()}% · ${SystemInfo.formatBytes(dl.downloadedBytes)} / ${SystemInfo.formatBytes(dl.totalBytes)}", color = VdColors.TextSecondary, fontSize = 13.sp)
                } else {
                    CircularProgressIndicator(color = VdColors.Accent)
                    Spacer(Modifier.height(8.dp))
                    Text(SystemInfo.formatBytes(dl.downloadedBytes), color = VdColors.TextSecondary, fontSize = 13.sp)
                }
                Spacer(Modifier.height(20.dp))
                OutlinedButton(onClick = { VideoDownloadManager.cancel(dlId); onBack() }) {
                    Text("डाउनलोड रद्द करें", color = VdColors.Gold)
                }
            } else if (dl?.error != null) {
                Text("⚠ ${dl.error}", color = VdColors.Gold, fontSize = 14.sp)
                Spacer(Modifier.height(16.dp))
                Button(onClick = onBack) { Text("वापस जाएँ") }
            }
        }
    }
}
