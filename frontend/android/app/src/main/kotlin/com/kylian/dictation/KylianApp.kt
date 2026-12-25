package com.kylian.dictation

import android.app.Application
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.os.PersistableBundle
import com.kylian.dictation.api.KylianApi
import com.kylian.dictation.audio.MicrophoneCapture
import com.kylian.dictation.session.DictationController
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope

class KylianApp : Application() {
    /** For work that must finish even if the screen that started it is gone. */
    val scope = MainScope()
    val preferences by lazy { Preferences(this) }
    val api get() = KylianApi(preferences.settings.value.serverUrl)

    /** Lives as long as the process, so a dictation survives the keyboard being closed. */
    val dictation by lazy {
        DictationController(
            scope = scope,
            captureDispatcher = Dispatchers.IO,
            capture = MicrophoneCapture(this),
            connect = ::api,
            copyToClipboard = ::copyToClipboard,
        )
    }

    fun copyToClipboard(text: String) {
        val clip = ClipData.newPlainText(getString(R.string.app_name), text)
        // Dictated text can be private, so keep it out of the system's clipboard preview.
        clip.description.extras = PersistableBundle().apply {
            putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        }
        getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
    }
}
