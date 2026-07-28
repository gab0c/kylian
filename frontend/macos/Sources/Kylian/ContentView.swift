import AppKit
import SwiftUI

private enum SidebarTab: String, CaseIterable, Identifiable {
    case home
    case profiles
    case shortcuts
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home:
            "Home"
        case .profiles:
            "Profiles"
        case .shortcuts:
            "Shortcuts"
        case .settings:
            "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            "clock.arrow.circlepath"
        case .profiles:
            "slider.horizontal.3"
        case .shortcuts:
            "keyboard"
        case .settings:
            "gearshape"
        }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var preferences: KylianPreferencesController
    @ObservedObject var audioInputDevices: AudioInputDeviceController
    @ObservedObject var permissions: PermissionController
    @ObservedObject var ollamaServer: OllamaServerController
    @State private var selectedTab = SidebarTab.home
    @State private var isSidebarVisible = true

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(selectedTab: $selectedTab)
                .frame(width: isSidebarVisible ? 220 : 0)
                .opacity(isSidebarVisible ? 1 : 0)
                .clipped()

            Divider()
                .frame(width: isSidebarVisible ? 1 : 0)
                .opacity(isSidebarVisible ? 1 : 0)

            VStack(spacing: 0) {
                TopBar(
                    title: selectedTab.title,
                    health: viewModel.health,
                    isWorking: viewModel.isWorking,
                    toggleSidebar: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            isSidebarVisible.toggle()
                        }
                    },
                    refreshHealth: {
                        Task {
                            await viewModel.refreshHealth()
                        }
                    }
                )

                Divider()

                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 980, minHeight: 680)
        .animation(.easeInOut(duration: 0.22), value: isSidebarVisible)
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .home:
            HomeView(viewModel: viewModel)
        case .profiles:
            ProfilesView(viewModel: viewModel)
        case .shortcuts:
            ShortcutsView(preferences: preferences)
        case .settings:
            KylianSettingsView(
                viewModel: viewModel,
                preferences: preferences,
                audioInputDevices: audioInputDevices,
                permissions: permissions,
                ollamaServer: ollamaServer
            )
        }
    }
}

private struct SidebarView: View {
    @Binding var selectedTab: SidebarTab

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dictation")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 6)

            ForEach(SidebarTab.allCases) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 20)

                        Text(tab.title)
                            .font(.callout.weight(.medium))

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .frame(maxWidth: .infinity)
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .foregroundStyle(selectedTab == tab ? .white : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(selectedTab == tab ? Color.accentColor : Color.clear)
                )
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.bar)
    }
}

private struct TopBar: View {
    let title: String
    let health: HealthResponse?
    let isWorking: Bool
    let toggleSidebar: () -> Void
    let refreshHealth: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggleSidebar) {
                Label("Toggle Sidebar", systemImage: "sidebar.left")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            Text(title)
                .font(.headline)

            Spacer()

            if let health {
                HealthBadge(health: health)
            }

            Button(action: refreshHealth) {
                Label("Refresh Health", systemImage: "arrow.clockwise")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(isWorking)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }
}

private struct HomeView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                PageHeader(title: "Recent Dictations", subtitle: "History from the local backend")

                Spacer()

                Button {
                    Task {
                        await viewModel.refreshHistory()
                    }
                } label: {
                    Label("Refresh History", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isWorking)
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            if let shortcutError = viewModel.preferences.errorMessage {
                Label(shortcutError, systemImage: "keyboard.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            RecentHistoryView(viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct RecentHistoryView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        Group {
            if viewModel.historyItems.isEmpty {
                ContentUnavailableView("No Dictations", systemImage: "clock")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                    if proxy.size.width >= 860 {
                        HStack(spacing: 16) {
                            HistoryCardGrid(viewModel: viewModel)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if let detail = viewModel.selectedHistory {
                                Divider()
                                HistoryDetailPanel(
                                    detail: detail,
                                    viewModel: viewModel
                                )
                                .id(detail.id)
                                .frame(minWidth: 300, idealWidth: 360, maxWidth: 420)
                            }
                        }
                    } else if let detail = viewModel.selectedHistory {
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                viewModel.closeHistoryDetail()
                            } label: {
                                Label("Back to History", systemImage: "chevron.left")
                            }
                            .buttonStyle(.borderless)

                            HistoryDetailPanel(detail: detail, viewModel: viewModel)
                                .id(detail.id)
                        }
                    } else {
                        HistoryCardGrid(viewModel: viewModel)
                    }
                }
            }
        }
    }
}

