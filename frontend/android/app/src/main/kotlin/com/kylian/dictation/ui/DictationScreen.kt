package com.kylian.dictation.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.kylian.dictation.KylianApp
import com.kylian.dictation.R
import com.kylian.dictation.api.ApiException
import com.kylian.dictation.api.Health
import com.kylian.dictation.api.KylianApi
import com.kylian.dictation.api.Profile
import com.kylian.dictation.api.ServerAddress
import com.kylian.dictation.api.UnreachableException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private sealed interface ServerStatus {
    data object NotSet : ServerStatus
    data object Checking : ServerStatus
    data class Connected(val health: Health) : ServerStatus
    data object Unreachable : ServerStatus
}

@Composable
fun DictationScreen(app: KylianApp, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val settings by app.preferences.settings.collectAsState()
    var resumes by remember { mutableIntStateOf(0) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { resumes++ }

    var microphoneAllowed by remember { mutableStateOf(context.isGranted(Manifest.permission.RECORD_AUDIO)) }
    var keyboardEnabled by remember { mutableStateOf(context.isKeyboardEnabled()) }
    var status by remember { mutableStateOf<ServerStatus>(ServerStatus.Checking) }
    var profiles by remember { mutableStateOf(emptyList<Profile>()) }
    var editingServer by rememberSaveable { mutableStateOf(false) }
    var microphoneAsked by rememberSaveable { mutableStateOf(false) }

    LaunchedEffect(resumes, settings.serverUrl) {
        microphoneAllowed = context.isGranted(Manifest.permission.RECORD_AUDIO)
        keyboardEnabled = context.isKeyboardEnabled()
        if (settings.serverUrl == null) {
            status = ServerStatus.NotSet
            return@LaunchedEffect
        }
        if (status !is ServerStatus.Connected) status = ServerStatus.Checking
        status = try {
            val health = app.api.health()
            profiles = app.api.profiles()
            ServerStatus.Connected(health)
        } catch (_: UnreachableException) {
            ServerStatus.Unreachable
        } catch (_: ApiException) {
            ServerStatus.Unreachable
        }
    }

    val askMicrophone = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        microphoneAllowed = granted
        // A second refusal is permanent, and only the app's settings page can undo it.
        if (!granted && microphoneAsked) context.openAppSettings()
        microphoneAsked = true
    }

    Column(modifier.fillMaxWidth().verticalScroll(rememberScrollState()).imePadding()) {
        Text(
            stringResource(R.string.app_name),
            style = MaterialTheme.typography.headlineLarge,
            modifier = Modifier.padding(start = 16.dp, top = 24.dp, bottom = 8.dp),
        )
        SetupRow(
            title = stringResource(R.string.setup_server),
            detail = status.describe(settings.serverUrl),
            done = (status as? ServerStatus.Connected)?.health?.canTranscribe == true,
            onClick = { editingServer = true },
        )
        SetupRow(
            title = stringResource(R.string.setup_microphone),
            detail = stringResource(
                if (microphoneAllowed) R.string.setup_microphone_done else R.string.setup_microphone_needed,
            ),
            done = microphoneAllowed,
            onClick = {
                if (microphoneAllowed) {
                    context.openAppSettings()
                } else {
                    askMicrophone.launch(Manifest.permission.RECORD_AUDIO)
                }
            },
        )
        SetupRow(
            title = stringResource(R.string.setup_keyboard),
            detail = stringResource(if (keyboardEnabled) R.string.setup_keyboard_done else R.string.setup_keyboard_needed),
            done = keyboardEnabled,
            onClick = { context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) },
        )

        if (keyboardEnabled && microphoneAllowed) TryIt()

        HorizontalDivider(Modifier.padding(vertical = 8.dp))
        ProfileRow(profiles, settings.profile) { id -> app.preferences.update { it.copy(profile = id) } }
        LanguageRow(settings.language) { code -> app.preferences.update { it.copy(language = code) } }
        ListItem(
            headlineContent = { Text(stringResource(R.string.start_on_switch)) },
            supportingContent = { Text(stringResource(R.string.start_on_switch_detail)) },
            trailingContent = {
                Switch(
                    checked = settings.startOnSwitch,
                    onCheckedChange = { on -> app.preferences.update { it.copy(startOnSwitch = on) } },
                )
            },
        )
    }

    if (editingServer) {
        ServerDialog(app, settings.serverUrl.orEmpty(), onDismiss = { editingServer = false })
    }
}

@Composable
private fun ServerStatus.describe(url: String?): String {
    val host = url?.substringAfter("://").orEmpty()
    return when (this) {
        ServerStatus.NotSet -> stringResource(R.string.setup_server_needed)
        ServerStatus.Checking -> stringResource(R.string.setup_server_checking, host)
        ServerStatus.Unreachable -> stringResource(R.string.setup_server_unreachable, host)
        is ServerStatus.Connected -> when {
            !health.canTranscribe ->
                stringResource(R.string.setup_server_degraded, health.missing.joinToString())
            health.canCompose -> stringResource(R.string.setup_server_ready_compose, host)
            else -> stringResource(R.string.setup_server_ready, host)
        }
    }
}

