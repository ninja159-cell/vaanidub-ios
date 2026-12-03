@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.vaanidub.app

import androidx.compose.ui.focus.focusRequester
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
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.detectTapGestures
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
import kotlinx.coroutines.launch
import androidx.compose.ui.text.withStyle
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.animation.core.animateFloat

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
    val linkFocus = remember { androidx.compose.ui.focus.FocusRequester() }
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    val detectedYtId = remember(link) { LinkRouter.normalize(link)?.let { LinkRouter.youtubeId(it) } }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let(onOpenFile)
    }

    val voiceDownloads by VoiceDownloader.active.collectAsState()
    val voiceError by VoiceDownloader.lastError.collectAsState()

    var hasHindiVoice by remember { mutableStateOf(true) }
    LaunchedEffect(prefs.voiceVersion) {
        hasHindiVoice = withContext(Dispatchers.IO) { VoiceLibrary.hasHindiPacks(context) }
    }
    val prathamEntry = remember { OfficialVoiceCatalog.byId("pratham")!! }
    val prathamDl = voiceDownloads[prathamEntry.id]


    val openLink: () -> Unit = {
        LinkRouter.normalize(link)?.let { normalized ->
            val ytId = LinkRouter.youtubeId(normalized)
            if (ytId != null) onChooseYouTube(ytId) else onGoRoute(LinkRouter.route(normalized))
        }
    }

    var pickingLanguage by remember { mutableStateOf(false) }

    // Home fits one screen (no scrolling): header, the live prism (takes the height that is
    // left), title, link card and one row of other ways in. Continue-watching, downloads and the
    // share tip are in "मेरी वीडियो"; languages + voices open from the prism's language button.
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    // leaving the link box (back closes the keyboard, or a tap elsewhere) brings the tab bar back
    androidx.activity.compose.BackHandler(enabled = HomeTyping.linkFocused.value) { focusManager.clearFocus() }
    DisposableEffect(Unit) { onDispose { HomeTyping.linkFocused.value = false } }
    Column(
        Modifier
            .fillMaxSize()
            .pointerInput(Unit) { detectTapGestures { focusManager.clearFocus() } }
            .statusBarsPadding()
            .padding(horizontal = 18.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        // Header: waveform wordmark · on-device status · glass settings button
        Row(verticalAlignment = Alignment.CenterVertically) {
            var intro by remember { mutableStateOf(true) }
            LaunchedEffect(Unit) { kotlinx.coroutines.delay(2600); intro = false }
            LiveWaveform(active = intro, modifier = Modifier.size(width = 30.dp, height = 26.dp), color = VdTokens.Blue, restColor = VdTokens.Blue)
            Spacer(Modifier.width(9.dp))
            Text(
                androidx.compose.ui.text.buildAnnotatedString {
                    withStyle(androidx.compose.ui.text.SpanStyle(color = VdTokens.Text)) { append("वाणी") }
                    withStyle(androidx.compose.ui.text.SpanStyle(color = VdTokens.Blue)) { append("डब") }
                },
                style = MaterialTheme.typography.titleLarge,
            )
            Spacer(Modifier.weight(1f))
            OnDevicePill()
            Spacer(Modifier.width(10.dp))
            val setPress = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
            Box(
                Modifier
                    .size(46.dp)
                    .pressScale(setPress)
                    .glass(CircleShape, fill = VdTokens.GlassStrong)
                    .clickable(interactionSource = setPress, indication = androidx.compose.material3.ripple()) { onSwitchTab(AppTab.SETTINGS) },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Filled.Settings, "सेटिंग्स", tint = VdTokens.Text, modifier = Modifier.size(24.dp))
            }
        }

        // 3D hero: many scripts in → glass prism → Hindi out
        Box(Modifier.fillMaxWidth().weight(1f).heightIn(min = 120.dp, max = 260.dp)) {
            EnterStagger("home-hero", 0) {
                PrismHero(
                    sourceLabel = "कोई भी भाषा",
                    targetLabel = prefs.target.hindiName,
                    outGlyphs = heroGlyphs(prefs.target),
                    onPickLanguage = { pickingLanguage = true },
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }

        EnterStagger("home-title", 1) {
            Text(
                "कोई भी वीडियो,\nअपनी भाषा में सुनें",
                style = MaterialTheme.typography.headlineMedium.copy(fontWeight = FontWeight.ExtraBold),
                color = VdTokens.Text,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        // Link card: input + paste, primary action + download, Hinglish & speed pills
        EnterStagger("home-link", 2) {
            Column(
                Modifier.fillMaxWidth().glass(RoundedCornerShape(26.dp)).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .height(54.dp)
                        .glass(RoundedCornerShape(50), fill = VdTokens.GlassStrong, rim = if (detectedYtId != null) VdTokens.Blue.copy(alpha = 0.7f) else VdTokens.GlassRim)
                        .padding(start = 18.dp, end = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.weight(1f)) {
                        if (link.isEmpty()) Text("यूट्यूब या वीडियो का लिंक", style = MaterialTheme.typography.bodyLarge, color = VdTokens.TextMuted)
                        androidx.compose.foundation.text.BasicTextField(
                            value = link,
                            onValueChange = { link = it },
                            singleLine = true,
                            textStyle = MaterialTheme.typography.bodyLarge.copy(color = VdTokens.Text),
                            cursorBrush = androidx.compose.ui.graphics.SolidColor(VdTokens.Blue),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                            keyboardActions = KeyboardActions(onGo = { openLink() }),
                            modifier = Modifier.fillMaxWidth().focusRequester(linkFocus)
                                .onFocusChanged { HomeTyping.linkFocused.value = it.isFocused },
                        )
                    }
                    if (link.isNotEmpty()) {
                        IconButton(onClick = { link = "" }) { Icon(Icons.Filled.Close, "साफ़ करें", tint = VdTokens.TextMuted) }
                    } else {
                        val pastePress = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
                        Box(
                            Modifier
                                .height(42.dp)
                                .pressScale(pastePress)
                                .glow(VdTokens.Blue, 18.dp)
                                .background(VdTokens.PrimaryGradient, RoundedCornerShape(50))
                                .clip(RoundedCornerShape(50))
                                .clickable(interactionSource = pastePress, indication = androidx.compose.material3.ripple()) {
                                    clipboard.getText()?.text?.trim()?.takeIf { it.isNotEmpty() }?.let { link = it }
                                }
                                .padding(horizontal = 18.dp),
                            contentAlignment = Alignment.Center,
                        ) { Text("पेस्ट", style = MaterialTheme.typography.labelLarge, color = Color.White) }
                    }
                }
                androidx.compose.animation.AnimatedVisibility(visible = detectedYtId != null) {
                    Text("यूट्यूब वीडियो मिला — देखें या डाउनलोड करें", style = MaterialTheme.typography.labelMedium, color = VdTokens.Cyan, modifier = Modifier.padding(start = 8.dp))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    val playPress = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
                    val enabled = link.isNotBlank()
                    Row(
                        Modifier
                            .weight(1f)
                            .height(56.dp)
                            .pressScale(playPress)
                            .glow(VdTokens.Blue, 26.dp, alpha = if (enabled) 0.55f else 0.25f)
                            .background(VdTokens.PrimaryGradient, RoundedCornerShape(50))
                            .clip(RoundedCornerShape(50))
                            .clickable(interactionSource = playPress, indication = androidx.compose.material3.ripple(), onClick = {
                                // empty link: put the cursor in the link box (like iOS) instead of doing nothing
                                if (enabled) openLink() else { runCatching { linkFocus.requestFocus() }; keyboard?.show() }
                            })
                            .graphicsLayer { alpha = if (enabled) 1f else 0.72f },
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Filled.PlayArrow, null, tint = Color.White, modifier = Modifier.size(24.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("देखें और डब करें", style = MaterialTheme.typography.titleMedium, color = Color.White)
                    }
                    val dlPress = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
                    Box(
                        Modifier
                            .size(56.dp)
                            .pressScale(dlPress)
                            .glass(CircleShape, fill = VdTokens.GlassStrong)
                            .clickable(interactionSource = dlPress, indication = androidx.compose.material3.ripple()) {
                                LinkRouter.normalize(link)?.let { normalized ->
                                    val ytId = LinkRouter.youtubeId(normalized)
                                    if (ytId != null) onDownloadYouTube(ytId) else onGoRoute(Route.Download(normalized))
                                }
                            },
                        contentAlignment = Alignment.Center,
                    ) { Icon(Icons.Filled.Download, "डाउनलोड", tint = VdTokens.Text) }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    GlassPill(
                        text = if (prefs.hinglish) "हिंग्लिश" else "शुद्ध हिंदी",
                        icon = Icons.Filled.Translate,
                        active = prefs.hinglish,
                        modifier = Modifier.weight(1f),
                    ) { prefs.changeHinglish(!prefs.hinglish) }
                    GlassPill(
                        text = "${formatSpeed(prefs.videoSpeed)} रफ़्तार",
                        icon = Icons.Filled.Speed,
                        active = prefs.videoSpeed != 1f,
                        modifier = Modifier.weight(1f),
                    ) { prefs.cycleVideoSpeed() }
                }
            }
        }

        // Other ways to open a video: one row of three tiles
        EnterStagger("home-open", 3) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                HomeOpenTile("फ़ोन की फ़ाइल", Icons.Filled.FolderOpen, VdTokens.Blue, Modifier.weight(1f)) {
                    picker.launch(arrayOf("video/*", "audio/*", "application/octet-stream"))
                }
                HomeOpenTile("यूट्यूब", Icons.Filled.SmartDisplay, Color(0xFFFF5A5A), Modifier.weight(1f)) {
                    onGoRoute(Route.Web("https://m.youtube.com"))
                }
                HomeOpenTile("वेबसाइट", Icons.Filled.Language, VdTokens.Cyan, Modifier.weight(1f)) {
                    onSwitchTab(AppTab.WEB)
                }
            }
        }
    }

    if (pickingLanguage) {
        ModalBottomSheet(
            onDismissRequest = { pickingLanguage = false },
            containerColor = VdTokens.Ink,
            // open fully: language, voices and "ठीक है" must all be visible without dragging
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        ) {
            Column(
                Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(horizontal = 20.dp).padding(bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Text("डब किस भाषा में सुनें?", style = MaterialTheme.typography.titleLarge, color = VdTokens.Text)
                Text("वीडियो किसी भी भाषा में हो, आवाज़ इसी भाषा में डब होकर सुनाई देगी।", style = MaterialTheme.typography.bodyMedium, color = VdTokens.TextMuted)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                    DubLanguage.entries.forEach { l -> LanguageChip(l.hindiName, prefs.target == l) { prefs.changeTarget(l) } }
                }
                // the voice is a separate choice: any voice speaks the language picked above
                Text("आवाज़ — कौन बोले", style = MaterialTheme.typography.titleMedium, color = VdTokens.Text)
                val crossOk = prefs.target == DubLanguage.HI || prefs.target == DubLanguage.EN
                Text(
                    if (crossOk) "कोई भी आवाज़ चुनें — वो ${prefs.target.hindiName} ही बोलेगी।" else "इस भाषा के लिए आवाज़ अपने-आप चुनी जाती है।",
                    style = MaterialTheme.typography.bodySmall, color = VdTokens.TextMuted,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                    AutoVoiceCard(prefs, Modifier.width(150.dp))
                    if (crossOk) {
                        listOf(
                            Triple("pratham", null, "प्रथम • हिंदी आदमी"),
                            Triple("priyamvada", null, "प्रियंवदा • हिंदी औरत"),
                            Triple("en-joe", null, "जो • अंग्रेज़ी आदमी"),
                            Triple("en-alba", null, "एल्बा • ब्रिटिश औरत"),
                            Triple("kokoro", VoicePack.KOKORO_AM_MICHAEL, "माइकल • अंग्रेज़ी आदमी"),
                            Triple("kokoro", VoicePack.KOKORO_AF_HEART, "हार्ट • अंग्रेज़ी औरत"),
                        ).forEach { (id, sid, label) ->
                            VoiceCard(packId = id, sid = sid, label = label, prefs = prefs, download = voiceDownloads[id], modifier = Modifier.width(168.dp))
                        }
                    }
                }
                voiceError?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = VdTokens.Coral) }
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(50.dp)
                        .clip(RoundedCornerShape(50))
                        .background(VdTokens.PrimaryGradient, RoundedCornerShape(50))
                        .clickable { pickingLanguage = false },
                    contentAlignment = Alignment.Center,
                ) { Text("ठीक है", style = MaterialTheme.typography.titleMedium, color = Color.White) }
            }
        }
    }
}