private struct HistoryCardGrid: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        GeometryReader { proxy in
            let columnCount = min(max(Int((proxy.size.width + 12) / 232), 2), 4)
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                count: columnCount
            )

            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    ForEach(viewModel.historyItems) { item in
                        HistoryCard(
                            item: item,
                            isSelected: viewModel.selectedHistory?.id == item.id,
                            selectAction: {
                                Task {
                                    await viewModel.loadHistoryDetail(id: item.id)
                                }
                            },
                            deleteAction: {
                                Task {
                                    await viewModel.deleteHistory(id: item.id)
                                }
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.vertical, 2)

                if viewModel.canLoadMoreHistory {
                    Button("Load More History") {
                        Task {
                            await viewModel.loadMoreHistory()
                        }
                    }
                    .disabled(viewModel.isWorking)
                    .padding(.top, 8)
                }
            }
        }
    }
}

private struct ProfilesView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var preferences: KylianPreferencesController

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        preferences = viewModel.preferences
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                PageHeader(title: "Profiles", subtitle: "Local profile formatting")

                Spacer()

                Button {
                    Task {
                        await viewModel.refreshProfiles()
                    }
                } label: {
                    Label("Refresh Profiles", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isWorking)
            }

            Toggle(
                "Enable local AI features",
                isOn: Binding(
                    get: { preferences.isCleanupEnabled },
                    set: { viewModel.setCleanupEnabled($0) }
                )
            )
            .toggleStyle(.switch)

            if !preferences.isCleanupEnabled {
                Label(
                    "AI Compose is unavailable while local AI is disabled. Standard Dictation still uses local profile behavior.",
                    systemImage: "waveform"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(viewModel.profiles) { profile in
                        ProfileRow(
                            profile: profile,
                            isSelected: preferences.activeProfileID == profile.id,
                            isEnabled: true,
                            selectAction: {
                                viewModel.selectProfile(profile.id)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.vertical, 2)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ProfileRow: View {
    let profile: RewriteProfile
    let isSelected: Bool
    let isEnabled: Bool
    let selectAction: () -> Void

    var body: some View {
        Button(action: selectAction) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(profile.name)
                        .font(.headline)

                    Spacer()

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                    }
                }

                Text(profile.description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isSelected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
    }
}

private struct ShortcutsView: View {
    @ObservedObject var preferences: KylianPreferencesController
    @StateObject private var standardCapture = ShortcutCaptureModel()
    @StateObject private var composeCapture = ShortcutCaptureModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(
                title: "Shortcuts",
                subtitle: "Hold the shortcut to record, then release to dictate"
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Standard Dictation")
                            .font(.callout.weight(.medium))
                        Text("Press Escape while recording to cancel.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    Button {
                        standardCapture.start { shortcut in
                            _ = preferences.updateStandardDictationShortcut(shortcut)
                        }
                    } label: {
                        Text(
                            standardCapture.isCapturing
                                ? "Press a shortcut…"
                                : preferences.standardDictationShortcut.displayString
                        )
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .frame(minWidth: 130)
                    }
                    .keyboardShortcut(.none)

                    Button("Reset to Default") {
                        standardCapture.stop()
                        _ = preferences.resetStandardDictationShortcut()
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 64)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.032))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                    .stroke(
                            standardCapture.isCapturing
                                ? Color.accentColor.opacity(0.45)
                                : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("AI Compose")
                                .font(.callout.weight(.medium))

                            if !preferences.isCleanupEnabled {
                                Text("Unavailable")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.orange)
                            }
                        }
                        Text("Speak an instruction and its content together. Press Escape while recording to cancel.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    Button {
                        composeCapture.start { shortcut in
                            _ = preferences.updateAIComposeShortcut(shortcut)
                        }
                    } label: {
                        Text(
                            composeCapture.isCapturing
                                ? "Press a shortcut…"
                                : preferences.aiComposeShortcut.displayString
                        )
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .frame(minWidth: 130)
                    }
                    .keyboardShortcut(.none)

                    Button("Reset to Default") {
                        composeCapture.stop()
                        _ = preferences.resetAIComposeShortcut()
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 76)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.032))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(
                            composeCapture.isCapturing
                                ? Color.accentColor.opacity(0.45)
                                : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )
            }

            if let captureError = standardCapture.errorMessage ?? composeCapture.errorMessage {
                Text(captureError)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if let errorMessage = preferences.errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear {
            standardCapture.stop()
            composeCapture.stop()
        }
    }
}

