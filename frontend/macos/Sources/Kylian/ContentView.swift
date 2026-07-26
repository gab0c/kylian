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
                permissions: permissions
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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(viewModel.historyItems) { item in
                            HistoryItemView(
                                item: item,
                                detail: viewModel.selectedHistory?.id == item.id ? viewModel.selectedHistory : nil,
                                selectAction: {
                                    Task {
                                        await viewModel.toggleHistoryDetail(id: item.id)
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
                PageHeader(title: "Profiles", subtitle: "Rewrite modes")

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
                "Use local AI cleanup",
                isOn: Binding(
                    get: { preferences.isCleanupEnabled },
                    set: { viewModel.setCleanupEnabled($0) }
                )
            )
            .toggleStyle(.switch)

            if !preferences.isCleanupEnabled {
                Label(
                    "Raw mode is active. Your selected profile will return when cleanup is re-enabled.",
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
                            isEnabled: preferences.isCleanupEnabled,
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
    @StateObject private var capture = ShortcutCaptureModel()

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
                        capture.start { shortcut in
                            _ = preferences.updateStandardDictationShortcut(shortcut)
                        }
                    } label: {
                        Text(
                            capture.isCapturing
                                ? "Press a shortcut…"
                                : preferences.standardDictationShortcut.displayString
                        )
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .frame(minWidth: 130)
                    }
                    .keyboardShortcut(.none)

                    Button("Reset to Default") {
                        capture.stop()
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
                            capture.isCapturing
                                ? Color.accentColor.opacity(0.45)
                                : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )
            }

            if let captureError = capture.errorMessage {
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
            capture.stop()
        }
    }
}

struct KylianSettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var preferences: KylianPreferencesController
    @ObservedObject var audioInputDevices: AudioInputDeviceController
    @ObservedObject var permissions: PermissionController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Settings", subtitle: "Local processing and permissions")

            SettingCard {
                Toggle(
                    "Use local AI cleanup",
                    isOn: Binding(
                        get: { preferences.isCleanupEnabled },
                        set: { viewModel.setCleanupEnabled($0) }
                    )
                )
                .toggleStyle(.switch)

                Text(
                    preferences.isCleanupEnabled
                        ? "Ollama cleans dictation using \(viewModel.effectiveProfileName). A temporary failure still uses the raw transcription."
                        : "Raw mode is active. Kylian skips Ollama and remembers \(viewModel.activeProfileName) for later."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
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
                        await viewModel.refreshHealth()
                    }
                }
                .disabled(viewModel.isWorking)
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

private struct HistoryItemView: View {
    let item: HistorySummary
    let detail: HistoryDetail?
    let selectAction: () -> Void
    let deleteAction: () -> Void

    private var isExpanded: Bool {
        detail != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: selectAction) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.textPreview.isEmpty ? "(empty)" : item.textPreview)
                            .font(.callout.weight(.medium))
                            .lineLimit(2)

                        HStack(spacing: 8) {
                            Text(item.createdAt.historyDisplayDate)
                            Text(item.profile)
                            Text(item.language)
                            Text("\(item.timings.totalMs) ms")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                        HStack(spacing: 6) {
                            if item.cleanupStatus == .failed {
                                OutcomeBadge(
                                    text: "Raw fallback",
                                    systemImage: "waveform.badge.minus"
                                )
                            }
                            if item.deliveryStatus == .copiedToClipboard {
                                OutcomeBadge(
                                    text: "Copied",
                                    systemImage: "clipboard"
                                )
                            } else if item.deliveryStatus == .pending {
                                OutcomeBadge(
                                    text: "Delivery pending",
                                    systemImage: "clock"
                                )
                            }
                        }
                    }

                    Spacer(minLength: 12)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(role: .destructive, action: deleteAction) {
                    Label("Delete", systemImage: "trash")
                }
            }

            if let detail {
                Divider()
                    .padding(.horizontal, 16)

                HistoryDetailView(detail: detail, deleteAction: deleteAction)
                    .padding(16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(isExpanded ? 0.055 : 0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isExpanded ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct HistoryDetailView: View {
    let detail: HistoryDetail
    let deleteAction: () -> Void
    @State private var isShowingRaw = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Final")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                Spacer()

                Button(role: .destructive, action: deleteAction) {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(.borderless)
            }

            Text(detail.finalText.isEmpty ? "(empty)" : detail.finalText)
                .textSelection(.enabled)
                .lineLimit(nil)

            HStack(spacing: 8) {
                Label(
                    cleanupDescription,
                    systemImage: detail.cleanupStatus == .failed
                        ? "waveform.badge.minus"
                        : "wand.and.stars"
                )
                Label(deliveryDescription, systemImage: deliverySystemImage)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let rewriteErrorCode = detail.rewriteErrorCode {
                Text("Cleanup fallback: \(rewriteErrorCode.rawValue)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isShowingRaw.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isShowingRaw ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)

                    Text("Raw")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isShowingRaw {
                Text(detail.rawText.isEmpty ? "(empty)" : detail.rawText)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.primary.opacity(0.035))
                    )
            }
        }
    }

    private var cleanupDescription: String {
        switch detail.cleanupStatus {
        case .pending:
            "Cleanup pending"
        case .applied:
            "Cleanup applied"
        case .skipped:
            "Raw mode"
        case .failed:
            "Used raw transcription"
        case .unknown:
            "Legacy cleanup state"
        }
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