private fun heroGlyphs(l: DubLanguage): List<String> = when (l) {
    DubLanguage.HI -> listOf("अ", "हिं", "व", "नी", "दी", "भा")
    DubLanguage.EN -> listOf("A", "Hi", "b", "C", "D", "E")
    DubLanguage.JA -> listOf("あ", "日", "い", "本", "語", "う")
    DubLanguage.ZH -> listOf("中", "你", "文", "好", "语", "音")
}

@Composable
private fun HomeOpenTile(title: String, icon: ImageVector, tint: Color, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val press = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    Column(
        modifier
            .heightIn(min = 76.dp)
            .pressScale(press)
            .glass(RoundedCornerShape(18.dp))
            .clip(RoundedCornerShape(18.dp))
            .clickable(interactionSource = press, indication = androidx.compose.material3.ripple(), onClick = onClick)
            .padding(vertical = 10.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Box(Modifier.size(38.dp).background(tint.copy(alpha = 0.16f), RoundedCornerShape(11.dp)), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = tint, modifier = Modifier.size(20.dp))
        }
        Spacer(Modifier.height(6.dp))
        Text(title, style = MaterialTheme.typography.labelLarge, color = VdTokens.Text, maxLines = 1)
    }
}

/** Sharing into the app (moved here from Home). */
@Composable
private fun ShareTip() {
    Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(horizontal = 4.dp, vertical = 8.dp)) {
        Icon(Icons.Filled.Share, null, tint = VdTokens.TextMuted, modifier = Modifier.size(18.dp).padding(top = 2.dp))
        Text(
            "टेलीग्राम, व्हाट्सऐप या गैलरी में वीडियो पर शेयर दबाकर वाणीडब चुनें — वीडियो सीधा यहाँ खुलकर डब होगा।",
            style = MaterialTheme.typography.bodySmall,
            color = VdTokens.TextMuted,
        )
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
        color = Color(0x14FFFFFF),
        border = BorderStroke(1.dp, VdTokens.GlassRim),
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
    val continueItems = remember(prefs.libraryVersion) { prefs.allWatchProgress().take(8) }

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
                            placeholder = { Text("यूट्यूब या वीडियो लिंक पेस्ट करें", fontSize = 12.5.sp) },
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
                    "अपने फ़ोन का कोई फ़ोल्डर जोड़ें (जैसे मूवीज़ या डाउनलोड्स) — डाउनलोड किए वीडियो भी यहाँ अपने-आप दिखेंगे।",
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
                Spacer(Modifier.height(20.dp))
                ShareTip()
            }
            else -> LazyColumn(
                Modifier.fillMaxSize(),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // "जहाँ छोड़ा था" (moved here from Home so Home fits one screen)
                if (continueItems.isNotEmpty()) {
                    item(key = "continue") {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(bottom = 6.dp)) {
                            SectionTitle("जहाँ छोड़ा था")
                            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                continueItems.forEach { entry -> ContinueCard(entry) { onOpenVideo(entry.source, entry.title) } }
                            }
                        }
                    }
                }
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
                item(key = "share-tip") { ShareTip() }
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


