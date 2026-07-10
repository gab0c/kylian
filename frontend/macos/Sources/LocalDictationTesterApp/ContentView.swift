import SwiftUI

private enum SidebarTab: String, CaseIterable, Identifiable {
    case home
    case profiles
    case vocabulary
    case keybinds

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home:
            "Home"
        case .profiles:
            "Profiles"
        case .vocabulary:
            "Vocabulary"
        case .keybinds:
            "Keybinds"
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            "clock.arrow.circlepath"
        case .profiles:
            "slider.horizontal.3"
        case .vocabulary:
            "text.book.closed"
        case .keybinds:
            "keyboard"
        }
    }
}

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()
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
        .task {
            await viewModel.refreshHealth()
            await viewModel.refreshProfiles()
            await viewModel.refreshHistory()
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .home:
            HomeView(viewModel: viewModel)
        case .profiles:
            ProfilesView(viewModel: viewModel)
        case .vocabulary:
            VocabularyView()
        case .keybinds:
            KeybindsView()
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

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(viewModel.profiles) { profile in
                        ProfileRow(profile: profile)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(profile.id)
                    .font(.headline)

                Text(profile.rewrites ? "Rewrite" : "Raw")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(profile.rewrites ? .blue : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.055))
                    )
            }

            Text(profile.description)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct VocabularyView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Vocabulary", subtitle: "Not implemented")

            ContentUnavailableView("Vocabulary", systemImage: "text.book.closed")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct KeybindsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Keybinds", subtitle: "Not implemented")

            VStack(alignment: .leading, spacing: 10) {
                KeybindRow(title: "Global dictation", value: "Not configured")
                KeybindRow(title: "Stop recording", value: "Not configured")
                KeybindRow(title: "Active profile", value: "Default")
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct KeybindRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .font(.callout.weight(.medium))

            Spacer(minLength: 16)

            Text(value)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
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

            Text("Backend")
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
