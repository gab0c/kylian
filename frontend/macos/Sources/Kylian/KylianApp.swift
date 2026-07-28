import AppKit
import SwiftUI

@main
struct KylianApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var environment = KylianAppEnvironment()

    var body: some Scene {
        Window("Kylian", id: "control-center") {
            ContentView(
                viewModel: environment.viewModel,
                preferences: environment.preferences,
                audioInputDevices: environment.audioInputDevices,
                permissions: environment.permissions,
                ollamaServer: environment.ollamaServer
            )
            .task {
                await environment.start()
            }
        }
        .defaultSize(width: 1080, height: 720)

        MenuBarExtra {
            KylianMenuBarView(environment: environment)
                .task {
                    await environment.start()
                }
        } label: {
            Label(
                "Kylian",
                systemImage: environment.preferences.shortcutsPaused
                    ? "waveform.slash"
                    : "waveform"
            )
        }
        .menuBarExtraStyle(.menu)

        Settings {
            KylianSettingsView(
                viewModel: environment.viewModel,
                preferences: environment.preferences,
                audioInputDevices: environment.audioInputDevices,
                permissions: environment.permissions,
                ollamaServer: environment.ollamaServer
            )
            .frame(width: 640, height: 560)
            .task {
                await environment.start()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }
}

private struct KylianMenuBarView: View {
    @ObservedObject var environment: KylianAppEnvironment
    @ObservedObject private var preferences: KylianPreferencesController
    @ObservedObject private var viewModel: AppViewModel
    @ObservedObject private var ollamaServer: OllamaServerController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init(environment: KylianAppEnvironment) {
        self.environment = environment
        preferences = environment.preferences
        viewModel = environment.viewModel
        ollamaServer = environment.ollamaServer
    }

    var body: some View {
        Button("Open Kylian") {
            showControlCenter()
        }

        Menu("Active Profile: \(viewModel.effectiveProfileName)") {
            if viewModel.profiles.isEmpty {
                Text(
                    viewModel.backendAvailability == .unreachable
                        ? "Unavailable — backend offline"
                        : "Loading…"
                )
            } else {
                ForEach(viewModel.profiles) { profile in
                    Button {
                        viewModel.selectProfile(profile.id)
                    } label: {
                        if preferences.activeProfileID == profile.id {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
            }
        }

        Text("Engine: \(engineStatus)")

        Text("Ollama: \(ollamaServer.state.title)")

        if ollamaServer.canStart {
            Button("Start Ollama") {
                Task {
                    await ollamaServer.start()
                    if ollamaServer.state == .running, ollamaServer.modelsErrorMessage == nil {
                        _ = preferences.selectAvailableAIModel(from: ollamaServer.models)
                    }
                    await viewModel.refreshHealth()
                }
            }
        }

        if preferences.shortcutsPaused {
            Text("AI Compose: Paused with shortcuts")
        } else if preferences.isCleanupEnabled {
            Text("AI Compose: Ready (\(preferences.aiComposeShortcut.displayString))")
        } else {
            Text("AI Compose: Unavailable while local AI is off")
        }

        if viewModel.backendAvailability == .unreachable {
            Text("Can't reach the backend. Start it with scripts/dev.sh.")
            Button("Retry Connection") {
                Task {
                    await viewModel.refreshAll()
                }
            }
        }

        if let errorMessage = preferences.errorMessage {
            Text("Shortcuts: \(errorMessage)")
        }

        Divider()

        Button(preferences.shortcutsPaused ? "Resume Shortcuts" : "Pause Shortcuts") {
            _ = preferences.setShortcutsPaused(!preferences.shortcutsPaused)
        }

        Button("Settings") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }

        Divider()

        Button("Quit Kylian") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var engineStatus: String {
        if viewModel.backendAvailability == .unreachable {
            return "Unavailable"
        }
        guard let health = viewModel.health else {
            return "Checking…"
        }
        return health.status == "ok" ? "Ready" : "Degraded"
    }

    private func showControlCenter() {
        openWindow(id: "control-center")
        NSApp.activate(ignoringOtherApps: true)
    }
}