@Composable
private fun SetupRow(title: String, detail: String, done: Boolean, onClick: () -> Unit) {
    ListItem(
        modifier = Modifier.clickable(onClick = onClick),
        headlineContent = { Text(title) },
        supportingContent = { Text(detail) },
        trailingContent = {
            if (done) {
                Icon(
                    painterResource(R.drawable.ic_check),
                    contentDescription = stringResource(R.string.setup_done),
                    tint = MaterialTheme.colorScheme.primary,
                )
            }
        },
    )
}

@Composable
private fun TryIt() {
    var text by rememberSaveable { mutableStateOf("") }
    OutlinedTextField(
        value = text,
        onValueChange = { text = it },
        label = { Text(stringResource(R.string.try_it)) },
        supportingText = { Text(stringResource(R.string.try_it_detail)) },
        minLines = 3,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    )
}

@Composable
private fun ProfileRow(profiles: List<Profile>, selected: String, onSelect: (String) -> Unit) {
    val current = profiles.firstOrNull { it.id == selected }
    MenuRow(
        title = stringResource(R.string.profile),
        value = current?.name ?: selected.replace('_', ' ').replaceFirstChar(Char::uppercase),
        detail = current?.description,
        options = profiles.map { it.id to it.name },
        onSelect = onSelect,
    )
}

@Composable
private fun LanguageRow(selected: String?, onSelect: (String?) -> Unit) {
    val serverDefault = stringResource(R.string.language_server_default)
    val automatic = stringResource(R.string.language_automatic)
    fun name(code: String?) = when (code) {
        null -> serverDefault
        "auto" -> automatic
        else -> java.util.Locale.forLanguageTag(code).displayLanguage
    }
    MenuRow(
        title = stringResource(R.string.language),
        value = name(selected),
        detail = null,
        options = (listOf(null, "auto") + LANGUAGES).map { it to name(it) },
        onSelect = onSelect,
    )
}

@Composable
private fun <T> MenuRow(
    title: String,
    value: String,
    detail: String?,
    options: List<Pair<T, String>>,
    onSelect: (T) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    ListItem(
        modifier = Modifier.clickable(enabled = options.isNotEmpty()) { open = true },
        headlineContent = { Text(title) },
        supportingContent = detail?.let { { Text(it) } },
        trailingContent = {
            Text(value, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.primary)
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                options.forEach { (option, label) ->
                    DropdownMenuItem(
                        text = { Text(label) },
                        onClick = {
                            open = false
                            onSelect(option)
                        },
                    )
                }
            }
        },
    )
}

/** Checks that an address really is a Kylian backend before saving it. */
@Composable
fun ServerDialog(app: KylianApp, initial: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    var text by rememberSaveable(initial) { mutableStateOf(initial) }
    var problem by remember { mutableStateOf<Int?>(null) }
    var attempt by remember { mutableStateOf<ServerAddress?>(null) }
    var localNetworkAllowed by remember { mutableStateOf(context.isLocalNetworkAllowed()) }

    fun giveUp(reason: Int) {
        problem = reason
        attempt = null
    }

    val askLocalNetwork = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) localNetworkAllowed = true else giveUp(R.string.server_local_network)
    }

    LaunchedEffect(attempt, localNetworkAllowed) {
        val address = attempt ?: return@LaunchedEffect
        if (!localNetworkAllowed && withContext(Dispatchers.IO) { address.isOnLocalNetwork() }) {
            askLocalNetwork.launch(Manifest.permission.ACCESS_LOCAL_NETWORK)
            return@LaunchedEffect
        }
        try {
            KylianApi(address.url).health()
            app.preferences.update { it.copy(serverUrl = address.url) }
            onDismiss()
        } catch (_: UnreachableException) {
            giveUp(R.string.server_unreachable)
        } catch (_: ApiException) {
            giveUp(R.string.server_unreachable)
        }
    }

    fun submit() {
        problem = null
        attempt = try {
            ServerAddress.parse(text)
        } catch (error: ServerAddress.InvalidAddress) {
            problem = when (error.problem) {
                ServerAddress.Problem.INVALID -> R.string.server_invalid
                ServerAddress.Problem.INSECURE -> R.string.server_insecure
            }
            null
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.server_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.server_explanation))
                OutlinedTextField(
                    value = text,
                    onValueChange = {
                        text = it
                        problem = null
                        attempt = null
                    },
                    singleLine = true,
                    label = { Text(stringResource(R.string.server_label)) },
                    placeholder = { Text(stringResource(R.string.server_placeholder)) },
                    isError = problem != null,
                    supportingText = problem?.let { { Text(stringResource(it)) } },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = ::submit, enabled = attempt == null && text.isNotBlank()) {
                Text(stringResource(if (attempt != null) R.string.server_connecting else R.string.server_connect))
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(android.R.string.cancel)) } },
    )
}

private fun Context.isGranted(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

/** The permission only exists from Android 17 on. */
private fun Context.isLocalNetworkAllowed() =
    android.os.Build.VERSION.SDK_INT < 37 || isGranted(Manifest.permission.ACCESS_LOCAL_NETWORK)

private fun Context.isKeyboardEnabled() =
    getSystemService(InputMethodManager::class.java).enabledInputMethodList.any { it.packageName == packageName }

private fun Context.openAppSettings() = startActivity(
    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.fromParts("package", packageName, null)),
)

/** The languages Whisper handles best. The backend accepts any code its model knows. */
private val LANGUAGES = listOf("en", "es", "fr", "de", "it", "pt", "nl", "pl", "ru", "uk", "tr", "ar", "hi", "zh", "ja", "ko")
