package com.vaanidub.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.StrictMode
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private lateinit var prefs: Prefs
    private val route = mutableStateOf<Route>(Route.Home)
    private val selectedTab = mutableStateOf(AppTab.HOME)
    private val banner = mutableStateOf<String?>(null)
    private val ytChoiceId = mutableStateOf<String?>(null)
    private val ytDownloadId = mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        if (BuildConfig.DEBUG) {
            StrictMode.setThreadPolicy(
                StrictMode.ThreadPolicy.Builder()
                    .detectDiskReads()
                    .detectDiskWrites()
                    .detectNetwork()
                    .penaltyLog()
                    .build()
            )
            StrictMode.setVmPolicy(
                StrictMode.VmPolicy.Builder()
                    .detectLeakedClosableObjects()
                    .detectLeakedSqlLiteObjects()
                    .penaltyLog()
                    .build()
            )
        }
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        Assets.preloadAsync(this)
        SystemTts.init(this)
        Hinglish.init(this)

        if (savedInstanceState != null) {
            restoreSavedState(savedInstanceState)
        } else {
            handleIntent(intent)
        }

        setContent {
            MaterialTheme(
                colorScheme = darkColorScheme(
                    primary = VdColors.Accent,
                    onPrimary = VdColors.OnAccent,
                    background = VdColors.Deep,
                    surface = VdColors.Deep,
                    surfaceVariant = VdColors.CardBg,
                )
            ) {
                Surface(Modifier.fillMaxSize(), color = VdColors.Deep) {
                    AppRoot()
                }
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("tab", selectedTab.value.id)
        when (val r = route.value) {
            Route.Home -> outState.putString("routeType", "home")
            is Route.Local -> {
                outState.putString("routeType", "local")
                outState.putString("routeArg", r.source)
                outState.putString("routeTitle", r.title)
            }
            is Route.YouTube -> {
                outState.putString("routeType", "yt")
                outState.putString("routeArg", r.id)
            }
            is Route.Web -> {
                outState.putString("routeType", "web")
                outState.putString("routeArg", r.url)
            }
            is Route.Download -> {
                outState.putString("routeType", "dl")
                outState.putString("routeArg", r.url)
                outState.putString("routeTitle", r.suggestedName ?: "")
            }
        }
    }

    private fun restoreSavedState(b: Bundle) {
        selectedTab.value = AppTab.of(b.getString("tab"))
        val arg = b.getString("routeArg") ?: ""
        val title = b.getString("routeTitle") ?: ""
        route.value = when (b.getString("routeType")) {
            "local" -> if (arg.isNotBlank()) Route.Local(arg, title) else Route.Home
            "yt" -> if (arg.isNotBlank()) Route.YouTube(arg) else Route.Home
            "web" -> if (arg.isNotBlank()) Route.Web(arg) else Route.Home
            "dl" -> if (arg.isNotBlank()) Route.Download(arg, title.ifBlank { null }) else Route.Home
            else -> Route.Home
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onDestroy() {
        if (isFinishing) {
            MlKitOcr.closeAll()
        }
        super.onDestroy()
    }

    /** Videos shared from Telegram/WhatsApp/gallery, "Open with", and shared links. */
    private fun handleIntent(intent: Intent?) {
        intent ?: return
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri: Uri? = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                if (uri != null) {
                    openDocumentOrImport(uri, preferCopy = true)
                } else {
                    intent.getStringExtra(Intent.EXTRA_TEXT)?.let { t ->
                        LinkRouter.firstUrl(t)?.let { url ->
                            val ytId = LinkRouter.youtubeId(url)
                            if (ytId != null) {
                                ytDownloadId.value = null
                                ytChoiceId.value = ytId
                            } else {
                                route.value = LinkRouter.route(url)
                            }
                        }
                    }
                }
            }
            Intent.ACTION_VIEW -> {
                intent.data?.let { uri ->
                    val s = uri.scheme?.lowercase()
                    if (s == "http" || s == "https") {
                        val urlStr = uri.toString()
                        val ytId = LinkRouter.youtubeId(urlStr)
                        if (ytId != null) {
                            ytDownloadId.value = null
                            ytChoiceId.value = ytId
                        } else {
                            route.value = LinkRouter.route(urlStr)
                        }
                    } else {
                        openDocumentOrImport(uri, preferCopy = true)
                    }
                }
            }
        }
    }

    private fun openDocumentOrImport(uri: Uri, preferCopy: Boolean) {
        lifecycleScope.launch {
            // Try opening SAF content:// URIs directly first (no copy needed!) when picked via OpenDocument
            if (!preferCopy && uri.scheme == "content") {
                val took = runCatching {
                    contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    true
                }.getOrDefault(false)
                if (took) {
                    val title = withContext(Dispatchers.IO) { VideoLibrary.displayNameFor(this@MainActivity, uri.toString()) }
                    route.value = Route.Local(uri.toString(), title)
                    return@launch
                }
            }

            banner.value = "वीडियो खोल रहा हूँ…"
            val res = runCatching {
                withContext(Dispatchers.IO) { VideoLibrary.importUri(this@MainActivity, uri) }
            }
            banner.value = null
            res.onSuccess { (path, title) ->
                prefs.unhideLibraryEntry(path)
                prefs.bumpLibraryVersion()
                route.value = Route.Local(path, title)
            }.onFailure { err ->
                banner.value = "फाइल नहीं खुल पाई: ${err.message}"
            }
        }
    }

    @Composable
    private fun AppRoot() {
        val currentRoute by route
        val tab by selectedTab
        val choiceVid by ytChoiceId
        val downloadVid by ytDownloadId

        val quickFilePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            uri?.let { openDocumentOrImport(it, preferCopy = false) }
        }

        val showYouTubeChoice: (String) -> Unit = { id ->
            ytDownloadId.value = null
            ytChoiceId.value = id
        }
        val showYouTubeDownload: (String) -> Unit = { id ->
            ytChoiceId.value = null
            ytDownloadId.value = id
        }

        BackHandler(enabled = currentRoute != Route.Home && choiceVid == null && downloadVid == null) {
            route.value = Route.Home
        }

        Box(Modifier.fillMaxSize()) {
            when (val r = currentRoute) {
                Route.Home -> {
                    Scaffold(
                        containerColor = VdColors.Deep,
                        bottomBar = {
                            NavigationBar(containerColor = VdColors.CardBg) {
                                NavigationBarItem(
                                    selected = tab == AppTab.HOME,
                                    onClick = { selectedTab.value = AppTab.HOME },
                                    icon = { Icon(Icons.Filled.Home, null) },
                                    label = { Text("होम") },
                                )
                                NavigationBarItem(
                                    selected = tab == AppTab.VIDEOS,
                                    onClick = { selectedTab.value = AppTab.VIDEOS },
                                    icon = { Icon(Icons.Filled.VideoLibrary, null) },
                                    label = { Text("मेरी वीडियो") },
                                )
                                NavigationBarItem(
                                    selected = tab == AppTab.WEB,
                                    onClick = { selectedTab.value = AppTab.WEB },
                                    icon = { Icon(Icons.Filled.Language, null) },
                                    label = { Text("वेब") },
                                )
                                NavigationBarItem(
                                    selected = tab == AppTab.SETTINGS,
                                    onClick = { selectedTab.value = AppTab.SETTINGS },
                                    icon = { Icon(Icons.Filled.Settings, null) },
                                    label = { Text("सेटिंग") },
                                )
                            }
                        },
                    ) { innerPadding ->
                        Box(Modifier.fillMaxSize().padding(innerPadding)) {
                            when (tab) {
                                AppTab.HOME -> HomeScreen(
                                    prefs = prefs,
                                    onGoRoute = { route.value = it },
                                    onSwitchTab = { selectedTab.value = it },
                                    onOpenFile = { openDocumentOrImport(it, preferCopy = false) },
                                    onChooseYouTube = showYouTubeChoice,
                                    onDownloadYouTube = showYouTubeDownload,
                                )
                                AppTab.VIDEOS -> MyVideosScreen(
                                    prefs = prefs,
                                    onOpenVideo = { src, title -> route.value = Route.Local(src, title) },
                                    onOpenFile = { openDocumentOrImport(it, preferCopy = false) },
                                    onNotify = { banner.value = it },
                                    onChooseYouTube = showYouTubeChoice,
                                    onOpenYouTube = { id -> route.value = Route.YouTube(id) },
                                    onDownloadYouTube = showYouTubeDownload,
                                    onDownloadUrl = { route.value = Route.Download(it) },
                                )
                                AppTab.WEB -> WebBrowserScreen(
                                    prefs = prefs,
                                    startUrl = "https://www.google.com",
                                    showBackButton = false,
                                    onBack = { selectedTab.value = AppTab.HOME },
                                    onGoRoute = { route.value = it },
                                    onChooseYouTube = showYouTubeChoice,
                                    onQuickOpenFile = { quickFilePicker.launch(arrayOf("video/*", "audio/*", "application/octet-stream")) },
                                    onQuickMyVideos = { selectedTab.value = AppTab.VIDEOS },
                                    onQuickHome = { selectedTab.value = AppTab.HOME },
                                )
                                AppTab.SETTINGS -> SettingsScreen(prefs)
                            }
                        }
                    }
                }

                is Route.Local -> key(r.source) {
                    LocalPlayerScreen(
                        prefs = prefs,
                        source = r.source,
                        title = r.title,
                        onBack = { route.value = Route.Home },
                        onQuickOpenFile = { quickFilePicker.launch(arrayOf("video/*", "audio/*", "application/octet-stream")) },
                        onQuickMyVideos = { selectedTab.value = AppTab.VIDEOS; route.value = Route.Home },
                        onQuickWeb = { selectedTab.value = AppTab.WEB; route.value = Route.Home },
                        onQuickHome = { selectedTab.value = AppTab.HOME; route.value = Route.Home },
                    )
                }

                is Route.YouTube -> key(r.id) {
                    YouTubeScreen(
                        prefs = prefs,
                        videoId = r.id,
                        onBack = { route.value = Route.Home },
                        onQuickOpenFile = { quickFilePicker.launch(arrayOf("video/*", "audio/*", "application/octet-stream")) },
                        onQuickMyVideos = { selectedTab.value = AppTab.VIDEOS; route.value = Route.Home },
                        onQuickWeb = { selectedTab.value = AppTab.WEB; route.value = Route.Home },
                        onQuickHome = { selectedTab.value = AppTab.HOME; route.value = Route.Home },
                        onDownloadYouTube = showYouTubeDownload,
                    )
                }

                is Route.Web -> key(r.url) {
                    WebBrowserScreen(
                        prefs = prefs,
                        startUrl = r.url,
                        showBackButton = true,
                        onBack = { route.value = Route.Home },
                        onGoRoute = { route.value = it },
                        onChooseYouTube = showYouTubeChoice,
                        onQuickOpenFile = { quickFilePicker.launch(arrayOf("video/*", "audio/*", "application/octet-stream")) },
                        onQuickMyVideos = { selectedTab.value = AppTab.VIDEOS; route.value = Route.Home },
                        onQuickHome = { selectedTab.value = AppTab.HOME; route.value = Route.Home },
                    )
                }

                is Route.Download -> key(r.url) {
                    DownloadScreen(
                        prefs = prefs,
                        url = r.url,
                        suggestedName = r.suggestedName,
                        onDoneOpen = { path, title -> route.value = Route.Local(path, title) },
                        onOpenYouTubePlayer = { id -> route.value = Route.YouTube(id) },
                        onOpenMyVideos = { selectedTab.value = AppTab.VIDEOS; route.value = Route.Home },
                        onBack = { route.value = Route.Home },
                    )
                }
            }

            // Always rendered above any WebView / YouTube view (inline or fullscreen) without pausing video
            choiceVid?.let { vid ->
                YouTubeChoiceOverlay(
                    videoId = vid,
                    onWatchAndDub = {
                        ytChoiceId.value = null
                        route.value = Route.YouTube(vid)
                    },
                    onDownload = {
                        showYouTubeDownload(vid)
                    },
                    onDismiss = { ytChoiceId.value = null },
                )
            }

            downloadVid?.let { vid ->
                YouTubeDownloadSheet(
                    prefs = prefs,
                    videoId = vid,
                    onDismiss = { ytDownloadId.value = null },
                    onOpenLocal = { path, title ->
                        ytDownloadId.value = null
                        route.value = Route.Local(path, title)
                    },
                    onOpenYouTubePlayer = { id ->
                        ytDownloadId.value = null
                        route.value = Route.YouTube(id)
                    },
                    onOpenMyVideos = {
                        ytDownloadId.value = null
                        selectedTab.value = AppTab.VIDEOS
                        route.value = Route.Home
                    },
                )
            }
        }

        banner.value?.let { msg ->
            AlertDialog(
                onDismissRequest = { banner.value = null },
                containerColor = VdColors.CardBg,
                confirmButton = {
                    TextButton(onClick = { banner.value = null }) {
                        Text("ठीक है", color = VdColors.Accent)
                    }
                },
                text = { Text(msg, color = Color.White) },
            )
        }
    }
}
