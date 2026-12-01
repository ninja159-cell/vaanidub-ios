package com.vaanidub.app

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import java.util.concurrent.CopyOnWriteArrayList

/**
 * On-screen notice for the on-device translation model: shown when the model has to be
 * downloaded (dub waits for it), when it finished, or when it failed (with a retry). It stays
 * on screen until the person presses "ठीक है" — back and taps outside do not close it.
 */
object ModelNotice {
    enum class Phase { DOWNLOADING, DONE, FAILED }
    data class State(val pair: String, val phase: Phase)

    val state = MutableStateFlow<State?>(null)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    @Volatile private var retryAction: (suspend () -> Boolean)? = null
    private val readyListeners = CopyOnWriteArrayList<() -> Unit>()

    fun downloading(pair: String, retry: suspend () -> Boolean) {
        retryAction = retry
        state.value = State(pair, Phase.DOWNLOADING)
    }

    /** Updates the notice only while it is still on screen (OK already pressed = stays closed). */
    fun finished(ok: Boolean) {
        val cur = state.value ?: return
        state.value = cur.copy(phase = if (ok) Phase.DONE else Phase.FAILED)
    }

    fun dismiss() { state.value = null }

    fun retry() {
        val cur = state.value ?: return
        val action = retryAction ?: return
        state.value = cur.copy(phase = Phase.DOWNLOADING)
        scope.launch {
            val ok = runCatching { action() }.getOrDefault(false)
            finished(ok)
            if (ok) readyListeners.forEach { runCatching { it() } }
        }
    }

    /** Sessions that gave up on translation listen here and restart their dub after a retry. */
    fun addReadyListener(l: () -> Unit) { readyListeners.add(l) }
    fun removeReadyListener(l: () -> Unit) { readyListeners.remove(l) }
}

@Composable
fun ModelNoticeDialog() {
    val st by ModelNotice.state.collectAsState()
    val s = st ?: return
    AlertDialog(
        onDismissRequest = { },   // only the OK button closes it
        properties = DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false),
        containerColor = VdColors.CardBg,
        title = {
            Text(
                when (s.phase) {
                    ModelNotice.Phase.DOWNLOADING -> "अनुवाद मॉडल डाउनलोड हो रहा है"
                    ModelNotice.Phase.DONE -> "अनुवाद मॉडल तैयार है"
                    ModelNotice.Phase.FAILED -> "अनुवाद मॉडल डाउनलोड नहीं हुआ"
                },
                color = Color.White, fontWeight = FontWeight.Bold,
            )
        },
        text = {
            Column {
                Text(
                    when (s.phase) {
                        ModelNotice.Phase.DOWNLOADING ->
                            "${s.pair} अनुवाद के लिए मॉडल (लगभग 30 MB) डाउनलोड हो रहा है — सिर्फ़ पहली बार। " +
                                "तब तक डब रुका रहेगा; डाउनलोड पूरा होते ही अपने-आप शुरू हो जाएगा।"
                        ModelNotice.Phase.DONE ->
                            "${s.pair} मॉडल डाउनलोड हो गया। अब डब चल रहा है और आगे से बिना इंटरनेट भी अनुवाद होगा।"
                        ModelNotice.Phase.FAILED ->
                            "${s.pair} मॉडल डाउनलोड नहीं हो पाया, इसलिए अभी अनुवाद वाला डब नहीं चल सकता। " +
                                "इंटरनेट चालू करके \"फिर से डाउनलोड करें\" दबाएँ।"
                    },
                    color = Color.White,
                )
                if (s.phase == ModelNotice.Phase.DOWNLOADING) {
                    Spacer(Modifier.height(14.dp))
                    LinearProgressIndicator(Modifier.fillMaxWidth(), color = VdColors.Accent)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { ModelNotice.dismiss() }) { Text("ठीक है", color = VdColors.Accent) }
        },
        dismissButton = if (s.phase == ModelNotice.Phase.FAILED) {
            { TextButton(onClick = { ModelNotice.retry() }) { Text("फिर से डाउनलोड करें", color = VdColors.Accent) } }
        } else null,
    )
}
