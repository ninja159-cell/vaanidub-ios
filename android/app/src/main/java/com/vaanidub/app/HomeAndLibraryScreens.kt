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

    val openLink: () -> Unit = {
        LinkRouter.normalize(link)?.let { normalized ->
            val ytId = LinkRouter.youtubeId(normalized)
            if (ytId != null) onChooseYouTube(ytId) else onGoRoute(LinkRouter.route(normalized))
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(VdTokens.Ink)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(22.dp),
    ) {
        // Header: wordmark + settings
        Row(verticalAlignment = Alignment.CenterVertically) {
            var intro by remember { mutableStateOf(true) }
            LaunchedEffect(Unit) { kotlinx.coroutines.delay(2600); intro = false }
            LiveWaveform(active = intro, modifier = Modifier.size(width = 30.dp, height = 26.dp))
            Spacer(Modifier.width(10.dp))
            Text("VaaniDub", style = MaterialTheme.typography.titleLarge, color = VdTokens.Text, modifier = Modifier.weight(1f))
            Text(
                "v${BuildConfig.VERSION_NAME}",
                style = MaterialTheme.typography.labelSmall,
                color = VdTokens.TextMuted,
                modifier = Modifier.padding(end = 4.dp),
            )
            IconButton(onClick = { onSwitchTab(AppTab.SETTINGS) }) {
                Icon(Icons.Filled.Settings, "सेटिंग्स", tint = VdTokens.TextSecondary)
            }
        }

        // Hero: the one thing people come here to do — give a video, hear it in their language
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            EnterStagger("home-title", 0) {
                Text("कोई भी वीडियो,\nअपनी भाषा में सुनें", style = MaterialTheme.typography.displaySmall, color = VdTokens.Text)
            }
            EnterStagger("home-sub", 1) {
                Text(
                    "लिंक डालें या फ़ाइल खोलें। आवाज़ इसी फ़ोन पर बनती है — इंटरनेट पर कुछ नहीं भेजा जाता।",
                    style = MaterialTheme.typography.bodyMedium,
                    color = VdTokens.TextSecondary,
                )
            }
            EnterStagger("home-link", 2) {
            Surface(
                shape = MaterialTheme.shapes.large,
                color = VdTokens.Surface,
                border = BorderStroke(1.dp, if (detectedYtId != null) VdTokens.Marigold.copy(alpha = 0.6f) else VdTokens.Line),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    TextField(
                        value = link,
                        onValueChange = { link = it },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                        shape = MaterialTheme.shapes.medium,
                        placeholder = { Text("YouTube या वीडियो का लिंक", color = VdTokens.TextMuted) },
                        leadingIcon = { Icon(Icons.Filled.Link, null, tint = VdTokens.Lavender) },
                        colors = TextFieldDefaults.colors(
                            focusedContainerColor = VdTokens.SurfaceHigh,
                            unfocusedContainerColor = VdTokens.SurfaceHigh,
                            focusedIndicatorColor = Color.Transparent,
                            unfocusedIndicatorColor = Color.Transparent,
                            cursorColor = VdTokens.Marigold,
                        ),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { openLink() }),
                        trailingIcon = {
                            if (link.isNotEmpty()) {
                                IconButton(onClick = { link = "" }) {
                                    Icon(Icons.Filled.Close, "साफ़ करें", tint = VdTokens.TextMuted)
                                }
                            } else {
                                TextButton(onClick = {
                                    clipboard.getText()?.text?.trim()?.takeIf { it.isNotEmpty() }?.let { link = it }
                                }) {
                                    Text("पेस्ट", color = VdTokens.Marigold, style = MaterialTheme.typography.labelLarge)
                                }
                            }
                        },
                    )
                    androidx.compose.animation.AnimatedVisibility(visible = detectedYtId != null) {
                        Text("YouTube वीडियो मिला — देखें या डाउनलोड करें", style = MaterialTheme.typography.labelMedium, color = VdTokens.Marigold)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        val playPress = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
                        Button(
                            onClick = openLink,
                            interactionSource = playPress,
                            enabled = link.isNotBlank(),
                            shape = MaterialTheme.shapes.medium,
                            colors = ButtonDefaults.buttonColors(
                                disabledContainerColor = VdTokens.Marigold.copy(alpha = 0.22f),
                                disabledContentColor = VdTokens.Marigold.copy(alpha = 0.75f),
                            ),
                            contentPadding = PaddingValues(horizontal = 18.dp),
                            modifier = Modifier.weight(1f).height(52.dp).pressScale(playPress),
                        ) {
                            Icon(Icons.Filled.PlayArrow, null, modifier = Modifier.size(20.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("देखें और डब करें", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                        }
                        OutlinedButton(
                            onClick = {
                                LinkRouter.normalize(link)?.let { normalized ->
                                    val ytId = LinkRouter.youtubeId(normalized)
                                    if (ytId != null) onDownloadYouTube(ytId) else onGoRoute(Route.Download(normalized))
                                }
                            },
                            enabled = link.isNotBlank(),
                            shape = MaterialTheme.shapes.medium,
                            border = BorderStroke(1.dp, VdTokens.Line),
                            modifier = Modifier.height(52.dp),
                        ) {
                            Icon(Icons.Filled.Download, "डाउनलोड", tint = if (link.isNotBlank()) VdTokens.Text else VdTokens.TextMuted)
                        }
                    }
                }
            }
            }
        }

        // First-launch voice download (until a Hindi voice pack is installed or dismissed)
        androidx.compose.animation.AnimatedVisibility(
            visible = !hasHindiVoice && !prefs.voiceCardDismissed,
            enter = androidx.compose.animation.fadeIn() + androidx.compose.animation.expandVertically(),
            exit = androidx.compose.animation.fadeOut() + androidx.compose.animation.shrinkVertically(),
        ) {
            Surface(
                shape = MaterialTheme.shapes.large,
                color = VdTokens.MarigoldSoft,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.RecordVoiceOver, null, tint = VdTokens.Marigold, modifier = Modifier.size(22.dp))
                        Spacer(Modifier.width(10.dp))
                        Text("पहले हिंदी आवाज़ डाउनलोड करें", style = MaterialTheme.typography.titleMedium, color = VdTokens.Text, modifier = Modifier.weight(1f))
                        if (prathamDl == null) {
                            IconButton(onClick = { prefs.dismissVoiceCard() }, modifier = Modifier.size(32.dp)) {
                                Icon(Icons.Filled.Close, "बंद करें", tint = VdTokens.TextSecondary, modifier = Modifier.size(18.dp))
                            }
                        }
                    }
                    Text(
                        "\"प्रथम\" आवाज़ (~64 MB) एक बार डाउनलोड करें, फिर डब बिना इंटरनेट के चलेगा। तब तक फ़ोन की सिस्टम आवाज़ बोलेगी।",
                        style = MaterialTheme.typography.bodySmall,
                        color = VdTokens.TextSecondary,
                    )
                    if (prathamDl != null) {
                        if (prathamDl.progress >= 0f) {
                            LinearProgressIndicator(
                                progress = { prathamDl.progress },
                                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)),
                                color = VdTokens.Marigold,
                                trackColor = VdTokens.SurfaceHigh,
                            )
                        } else {
                            LinearProgressIndicator(modifier = Modifier.fillMaxWidth(), color = VdTokens.Marigold, trackColor = VdTokens.SurfaceHigh)
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(prathamDl.statusText, style = MaterialTheme.typography.bodySmall, color = VdTokens.Text, modifier = Modifier.weight(1f))
                            TextButton(onClick = { VoiceDownloader.cancel(prathamEntry.id) }) {
                                Text("रद्द करें", color = VdTokens.Coral)
                            }
                        }
                    } else {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                            Button(onClick = { VoiceDownloader.start(context, prathamEntry, prefs) }, shape = MaterialTheme.shapes.medium) {
                                Icon(Icons.Filled.Download, null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("डाउनलोड करें")
                            }
                            TextButton(onClick = { onSwitchTab(AppTab.SETTINGS) }) {
                                Text("सभी आवाज़ें", color = VdTokens.Marigold)
                            }
                        }
                    }
                    voiceError?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = VdTokens.Coral) }
                }
            }
        }

        // Language to hear
        EnterStagger("home-lang", 3) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SectionTitle("सुनने की भाषा")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                DubLanguage.entries.forEach { l ->
                    val sel = prefs.target == l
                    FilterChip(
                        selected = sel,
                        onClick = { prefs.changeTarget(l) },
                        label = { Text(l.title, style = MaterialTheme.typography.labelLarge) },
                        shape = RoundedCornerShape(50),
                        colors = FilterChipDefaults.filterChipColors(
                            containerColor = VdTokens.Surface,
                            labelColor = VdTokens.TextSecondary,
                            selectedContainerColor = VdTokens.Marigold,
                            selectedLabelColor = VdTokens.OnMarigold,
                        ),
                        border = FilterChipDefaults.filterChipBorder(
                            enabled = true, selected = sel,
                            borderColor = VdTokens.Line, selectedBorderColor = VdTokens.Marigold,
                        ),
                        modifier = Modifier.height(38.dp),
                    )
                }
            }
        }

        }

        // Continue watching
        if (continueItems.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                SectionTitle("जहाँ छोड़ा था")
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    continueItems.forEach { entry ->
                        ContinueCard(entry) { onGoRoute(Route.Local(entry.source, entry.title)) }
                    }
                }
            }
        }

        // Other ways to open a video — one grouped list, not a grid of look-alike tiles
        EnterStagger("home-open", 4) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SectionTitle("या यहाँ से खोलें")
            Surface(shape = MaterialTheme.shapes.large, color = VdTokens.Surface, modifier = Modifier.fillMaxWidth()) {
                Column {
                    HomeOpenRow("फ़ोन की वीडियो फ़ाइल", "MP4, MKV, AVI, MOV — सबटाइटल के साथ या बिना", Icons.Filled.FolderOpen) {
                        picker.launch(arrayOf("video/*", "audio/*", "application/octet-stream"))
                    }
                    RowDivider()
                    HomeOpenRow("मेरी वीडियो", "डाउनलोड की हुई और चुने हुए फ़ोल्डर", Icons.Filled.VideoLibrary) {
                        onSwitchTab(AppTab.VIDEOS)
                    }
                    RowDivider()
                    HomeOpenRow("YouTube पर ढूँढें", "कैप्शन से तुरंत डब, न हों तो स्क्रीन से पढ़कर", Icons.Filled.SmartDisplay) {
                        onGoRoute(Route.Web("https://m.youtube.com"))
                    }
                    RowDivider()
                    HomeOpenRow("कोई भी वेबसाइट", "वेब पर चलती वीडियो का लाइव डब", Icons.Filled.Language) {
                        onSwitchTab(AppTab.WEB)
                    }
                }
            }
        }

        }

        // Running downloads
        val runningDls = videoDownloads.filter { it.isRunning }
        if (runningDls.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                SectionTitle("चल रहे डाउनलोड")
                runningDls.forEach { dl ->
                    DownloadItemCard(dl, onOpen = { path -> onGoRoute(Route.Local(path, dl.title)) })
                }
            }
        }

        // Footnote: sharing into the app
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(horizontal = 4.dp)) {
            Icon(Icons.Filled.Share, null, tint = VdTokens.TextMuted, modifier = Modifier.size(18.dp).padding(top = 2.dp))
            Text(
                "Telegram, WhatsApp या गैलरी में वीडियो पर Share दबाकर VaaniDub चुनें — वीडियो सीधा यहाँ खुलकर डब होगा।",
                style = MaterialTheme.typography.bodySmall,
                color = VdTokens.TextMuted,
            )
        }

        Spacer(Modifier.height(8.dp))
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, style = MaterialTheme.typography.titleMedium, color = VdTokens.Text)
}

