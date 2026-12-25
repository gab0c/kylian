package com.kylian.dictation

import android.content.Context
import android.content.SharedPreferences
import androidx.core.content.edit
import com.kylian.dictation.session.DictationSettings
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class Settings(
    val serverUrl: String?,
    val profile: String,
    val language: String?,
    val startOnSwitch: Boolean,
) {
    val dictation get() = DictationSettings(profile, language)
}

class Preferences(context: Context) {
    private val store: SharedPreferences = context.getSharedPreferences("kylian", Context.MODE_PRIVATE)
    private val mutableSettings = MutableStateFlow(read())
    val settings: StateFlow<Settings> = mutableSettings.asStateFlow()

    fun update(change: (Settings) -> Settings) {
        val next = change(mutableSettings.value)
        store.edit {
            putString(SERVER_URL, next.serverUrl)
            putString(PROFILE, next.profile)
            putString(LANGUAGE, next.language)
            putBoolean(START_ON_SWITCH, next.startOnSwitch)
        }
        mutableSettings.value = next
    }

    /**
     * True while Kylian is the selected keyboard. If it is still set when the keyboard starts, the
     * system restarted Kylian and nobody switched to it, so it must not start listening by itself.
     */
    var keyboardSelected: Boolean
        get() = store.getBoolean(KEYBOARD_SELECTED, false)
        set(value) = store.edit { putBoolean(KEYBOARD_SELECTED, value) }

    private fun read() = Settings(
        serverUrl = store.getString(SERVER_URL, null),
        profile = store.getString(PROFILE, null) ?: DEFAULT_PROFILE,
        language = store.getString(LANGUAGE, null),
        startOnSwitch = store.getBoolean(START_ON_SWITCH, true),
    )

    private companion object {
        const val SERVER_URL = "server_url"
        const val PROFILE = "profile"
        const val LANGUAGE = "language"
        const val START_ON_SWITCH = "start_on_switch"
        const val KEYBOARD_SELECTED = "keyboard_selected"
        const val DEFAULT_PROFILE = "default"
    }
}