// ───────────────── concept components ─────────────────

/** Soft coloured glow under a control (the concept's neon-blue buttons). */
fun Modifier.glow(color: Color, radius: androidx.compose.ui.unit.Dp, alpha: Float = 0.5f): Modifier = this.drawBehind {
    val r = radius.toPx()
    drawRoundRect(
        brush = androidx.compose.ui.graphics.Brush.radialGradient(
            listOf(color.copy(alpha = alpha), Color.Transparent),
            center = center.copy(y = center.y + r * 0.25f),
            radius = size.width / 2f + r,
        ),
        topLeft = androidx.compose.ui.geometry.Offset(-r, -r * 0.4f),
        size = androidx.compose.ui.geometry.Size(size.width + 2 * r, size.height + r * 1.4f),
        cornerRadius = androidx.compose.ui.geometry.CornerRadius(size.height, size.height),
    )
}

@Composable
private fun OnDevicePill() {
    // Gentle 15 fps pulse, read only while drawing (no recomposition, no 120 Hz redraws).
    val pulse = androidx.compose.runtime.remember { androidx.compose.runtime.mutableFloatStateOf(1f) }
    androidx.compose.runtime.LaunchedEffect(Unit) {
        val t0 = System.nanoTime()
        while (true) {
            val ph = ((System.nanoTime() - t0) / 1_000_000L % 2200L) / 2200f
            pulse.floatValue = 0.45f + 0.55f * (0.5f - 0.5f * kotlin.math.cos(ph * 2f * Math.PI.toFloat()))
            kotlinx.coroutines.delay(66)
        }
    }
    Row(
        Modifier.height(40.dp).glass(RoundedCornerShape(50), fill = VdTokens.GlassStrong).padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(10.dp)
                .drawBehind { drawCircle(VdTokens.Green.copy(alpha = 0.35f * pulse.floatValue), radius = size.minDimension * 1.1f) }
                .background(VdTokens.Green, CircleShape),
        )
        Spacer(Modifier.width(8.dp))
        Text("फ़ोन में ही अनुवाद", style = MaterialTheme.typography.labelLarge, color = VdTokens.TextSecondary)
    }
}