@Composable
private fun RowDivider() {
    HorizontalDivider(color = VdTokens.Line, thickness = 1.dp, modifier = Modifier.padding(start = 70.dp))
}

@Composable
private fun HomeOpenRow(title: String, subtitle: String, icon: ImageVector, onClick: () -> Unit) {
    val press = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    Row(
        Modifier
            .fillMaxWidth()
            .pressScale(press)
            .clickable(interactionSource = press, indication = androidx.compose.material3.ripple(), onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(40.dp).background(VdTokens.SurfaceHigh, RoundedCornerShape(12.dp)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, null, tint = VdTokens.Lavender, modifier = Modifier.size(22.dp))
        }
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleSmall, color = VdTokens.Text, maxLines = 1)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = VdTokens.TextMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Icon(Icons.Filled.ChevronRight, null, tint = VdTokens.TextMuted, modifier = Modifier.size(20.dp))
    }
}

/** The VaaniDub mark: five voice bars, marigold (the dub) fading into lavender (the original). */
@Composable
fun VoiceMark(modifier: Modifier = Modifier) {
    androidx.compose.foundation.Canvas(modifier) {
        val heights = listOf(0.45f, 0.75f, 1f, 0.6f, 0.3f)
        val bw = size.width / 9f
        heights.forEachIndexed { i, h ->
            val x = bw * (i * 2)
            val bh = size.height * h
            drawRoundRect(
                color = if (i < 3) VdTokens.Marigold else VdTokens.Lavender,
                topLeft = androidx.compose.ui.geometry.Offset(x, (size.height - bh) / 2f),
                size = androidx.compose.ui.geometry.Size(bw, bh),
                cornerRadius = androidx.compose.ui.geometry.CornerRadius(bw / 2f, bw / 2f),
            )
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
        shape = MaterialTheme.shapes.medium,
        color = VdTokens.Surface,
        modifier = Modifier.width(176.dp).clickable(onClick = onClick),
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
            Text("मेरी वीडियो", style = MaterialTheme.typography.headlineMedium, color = VdTokens.Text, modifier = Modifier.weight(1f))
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
