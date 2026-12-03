package com.vaanidub.app

import android.content.Context
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Scaffold
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.test.core.app.ApplicationProvider
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Renders the main screens to PNG (build/outputs/roborazzi) so the design can be reviewed. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class UiScreenshotTest {
    @get:Rule val compose = createComposeRule()

    private val ctx: Context get() = ApplicationProvider.getApplicationContext()

    @Composable
    private fun Frame(tab: AppTab, content: @Composable () -> Unit) {
        VaaniTheme {
            Scaffold(containerColor = VdTokens.Ink, bottomBar = { VdBottomBar(tab) {} }) { p ->
                Box(Modifier.padding(p)) { content() }
            }
        }
    }

    @Test @Config(sdk = [34], qualifiers = "w393dp-h852dp-night-xxhdpi")
    fun home() {
        val prefs = Prefs(ctx)
        compose.mainClock.autoAdvance = false
        compose.setContent { Frame(AppTab.HOME) { HomeScreen(prefs = prefs, onGoRoute = {}, onSwitchTab = {}, onOpenFile = {}) } }
        compose.mainClock.advanceTimeBy(1800)
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/01_home.png")
    }

    @Test @Config(sdk = [34], qualifiers = "w393dp-h1500dp-night-xxhdpi")
    fun homeFull() {
        val prefs = Prefs(ctx)
        compose.mainClock.autoAdvance = false
        compose.setContent { Frame(AppTab.HOME) { HomeScreen(prefs = prefs, onGoRoute = {}, onSwitchTab = {}, onOpenFile = {}) } }
        compose.mainClock.advanceTimeBy(1800)
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/02_home_full.png")
    }

    /** Frames of the animated home (hero prism, glyph streams, rings) for a preview video. */
    @Test @Config(sdk = [34], qualifiers = "w393dp-h852dp-night-xxhdpi")
    fun homeAnim() {
        val prefs = Prefs(ctx)
        compose.mainClock.autoAdvance = false
        compose.setContent { Frame(AppTab.HOME) { HomeScreen(prefs = prefs, onGoRoute = {}, onSwitchTab = {}, onOpenFile = {}) } }
        for (i in 0 until 60) {
            compose.mainClock.advanceTimeBy(80)
            compose.onRoot().captureRoboImage("build/outputs/roborazzi/anim/f%03d.png".format(i))
        }
    }

    @Test @Config(sdk = [34], qualifiers = "w393dp-h1700dp-night-xxhdpi")
    fun settings() {
        val prefs = Prefs(ctx)
        compose.setContent { Frame(AppTab.SETTINGS) { SettingsScreen(prefs) } }
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/03_settings.png")
    }

    @Test @Config(sdk = [34], qualifiers = "w393dp-h852dp-night-xxhdpi")
    fun videos() {
        val prefs = Prefs(ctx)
        compose.setContent {
            Frame(AppTab.VIDEOS) {
                MyVideosScreen(
                    prefs = prefs, onOpenVideo = { _, _ -> }, onOpenFile = {}, onNotify = {},
                    onChooseYouTube = {}, onOpenYouTube = {}, onDownloadYouTube = {}, onDownloadUrl = {},
                )
            }
        }
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/04_videos.png")
    }

    /** The translation-model notice over the home screen: downloading, then failed (with retry). */
    @OptIn(ExperimentalRoborazziApi::class)
    @Test @Config(sdk = [34], qualifiers = "w393dp-h852dp-night-xxhdpi")
    fun modelNotice() {
        val prefs = Prefs(ctx)
        compose.mainClock.autoAdvance = false
        ModelNotice.downloading("अंग्रेज़ी → हिंदी") { false }
        compose.setContent {
            Frame(AppTab.HOME) { HomeScreen(prefs = prefs, onGoRoute = {}, onSwitchTab = {}, onOpenFile = {}) }
            ModelNoticeDialog()
        }
        compose.mainClock.advanceTimeBy(1800)
        captureScreenRoboImage("build/outputs/roborazzi/09_model_downloading.png")
        ModelNotice.finished(false)
        compose.mainClock.advanceTimeBy(600)
        captureScreenRoboImage("build/outputs/roborazzi/10_model_failed.png")
        ModelNotice.dismiss()
    }

    /** The AGSL prism must compile (skipped where this Robolectric has no RuntimeShader). */
    @Test @Config(sdk = [34])
    fun prismShaderCompiles() {
        val err = try { android.graphics.RuntimeShader(PrismLiveShader.SRC); null }
        catch (e: IllegalArgumentException) { e.message ?: "compile error" }
        catch (e: Throwable) { org.junit.Assume.assumeTrue("RuntimeShader not available: $e", false); null }
        println("PRISM_SHADER: " + (err ?: "OK"))
        org.junit.Assert.assertNull(err)
    }
}
