# Kylian for Linux

Hold or tap a key, speak, and the text appears at the cursor. Works on Wayland through the [Fcitx5](https://fcitx-im.org) input method, with the same code on every desktop. The clipboard is never touched.

When connected to a backend running Parakeet live transcription, Kylian streams audio while you speak and shows a live preview in the cursor popup before inserting the final text. Older backends and Whisper fall back automatically to uploading at the end.

| Part | Language | Job |
| --- | --- | --- |
| `addon/` | C++ | The key, the status popup and the insertion. Runs inside Fcitx5. |
| `helper/` | Rust | The microphone and the backend. Runs once per dictation, then exits. |

## Requirements

- Fcitx5 5.1 or later, running as your input method
- PipeWire or PulseAudio
- A running Kylian [backend](../../README.md)

To build: Rust, CMake, a C++20 compiler and the Fcitx5 headers.

| Distribution | Packages |
| --- | --- |
| Debian, Ubuntu | `fcitx5 cmake g++ libfcitx5core-dev fcitx5-modules-dev` |
| Fedora | `fcitx5 fcitx5-autostart cmake gcc-c++ fcitx5-devel` |
| Arch | `fcitx5 cmake gcc` |

## Install

From this directory:

```bash
cmake -B build -DCMAKE_INSTALL_PREFIX="$HOME/.local"
cmake --build build
cmake --install build
```

This needs no root access. Then log out and back in, so that Fcitx5 finds the addon. Outside KDE, `fcitx5 -rd` is enough; on KDE, the desktop has to start Fcitx5 itself.

Fcitx5 must be the active input method:

- **KDE Plasma:** System Settings → Virtual Keyboard → Fcitx 5.
- **GNOME:** start Fcitx5 at login; it takes over from IBus. For the native look of the status popup, install the [Input Method Panel](https://extensions.gnome.org/extension/261/kimpanel/) extension.
- **Sway, Hyprland and others:** start `fcitx5 -d` from the compositor's configuration.

## Use

| Action | Result |
| --- | --- |
| Hold right Ctrl, speak, release | Inserts the text, or replaces the selection |
| Tap right Ctrl, speak, tap again | Hands-free dictation for longer text |
| Escape | Cancels |
| Right Ctrl with another key | Works as a normal shortcut |
| Leave the text field before the text arrives | Kylian stops recording, keeps the text and tells you. Click where it should go and tap right Ctrl. Several waiting texts are inserted together |

Password fields are ignored. The microphone is open while recording plus a tenth of a second, so that the last word is not cut off, and never for longer than ten minutes.

Change the key, the profile and the backend address in the Fcitx5 configuration tool under Addons → Kylian, or in `~/.config/fcitx5/conf/kylian.conf`:

```ini
Profile=default
Backend=http://127.0.0.1:8787

[Hotkey]
0=Control_R
```

Changes made in the file apply after `fcitx5-remote -r`.

## Limits

- Text can only be inserted in applications that support input methods.
- One dictation at a time: pressing the key while "…" is shown does nothing.
- AI Compose, a history window and a microphone picker are not available on Linux yet. Kylian records from the default input device.

## Test

```bash
cmake --build build
ctest --test-dir build --output-on-failure
```

The addon test runs the real addon in a headless Fcitx5 with a scripted helper. It needs no desktop, microphone or backend. The addon and the helper talk over stdin and stdout, as described in `helper/src/session.rs`.
