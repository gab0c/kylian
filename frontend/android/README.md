# Kylian for Android

A voice keyboard for Android 14 and later, built for Android 17. Tap the keyboard switch button, speak, tap the check mark, and the text appears in whatever app you are using. Your normal keyboard comes back by itself.

Speech goes only to your own Kylian backend. Nothing is stored on the phone except the backend address and your preferences.

## Why a keyboard

Dictation apps on Android usually draw a bubble over other apps and type through an accessibility service. That takes three sensitive permissions, and Android 17's Advanced Protection turns off accessibility access for apps that are not accessibility tools.

An input method can type into any app by design, so the microphone is the only permission Kylian always needs:

| Permission | When |
| --- | --- |
| Microphone | Always. Kylian records only while its panel is on screen. |
| Local network | Only if the backend address belongs to a home or office network, such as `192.168.x.x`. Tailscale addresses do not need it. |

## Set up

1. Make the backend reachable from the phone. The backend should stay on `127.0.0.1`. With [Tailscale](https://tailscale.com) on both devices, publish it to your own tailnet over HTTPS:

   ```bash
   tailscale serve --bg --set-path /kylian http://127.0.0.1:8787
   ```

   The backend has no login, so anyone who can open that address can dictate and read the history. Do not publish it to the internet, for example with `tailscale funnel`.

2. Install the app and open it. The first screen lists the three things it needs: the backend address, the microphone, and the voice keyboard switched on in Android's settings.

   A link such as `kylian://connect?server=https://my-computer.tailnet.ts.net/kylian` fills in the address, which is handy as a QR code. Kylian always asks before using it.

3. Tap any text field, then tap the keyboard switch button in the bottom right corner. Long-press it to choose from a list if you have more than two keyboards.

The AOSP keyboard, which GrapheneOS ships, opens Kylian from its own microphone key. Gboard's microphone key always uses Google's voice typing.

## How it behaves

- **Streaming upload.** Audio is sent while you speak, in pieces of 40 ms. A backend that transcribes during the recording can have the text ready when you tap the check mark. With any other, only the transcription is left to wait for.
- **Nothing gets lost.** If the connection drops, Kylian sends the whole recording again. If the backend is unreachable, the recording stays in memory until you retry or cancel.
- **Text goes where you finished dictating.** If you have moved to another field by the time the text is ready, it goes to the clipboard instead.
- **Closing the panel stops the microphone.** Less than a second of audio is dropped. Anything longer is transcribed and copied to the clipboard if the field is gone.
- **Password fields** never record. For fields that ask keyboards not to learn, such as private browser tabs, Kylian deletes the backend's history entry after delivery. If the connection fails at that moment, an entry can remain, so check History if it matters.
- **Dictionary.** Names and words you want spelled your way, kept by the backend. Paste a list to add one per line. To add a word from any app, select it and choose “Add to Kylian dictionary” from the menu. Kylian asks before adding it. This needs a backend with `/v1/vocabulary`; the screen says so if yours has none.
- **AI Compose** appears when the backend reports that Ollama is ready. You can switch to it while you are already talking.

## Develop

You need JDK 21 and the Android SDK with platform 37. Set `ANDROID_HOME`, then:

```bash
cd frontend/android
./gradlew :app:testDebugUnitTest :app:lintDebug
./gradlew :app:assembleRelease
adb install -r app/build/outputs/apk/release/app-release.apk
```

There is no release signing key yet, so release builds are signed with your local debug key.

To use a backend on the development machine over USB:

```bash
adb reverse tcp:8787 tcp:8787
adb shell am start -d "'kylian://connect?server=http://127.0.0.1:8787'"
```

| Package | Contents |
| --- | --- |
| `api` | Backend client, models, and the rules for which addresses are safe to send speech to |
| `audio` | Microphone capture and the in-memory recording |
| `session` | The dictation state machine, independent of Android |
| `ime` | The voice keyboard: panel, text insertion, switching back |
| `ui` | Setup, preferences, dictionary, and history |