@Composable
private fun GlassPill(text: String, icon: ImageVector, active: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val press = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    val rim by androidx.compose.animation.animateColorAsState(if (active) VdTokens.Blue.copy(alpha = 0.75f) else VdTokens.GlassRim, label = "pillRim")
    Row(
        modifier
            .height(48.dp)
            .pressScale(press)
            .glass(RoundedCornerShape(50), fill = Color(0x0DFFFFFF), rim = rim)
            .clickable(interactionSource = press, indication = androidx.compose.material3.ripple(), onClick = onClick)
            .padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, tint = if (active) VdTokens.Lavender else VdTokens.TextSecondary, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        androidx.compose.animation.AnimatedContent(text, label = "pillText") { t ->
            Text(t, style = MaterialTheme.typography.titleSmall, color = VdTokens.Text, maxLines = 1)
        }
    }
}

@Composable
private fun LanguageChip(title: String, selected: Boolean, onClick: () -> Unit) {
    val press = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    val shape = RoundedCornerShape(50)
    Row(
        Modifier
            .height(50.dp)
            .pressScale(press)
            .then(if (selected) Modifier.glow(VdTokens.Blue, 18.dp, 0.6f).background(VdTokens.PrimaryGradient, shape) else Modifier.glass(shape, fill = Color(0x0DFFFFFF)))
            .clip(shape)
            .clickable(interactionSource = press, indication = androidx.compose.material3.ripple(), onClick = onClick)
            .padding(horizontal = 20.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, style = MaterialTheme.typography.titleMedium, color = if (selected) Color.White else VdTokens.TextSecondary)
        androidx.compose.animation.AnimatedVisibility(selected) {
            Row {
                Spacer(Modifier.width(10.dp))
                LiveWaveform(active = true, modifier = Modifier.size(width = 22.dp, height = 18.dp), color = Color.White, restColor = Color.White)
            }
        }
    }
}