struct KylianSettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var preferences: KylianPreferencesController
    @ObservedObject var audioInputDevices: AudioInputDeviceController
    @ObservedObject var permissions: PermissionController
    @ObservedObject var ollamaServer: OllamaServerController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "Settings", subtitle: "Local processing and permissions")

            SettingCard {
                Toggle(
                    "Enable local AI features",
                    isOn: Binding(
                        get: { preferences.isCleanupEnabled },
                        set: { viewModel.setCleanupEnabled($0) }
                    )
                )
                .toggleStyle(.switch)

                Text(
                    preferences.isCleanupEnabled
                        ? "Standard Dictation never calls Ollama. Very Casual lowercases locally; the other profiles preserve the transcript. AI Compose uses Ollama while enabled."
                        : "Standard Dictation remains local. AI Compose is unavailable until local AI features are enabled."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if !preferences.isCleanupEnabled {
                    Label(
                        "AI Compose is unavailable until local AI features are enabled again.",
                        systemImage: "sparkles.square.filled.on.square"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }

            SettingCard {
                HStack {
                    Label("Input device", systemImage: "mic")

                    Spacer()

                    Picker(
                        "Input device",
                        selection: Binding(
                            get: { audioInputDevices.selectedPickerValue },
                            set: { _ = audioInputDevices.selectPickerValue($0) }
                        )
                    ) {
                        Text(audioInputDevices.systemDefaultLabel)
                            .tag(AudioInputDeviceController.systemDefaultPickerValue)

                        ForEach(audioInputDevices.devices) { device in
                            Text(device.name)
                                .tag(device.uid)
                        }

                        if audioInputDevices.selectedDeviceIsUnavailable,
                           let selectedUID = preferences.inputDeviceUID {
                            Text("Selected microphone (Disconnected)")
                                .tag(selectedUID)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 300)
                }

                if audioInputDevices.selectedDeviceIsUnavailable {
                    Label(
                        "Reconnect the selected microphone or choose another device.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                } else {
                    Text(
                        preferences.inputDeviceUID == nil
                            ? "Follows the input selected in macOS Sound settings."
                            : "Kylian will use this microphone even when the system default changes."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Button("Refresh Input Devices") {
                    audioInputDevices.refresh()
                }

                PermissionRow(
                    title: "Microphone",
                    status: permissions.microphoneStatusDescription,
                    systemImage: "mic"
                )
                PermissionRow(
                    title: "Accessibility insertion",
                    status: permissions.accessibilityStatusDescription,
                    systemImage: "text.cursor"
                )

                HStack {
                    Button("Open Microphone Settings") {
                        permissions.openSystemSettings(for: .microphone)
                    }

                    Button("Open Accessibility Settings") {
                        permissions.openSystemSettings(for: .accessibility)
                    }
                }
            }

            SettingCard {
                HStack {
                    Label("Local engine", systemImage: "cpu")
                    Spacer()
                    Text(
                        viewModel.backendAvailability == .unreachable
                            ? "Unavailable"
                            : viewModel.health?.status.capitalized ?? "Checking…"
                    )
                    .foregroundStyle(.secondary)
                }

                Text("Backend: http://127.0.0.1:8787")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                Button("Refresh Engine Status") {
                    Task {
                        await ollamaServer.refresh()
                        if ollamaServer.state == .running, ollamaServer.modelsErrorMessage == nil {
                            _ = preferences.selectAvailableAIModel(from: ollamaServer.models)
                        }
                        await viewModel.refreshHealth()
                    }
                }
                .disabled(viewModel.isWorking)

                HStack(spacing: 10) {
                    Label("Ollama", systemImage: ollamaServer.state.systemImage)
                    Text(ollamaServer.state.title)
                        .foregroundStyle(.secondary)

                    Spacer()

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
                }

                if !ollamaServer.models.isEmpty {
                    Picker(
                        "AI model",
                        selection: Binding(
                            get: {
                                preferences.selectedAIModel
                                    ?? ollamaServer.models.first?.name
                                    ?? ""
                            },
                            set: { _ = preferences.setSelectedAIModel($0) }
                        )
                    ) {
                        ForEach(ollamaServer.models) { model in
                            Text(model.name)
                                .tag(model.name)
                        }
                    }

                    Text("Kylian will use the selected installed model for AI Compose and regeneration.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if ollamaServer.state == .running {
                    Label(
                        "No Ollama models are installed. Run `ollama pull <model>` and refresh.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }

                if let ollamaError = ollamaServer.errorMessage {
                    Text(ollamaError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }

                if let modelsError = ollamaServer.modelsErrorMessage {
                    Text(modelsError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }

            if let errorMessage = audioInputDevices.errorMessage
                ?? permissions.errorMessage
                ?? preferences.errorMessage
                ?? viewModel.errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            audioInputDevices.refresh()
            permissions.refresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            permissions.refresh()
        }
    }
}

private struct SettingCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.032))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let status: String
    let systemImage: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(title, systemImage: systemImage)
            Spacer()
            Text(status)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.largeTitle.weight(.semibold))

            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct HealthBadge: View {
    let health: HealthResponse

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(health.status == "ok" ? .green : .yellow)
                .frame(width: 8, height: 8)

            Text("Engine")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(componentSummary)
    }

    private var componentSummary: String {
        [
            "ffmpeg \(health.components.ffmpeg)",
            "whisper \(health.components.whisper)",
            "model \(health.components.model)",
            "ollama \(health.components.ollama)",
            "history \(health.components.history)"
        ].joined(separator: " | ")
    }
}

private struct HistoryCard: View {
    let item: HistorySummary
    let isSelected: Bool
    let selectAction: () -> Void
    let deleteAction: () -> Void

    var body: some View {
        Button(action: selectAction) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.mode.systemImage)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.tint)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.mode.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Text(item.textPreview.isEmpty ? "(empty)" : item.textPreview)
                            .font(.callout.weight(.medium))
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 4)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                    }
                }

                HStack(spacing: 6) {
                    Text(item.createdAt.historyDisplayDate)
                    if item.mode == .standard, !item.profile.isEmpty {
                        Text("·")
                        Text(item.profile)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                HStack(spacing: 5) {
                    HistoryStatusBadges(item: item)
                    if item.versionCount > 1 {
                        OutcomeBadge(
                            text: "v\(item.version) · \(item.versionCount) versions",
                            systemImage: "square.stack.3d.up"
                        )
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive, action: deleteAction) {
                Label("Delete", systemImage: "trash")
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(isSelected ? 0.055 : 0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct HistoryStatusBadges: View {
    let item: HistorySummary

    var body: some View {
        Group {
            if item.mode == .aiCompose, item.composeStatus == .failed {
                OutcomeBadge(text: "Compose failed", systemImage: "sparkles.square.filled.on.square")
            } else if item.cleanupStatus == .failed {
                OutcomeBadge(text: "Raw fallback", systemImage: "waveform.badge.minus")
            } else if item.mode == .aiCompose, item.composeStatus == .applied {
                OutcomeBadge(text: "Generated", systemImage: "sparkles")
            }

            switch item.deliveryStatus {
            case .pending:
                OutcomeBadge(text: "Delivery pending", systemImage: "clock")
            case .inserted:
                OutcomeBadge(text: "Inserted", systemImage: "checkmark.circle")
            case .copiedToClipboard:
                OutcomeBadge(text: "Copied", systemImage: "clipboard")
            }
        }
    }
}

private struct HistoryDetailPanel: View {
    let detail: HistoryDetail
    @ObservedObject var viewModel: AppViewModel
    @State private var editedText: String
    @State private var selectedProfile: String

    init(detail: HistoryDetail, viewModel: AppViewModel) {
        self.detail = detail
        self.viewModel = viewModel
        _editedText = State(initialValue: detail.rawText)
        _selectedProfile = State(initialValue: detail.profile)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: detail.mode.systemImage)
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.tint)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(detail.mode.displayName)
                            .font(.headline)
                        Text("Version \(detail.version) · \(detail.createdAt.historyDisplayDate)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        Task {
                            await viewModel.deleteHistory(id: detail.id)
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                }

                HStack(spacing: 8) {
                    HistoryDetailStatus(detail: detail)
                    if detail.mode == .standard, !detail.profile.isEmpty {
                        OutcomeBadge(text: detail.profile, systemImage: "person.text.rectangle")
                    }
                }

                if let errorCode = detail.mode == .aiCompose
                    ? detail.composeErrorCode?.rawValue
                    : detail.rewriteErrorCode?.rawValue {
                    Text("Safe error: \(errorCode)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Text(detail.finalText.isEmpty ? "No generated result" : detail.finalText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.035))
                    )

                HStack(spacing: 8) {
                    Button {
                        copyToPasteboard(detail.rawText)
                    } label: {
                        Label("Copy Raw", systemImage: "doc.on.doc")
                    }
                    .disabled(detail.rawText.isEmpty)

                    Button {
                        copyToPasteboard(detail.finalText)
                    } label: {
                        Label("Copy Result", systemImage: "square.on.square")
                    }
                    .disabled(detail.finalText.isEmpty)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text(detail.mode == .aiCompose ? "Spoken request" : "Raw transcript")
                        .font(.headline)

                    TextEditor(text: $editedText)
                        .font(.body.monospaced())
                        .frame(minHeight: 120)
                        .padding(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )

                    if detail.mode == .standard {
                        Picker("Profile", selection: $selectedProfile) {
                            if !viewModel.profiles.contains(where: { $0.id == selectedProfile }) {
                                Text(selectedProfile).tag(selectedProfile)
                            }
                            ForEach(viewModel.profiles) { profile in
                                Text(profile.name).tag(profile.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    if detail.mode == .aiCompose && !viewModel.preferences.isCleanupEnabled {
                        Label(
                            "Enable local AI features to regenerate this request.",
                            systemImage: "sparkles.square.filled.on.square"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    if let errorMessage = viewModel.regenerationErrorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }

                    Button {
                        let edited = editedText == detail.rawText ? nil : editedText
                        Task {
                            _ = await viewModel.regenerateHistory(
                                id: detail.id,
                                editedText: edited,
                                profile: detail.mode == .standard ? selectedProfile : nil
                            )
                        }
                    } label: {
                        Label(
                            viewModel.isRegenerating ? "Regenerating…" : "Regenerate",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                    }
                    .disabled(
                        viewModel.isRegenerating
                            || editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (detail.mode == .aiCompose && !viewModel.preferences.isCleanupEnabled)
                    )
                }

                if detail.versions.count > 1 {
                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Versions")
                            .font(.headline)

                        ForEach(detail.versions.sorted(by: { $0.version < $1.version })) { version in
                            Button {
                                Task {
                                    await viewModel.selectHistoryVersion(id: version.id)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: version.id == detail.id ? "checkmark.circle.fill" : "circle")
                                    Text("Version \(version.version)")
                                    Spacer()
                                    Text(version.createdAt.historyDisplayDate)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("Timing")
                        .font(.caption.weight(.semibold))
                    Text("Transcription \(detail.timings.transcriptionMs) ms · Processing \(detail.timings.rewriteMs) ms · Total \(detail.timings.totalMs) ms")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.trailing, 4)
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct HistoryDetailStatus: View {
    let detail: HistoryDetail

    var body: some View {
        Group {
            if detail.mode == .aiCompose {
                switch detail.composeStatus {
                case .pending:
                    OutcomeBadge(text: "Compose pending", systemImage: "clock")
                case .applied:
                    OutcomeBadge(text: "Generated", systemImage: "sparkles")
                case .failed:
                    OutcomeBadge(text: "Compose failed", systemImage: "exclamationmark.triangle")
                case nil:
                    OutcomeBadge(text: "Compose unavailable", systemImage: "questionmark")
                }
            } else {
                OutcomeBadge(text: cleanupDescription, systemImage: cleanupSystemImage)
            }

            OutcomeBadge(text: deliveryDescription, systemImage: deliverySystemImage)
        }
    }

    private var cleanupDescription: String {
        switch detail.cleanupStatus {
        case .pending:
            "Local formatting pending"
        case .applied:
            "Local formatting applied"
        case .skipped:
            "No local formatting"
        case .failed:
            "Used raw transcription"
        case .unknown:
            "Legacy processing state"
        }
    }

    private var cleanupSystemImage: String {
        detail.cleanupStatus == .failed ? "waveform.badge.minus" : "wand.and.stars"
    }

    private var deliveryDescription: String {
        switch detail.deliveryStatus {
        case .pending:
            "Delivery pending"
        case .inserted:
            "Inserted"
        case .copiedToClipboard:
            "Copied to clipboard"
        }
    }

    private var deliverySystemImage: String {
        switch detail.deliveryStatus {
        case .pending:
            "clock"
        case .inserted:
            "checkmark.circle"
        case .copiedToClipboard:
            "clipboard"
        }
    }
}

private struct OutcomeBadge: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.055), in: Capsule())
    }
}

private extension DictationMode {
    var displayName: String {
        switch self {
        case .standard:
            "Standard Dictation"
        case .aiCompose:
            "AI Compose"
        }
    }

    var systemImage: String {
        switch self {
        case .standard:
            "mic.fill"
        case .aiCompose:
            "square.and.pencil"
        }
    }
}

private extension String {
    var historyDisplayDate: String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let date = parser.date(from: self) ?? ISO8601DateFormatter().date(from: self)
        guard let date else {
            return self
        }

        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

@MainActor
private final class ShortcutCaptureModel: ObservableObject {
    @Published private(set) var isCapturing = false
    @Published private(set) var errorMessage: String?

    private var eventMonitor: Any?

    func start(onCapture: @escaping (KeyboardShortcut) -> Void) {
        stop()
        errorMessage = nil
        isCapturing = true

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else {
                return event
            }

            if event.keyCode == KeyboardShortcut.escapeKeyCode,
               event.modifierFlags.intersection(.deviceIndependentFlagsMask).isDisjoint(
                   with: [.control, .option, .shift, .command]
               ) {
                self.stop()
                return nil
            }

            let modifiers = KeyboardShortcutModifiers(event.modifierFlags)
            guard !modifiers.isEmpty else {
                self.errorMessage = "Include Control, Option, Shift, or Command in the shortcut."
                return nil
            }

            let shortcut = KeyboardShortcut(
                keyCode: UInt32(event.keyCode),
                modifiers: modifiers
            )
            self.stop()
            onCapture(shortcut)
            return nil
        }
    }

    func stop() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        isCapturing = false
    }
}

private extension KeyboardShortcutModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var value: KeyboardShortcutModifiers = []
        if flags.contains(.control) {
            value.insert(.control)
        }
        if flags.contains(.option) {
            value.insert(.option)
        }
        if flags.contains(.shift) {
            value.insert(.shift)
        }
        if flags.contains(.command) {
            value.insert(.command)
        }
        self = value
    }
}
