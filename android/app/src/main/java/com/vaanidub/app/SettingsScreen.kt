package com.vaanidub.app

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeUp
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.roundToInt

@Composable
fun SettingsScreen(prefs: Prefs) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val preview = remember { PcmPlayer() }
    DisposableEffect(Unit) { onDispose { preview.stop(); SystemTts.stop() } }

    val voiceDownloads by VoiceDownloader.active.collectAsState()
    val voiceDlError by VoiceDownloader.lastError.collectAsState()
    var importMsg by remember { mutableStateOf<String?>(null) }
    var ocrMenuOpen by remember { mutableStateOf(false) }

    val zipImporter = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        scope.launch {
            importMsg = "आवाज़ पैक जोड़ रहा हूँ…"
            importMsg = VoiceLibrary.importZip(context, uri).fold(
                onSuccess = {
                    prefs.bumpVoiceVersion()
                    "$it फाइलें जुड़ गईं"
                },
                onFailure = { "नहीं जुड़ा: ${it.message}" },
            )
        }
    }

    val lang = prefs.target
    var installedPacks by remember(lang) { mutableStateOf<List<VoicePack>>(emptyList()) }
    var customPacks by remember { mutableStateOf<List<VoicePack>>(emptyList()) }
    var officialInstalled by remember { mutableStateOf<Map<String, Long>>(emptyMap()) }
    var downloadedWhisper by remember { mutableStateOf<Set<WhisperModel>>(emptySet()) }
    var sysVoices by remember(lang) { mutableStateOf<List<android.speech.tts.Voice>>(emptyList()) }
    var selectedVoice by remember(lang, prefs.voiceVersion) { mutableStateOf(prefs.voiceId(lang)) }

    LaunchedEffect(lang, prefs.voiceVersion, voiceDownloads.size, prefs.model) {
        val snapshot = withContext(Dispatchers.IO) {
            val usable = VoiceLibrary.usablePacks(context, lang)
            val allPacks = VoiceLibrary.packs(context)
            val custom = allPacks.filter { OfficialVoiceCatalog.byId(it.name) == null }
            val installedMap = buildMap {
                OfficialVoiceCatalog.entries.forEach { entry ->
                    if (VoiceLibrary.isInstalled(context, entry.id)) {
                        put(entry.id, VoiceLibrary.installedSizeBytes(context, entry.id))
                    }
                }
            }
            val whisperSet = WhisperModel.entries.filter { Asr.isDownloaded(context, it) }.toSet()
            val sys = SystemTts.voices(lang)
            SettingsDiskSnapshot(usable, custom, installedMap, whisperSet, sys)
        }
        installedPacks = snapshot.usable
        customPacks = snapshot.custom
        officialInstalled = snapshot.installedMap
        downloadedWhisper = snapshot.whisperSet
        sysVoices = snapshot.sysVoices
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(VdColors.Deep)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Text("सेटिंग्स", color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.Bold)

        // 1. Dub language, Hinglish, Voice Mode, Caption Mode & Style, OCR Language
        SettingsCard("डब और कैप्शन") {
            Text("डब की भाषा", color = VdColors.TextSecondary, fontSize = 12.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                DubLanguage.entries.forEach { l ->
                    FilterChip(selected = lang == l, onClick = { prefs.changeTarget(l) }, label = { Text("${l.title} (${l.hindiName})") })
                }
            }

            if (lang == DubLanguage.HI) {
                SettingsSwitchRow("आम बोलचाल वाली हिंदी (Hinglish)", prefs.hinglish) { prefs.changeHinglish(it) }
            }

            Text("आवाज़ का तरीका", color = VdColors.TextSecondary, fontSize = 12.sp)
            VoiceMode.entries.forEach { m ->
                Row(Modifier.fillMaxWidth().clickable { prefs.changeVoiceMode(m) }, verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = prefs.voiceMode == m, onClick = { prefs.changeVoiceMode(m) })
                    Text(m.title, color = Color.White, fontSize = 14.sp)
                }
            }

            Text("कैप्शन मोड", color = VdColors.TextSecondary, fontSize = 12.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                CaptionDisplayMode.entries.forEach { m ->
                    FilterChip(selected = prefs.captionMode == m, onClick = { prefs.changeCaptionMode(m) }, label = { Text(m.title) })
                }
            }

            Text("कैप्शन स्टाइल", color = VdColors.TextSecondary, fontSize = 12.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                CaptionStyle.entries.forEach { st ->
                    FilterChip(selected = prefs.captionStyle == st, onClick = { prefs.changeCaptionStyle(st) }, label = { Text(st.title) })
                }
            }

            // OCR Language
            Row(
                Modifier.fillMaxWidth().clickable { ocrMenuOpen = true }.padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("OCR भाषा (स्क्रीन सबटाइटल)", color = Color.White, fontSize = 14.sp, modifier = Modifier.weight(1f))
                Box {
                    Text(prefs.ocrLanguage.title, color = VdColors.Accent, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
                    DropdownMenu(expanded = ocrMenuOpen, onDismissRequest = { ocrMenuOpen = false }, containerColor = VdColors.CardBg) {
                        OCRLanguageOption.entries.forEach { o ->
                            DropdownMenuItem(
                                text = { Text(o.title, color = if (o == prefs.ocrLanguage) VdColors.Accent else Color.White) },
                                onClick = { ocrMenuOpen = false; prefs.changeOcrLanguage(o) },
                            )
                        }
                    }
                }
            }

            // Dub timing offset ±1 s
            Text("डब समय अंतर: ${String.format(Locale.US, "%+.1fs", prefs.dubOffset)}", color = Color.White, fontSize = 13.5.sp)
            Slider(
                value = prefs.dubOffset,
                onValueChange = { prefs.changeDubOffset(it) },
                valueRange = -1f..1f,
                steps = 19,
                colors = SliderDefaults.colors(thumbColor = VdColors.Accent, activeTrackColor = VdColors.Accent),
            )

            // Original Volume
            Text("मूल आवाज़ (डब बोलते समय): ${(prefs.origVolume * 100).roundToInt()}%", color = Color.White, fontSize = 13.5.sp)
            Slider(
                value = prefs.origVolume,
                onValueChange = { prefs.changeOrigVolume(it) },
                valueRange = 0f..1f,
                colors = SliderDefaults.colors(thumbColor = VdColors.Accent, activeTrackColor = VdColors.Accent),
            )

            SettingsSwitchRow("डब पीछे रहे तो वीडियो थोड़ा धीमा करें", prefs.autoSlow) { prefs.changeAutoSlow(it) }
            SettingsSwitchRow("YouTube / वेब: बोलते समय मूल आवाज़ बंद", prefs.ytMuteWhileSpeaking) { prefs.changeYtMuteWhileSpeaking(it) }
            SettingsSwitchRow("डब लैग दिखाओ (लैग और बफ़र)", prefs.showDubLag) { prefs.changeShowDubLag(it) }
        }

        // 2. Active Voice Selection & Preview
        SettingsCard("${lang.hindiName} की आवाज़ चुनें") {
            @Composable
            fun voiceOption(id: String, title: String) {
                Row(
                    Modifier.fillMaxWidth().clickable { selectedVoice = id; prefs.setVoiceId(lang, id) },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = selectedVoice == id, onClick = { selectedVoice = id; prefs.setVoiceId(lang, id) })
                    Text(title, color = Color.White, fontSize = 13.5.sp)
                }
            }
            voiceOption("", "अपने आप (सबसे अच्छी)")
            installedPacks.forEach { p ->
                p.speakersFor(lang).forEach { sp -> voiceOption(sp.id, sp.title) }
            }
            sysVoices.forEach { v -> voiceOption("sys:${v.name}", SystemTts.label(v)) }

            OutlinedButton(onClick = {
                val sample = when (lang) {
                    DubLanguage.HI -> "नमस्ते दोस्तों, आज हम एक नई कहानी शुरू करते हैं।"
                    DubLanguage.EN -> "Hello friends, today we begin a new story."
                    DubLanguage.JA -> "みなさん、こんにちは。今日は新しい物語を始めます。"
                    DubLanguage.ZH -> "朋友们好，今天我们开始一个新的故事。"
                }
                preview.stop()
                SystemTts.stop()
                scope.launch {
                    val pv = withContext(Dispatchers.IO) {
                        VoiceLibrary.resolve(context, selectedVoice)?.takeIf { it.first.supports(lang) }
                            ?: if (selectedVoice.isEmpty()) VoiceLibrary.defaultNarrator(context, lang) else null
                    }
                    if (pv != null) {
                        pv.first.synthesize(sample, pv.second, 1f, lang.code)?.let {
                            preview.play(it.first, it.second) {}
                        }
                    } else {
                        val v = sysVoices.firstOrNull { "sys:${it.name}" == selectedVoice } ?: sysVoices.firstOrNull()
                        SystemTts.speak(sample, v, lang, 1f, 1f, {}, {})
                    }
                }
            }) {
                Icon(Icons.AutoMirrored.Filled.VolumeUp, null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text("आवाज़ सुनें")
            }

            if (sysVoices.isEmpty() && installedPacks.isEmpty()) {
                Text(
                    "Android की ${lang.hindiName} आवाज़ नहीं मिली: नीचे से ऑफ़लाइन आवाज़ पैक डाउनलोड करें या Android Settings → Text-to-speech से इंस्टॉल करें।",
                    color = VdColors.Gold,
                    fontSize = 12.sp,
                )
            }
        }

        // 3. Offline Voices Manager (official sherpa-onnx Piper + Kokoro + private zip import)
        SettingsCard("ऑफ़लाइन आवाज़ पैक मैनेजर (sherpa-onnx)") {
            Text(
                "डाउनलोड से पहले Android सिस्टम आवाज़ इस्तेमाल होती है। नीचे दिए गए पैक सीधे आधिकारिक sherpa-onnx रिलीज़ से डाउनलोड होते हैं और फिर बिना इंटरनेट चलते हैं।",
                color = VdColors.TextSecondary,
                fontSize = 12.sp,
            )

            voiceDlError?.let {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("⚠ $it", color = VdColors.Gold, fontSize = 12.sp, modifier = Modifier.weight(1f))
                    IconButton(onClick = { VoiceDownloader.clearError() }, modifier = Modifier.size(24.dp)) {
                        Icon(Icons.Filled.Close, null, tint = VdColors.Gold, modifier = Modifier.size(14.dp))
                    }
                }
            }

            OfficialVoiceCatalog.entries.forEach { entry ->
                val diskBytes = officialInstalled[entry.id]
                val installed = diskBytes != null
                val dlState = voiceDownloads[entry.id]

                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = VdColors.Elevated.copy(alpha = 0.7f),
                    border = if (entry.isLarge) BorderStroke(1.dp, VdColors.Gold.copy(alpha = 0.35f)) else null,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Text(entry.title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
                                    if (entry.isLarge) {
                                        Text(
                                            "बड़ा",
                                            color = Color.Black,
                                            fontSize = 10.sp,
                                            fontWeight = FontWeight.Bold,
                                            modifier = Modifier.background(VdColors.Gold, RoundedCornerShape(4.dp)).padding(horizontal = 5.dp, vertical = 1.dp),
                                        )
                                    }
                                }
                                Text(
                                    "${entry.subtitle} · ~${entry.approxMb} MB" +
                                        if (installed && (diskBytes ?: 0L) > 0) " · इंस्टॉल्ड (${SystemInfo.formatBytes(diskBytes ?: 0L)})" else "",
                                    color = VdColors.TextSecondary,
                                    fontSize = 11.5.sp,
                                )
                            }
                            when {
                                dlState != null -> TextButton(onClick = { VoiceDownloader.cancel(entry.id) }) {
                                    Text("रद्द", color = VdColors.Gold, fontSize = 12.sp)
                                }
                                installed -> IconButton(onClick = {
                                    scope.launch {
                                        withContext(Dispatchers.IO) { VoiceLibrary.deletePack(context, entry.id) }
                                        prefs.bumpVoiceVersion()
                                    }
                                }) {
                                    Icon(Icons.Filled.Delete, "हटाएँ", tint = VdColors.Gold, modifier = Modifier.size(18.dp))
                                }
                                else -> TextButton(onClick = { VoiceDownloader.start(context, entry, prefs) }) {
                                    Icon(Icons.Filled.Download, null, tint = VdColors.Accent, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(3.dp))
                                    Text("डाउनलोड", color = VdColors.Accent, fontSize = 12.sp)
                                }
                            }
                        }
                        if (dlState != null) {
                            if (dlState.progress >= 0f) {
                                LinearProgressIndicator(progress = { dlState.progress }, modifier = Modifier.fillMaxWidth(), color = VdColors.Accent)
                            } else {
                                LinearProgressIndicator(modifier = Modifier.fillMaxWidth(), color = VdColors.Accent)
                            }
                            Text(dlState.statusText, color = Color.White.copy(alpha = 0.85f), fontSize = 11.5.sp)
                        }
                    }
                }
            }

            // Private .zip voice pack importer (e.g. owner's 5-speaker vaani pack)
            HorizontalDivider(color = VdColors.Border)
            if (customPacks.isNotEmpty()) {
                customPacks.forEach { cp ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("निजी पैक: ${cp.name} (${cp.speakers.size} आवाज़ें)", color = VdColors.Accent, fontSize = 13.sp, modifier = Modifier.weight(1f))
                        IconButton(onClick = {
                            scope.launch {
                                withContext(Dispatchers.IO) { VoiceLibrary.deletePack(context, cp.name) }
                                prefs.bumpVoiceVersion()
                            }
                        }) {
                            Icon(Icons.Filled.Delete, "हटाएँ", tint = VdColors.Gold, modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
            OutlinedButton(onClick = { zipImporter.launch(arrayOf("application/zip", "application/octet-stream", "*/*")) }) {
                Icon(Icons.Filled.UploadFile, null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text("निजी आवाज़ पैक (.zip) जोड़ें")
            }
            importMsg?.let { Text(it, color = VdColors.Gold, fontSize = 12.sp) }
        }

        // 4. Whisper Model
        SettingsCard("बोली पहचानना (Whisper · ऑफ़लाइन)") {
            WhisperModel.entries.forEach { m ->
                val dl = m in downloadedWhisper
                Row(
                    Modifier.fillMaxWidth().clickable { prefs.changeModel(m) },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = prefs.model == m, onClick = { prefs.changeModel(m) })
                    Column(Modifier.weight(1f)) {
                        Text(m.title, color = Color.White, fontSize = 13.5.sp)
                        if (dl) Text("फोन पर सेव है (ऑफ़लाइन तैयार)", color = VdColors.Accent, fontSize = 11.sp)
                    }
                    if (dl) {
                        IconButton(onClick = {
                            scope.launch {
                                withContext(Dispatchers.IO) { Asr.deleteModel(context, m) }
                                prefs.bumpVoiceVersion()
                            }
                        }) {
                            Icon(Icons.Filled.Delete, "हटाएँ", tint = VdColors.Gold, modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
        }

        // 5. Better Translation Note
        SettingsCard("बेहतर अनुवाद के बारे में") {
            Text(
                "VaaniDub फोन पर ही Google ML Kit से अनुवाद करता है और हिंदी के लिए Hinglish नियम लगाता है ताकि संवाद स्वाभाविक लगें। पहली बार किसी भाषा का अनुवाद करने पर ~30 MB का ऑफ़लाइन भाषा पैक डाउनलोड होता है; इसके बाद सब कुछ बिना इंटरनेट चलता है। YouTube वीडियो पर YouTube के अपने अनुवादित सबटाइटल भी इस्तेमाल होते हैं।",
                color = VdColors.TextSecondary,
                fontSize = 12.5.sp,
            )
        }

        // 6. About & Credits
        SettingsCard("बारे में और क्रेडिट्स") {
            Row(Modifier.fillMaxWidth()) {
                Text("App Version", color = VdColors.TextSecondary, fontSize = 13.sp, modifier = Modifier.weight(1f))
                Text(BuildConfig.VERSION_NAME, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 13.sp)
            }
            Text(
                "• Piper voices from rhasspy/piper via sherpa-onnx (each voice's own licence, personal use)\n" +
                    "• Kokoro multi-lang TTS (Apache-2.0)\n" +
                    "• espeak-ng phonemizer data (GPL-3.0)\n" +
                    "• sherpa-onnx & ONNX Runtime, AndroidX Media3 ExoPlayer (Apache-2.0)\n" +
                    "• Google ML Kit On-Device Translation & Play Services Text Recognition (unbundled)",
                color = VdColors.TextSecondary,
                fontSize = 12.sp,
                lineHeight = 18.sp,
            )
        }

        Spacer(Modifier.height(14.dp))
    }
}

@Composable
private fun SettingsCard(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = VdColors.CardBg,
        border = BorderStroke(1.dp, VdColors.Border),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(title, color = VdColors.Accent, fontWeight = FontWeight.Bold, fontSize = 14.sp)
            content()
        }
    }
}

@Composable
private fun SettingsSwitchRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable { onChange(!checked) }.padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, color = Color.White, fontSize = 13.5.sp, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

private data class SettingsDiskSnapshot(
    val usable: List<VoicePack>,
    val custom: List<VoicePack>,
    val installedMap: Map<String, Long>,
    val whisperSet: Set<WhisperModel>,
    val sysVoices: List<android.speech.tts.Voice>,
)