/** True while the home link box has focus (the tab bar steps aside so it does not cover it). */
object HomeTyping { val linkFocused = mutableStateOf(false) }

/** "अपने-आप": the app picks a voice that matches each speaker (man / woman) in the chosen language. */
@Composable
private fun AutoVoiceCard(prefs: Prefs, modifier: Modifier = Modifier) {
    val chosen = prefs.voiceVersion.let { !prefs.voiceId(prefs.target).startsWith("pack:") }
    Column(
        modifier
            .height(92.dp)
            .glass(RoundedCornerShape(22.dp), rim = if (chosen) VdTokens.Blue.copy(alpha = 0.7f) else VdTokens.GlassRim)
            .clickable { prefs.setVoiceId(prefs.target, "") }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Text("अपने-आप", style = MaterialTheme.typography.titleMedium, color = VdTokens.Text, maxLines = 1)
        Text("आदमी/औरत देखकर", style = MaterialTheme.typography.bodySmall, color = VdTokens.TextSecondary, maxLines = 1)
    }
}

/** Voice card: tap to download (circular progress) or, once installed, to choose it and hear a sample. */
@Composable
private fun VoiceCard(packId: String, sid: Int?, label: String, prefs: Prefs, download: VoiceDownloadState?, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val entry = remember(packId) { OfficialVoiceCatalog.byId(packId) }
    // the voice says the CHOSEN language (prefs.target), whatever language the voice was made for
    val lang = prefs.target
    var installed by remember(packId) { mutableStateOf(false) }
    LaunchedEffect(packId, prefs.voiceVersion, download) {
        installed = withContext(Dispatchers.IO) { VoiceLibrary.isInstalled(context, packId) }
    }
    val player = remember { PcmPlayer() }
    var previewing by remember { mutableStateOf(false) }
    val current = prefs.voiceVersion.let { prefs.voiceId(lang) }
    val chosen = if (sid != null) current == "pack:$packId:$sid" else current.startsWith("pack:$packId:")
    val press = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    Column(
        modifier
            .height(92.dp)
            .pressScale(press)
            .glass(RoundedCornerShape(22.dp), rim = if (chosen) VdTokens.Blue.copy(alpha = 0.7f) else VdTokens.GlassRim)
            .clickable(interactionSource = press, indication = androidx.compose.material3.ripple()) {
                if (entry == null) return@clickable
                if (!installed) {
                    if (download == null) VoiceDownloader.start(context, entry, prefs) else VoiceDownloader.cancel(entry.id)
                    return@clickable
                }
                scope.launch {
                    val pack = withContext(Dispatchers.IO) { VoiceLibrary.packs(context).firstOrNull { it.name == packId } }
                    if (pack == null) return@launch
                    val spk = (if (sid != null) pack.speakers.firstOrNull { it.sid == sid } else pack.speakers.firstOrNull()) ?: return@launch
                    prefs.setVoiceId(lang, spk.id)
                    previewing = true
                    val sample = if (lang == DubLanguage.EN) "Hello friends, today we begin a new story." else "नमस्ते दोस्तों, आज हम एक नई कहानी शुरू करते हैं।"
                    val pcm = withContext(Dispatchers.IO) { pack.synthesize(sample, spk.sid, 1f, lang.code) }
                    if (pcm != null) player.play(pcm.first, pcm.second) { previewing = false } else previewing = false
                }
            }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, style = MaterialTheme.typography.titleMedium, color = VdTokens.Text, maxLines = 1)
        if (installed) {
            LiveWaveform(active = previewing, modifier = Modifier.fillMaxWidth().height(26.dp), color = VdTokens.Cyan, restColor = VdTokens.Blue.copy(alpha = 0.6f))
        } else {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("(${entry?.approxMb ?: 64} एमबी)", style = MaterialTheme.typography.bodyMedium, color = VdTokens.TextSecondary, modifier = Modifier.weight(1f))
                Box(contentAlignment = Alignment.Center, modifier = Modifier.size(34.dp)) {
                    if (download != null) {
                        if (download.progress >= 0f) {
                            CircularProgressIndicator(progress = { download.progress }, modifier = Modifier.fillMaxSize(), color = VdTokens.Cyan, trackColor = VdTokens.BlueSoft, strokeWidth = 3.dp)
                        } else {
                            CircularProgressIndicator(modifier = Modifier.fillMaxSize(), color = VdTokens.Cyan, trackColor = VdTokens.BlueSoft, strokeWidth = 3.dp)
                        }
                    } else {
                        Box(Modifier.fillMaxSize().border(2.dp, VdTokens.Cyan.copy(alpha = 0.6f), CircleShape))
                    }
                    Icon(Icons.Filled.Download, "डाउनलोड", tint = VdTokens.Cyan, modifier = Modifier.size(16.dp))
                }
            }
        }
    }
    DisposableEffect(Unit) { onDispose { player.stop() } }
}

private fun formatSpeed(v: Float): String = if (v == kotlin.math.floor(v)) "${v.toInt()}.0×" else "${v}×"
