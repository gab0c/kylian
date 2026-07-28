import Combine
import Foundation

enum BackendAvailability: Equatable, Sendable {
    case unknown
    case reachable
    case unreachable
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published private(set) var health: HealthResponse?
    @Published private(set) var backendAvailability: BackendAvailability = .unknown
    @Published private(set) var profiles: [RewriteProfile] = []
    @Published private(set) var historyItems: [HistorySummary] = []
    @Published private(set) var selectedHistory: HistoryDetail?
    @Published private(set) var isRegenerating = false
    @Published private(set) var regenerationErrorMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isWorking = false

    let preferences: KylianPreferencesController

    private let api: any DictationAPIClient
    private var historyOffset: UInt32 = 0
    private var historyTotal: UInt64 = 0

    init(
        api: any DictationAPIClient,
        preferences: KylianPreferencesController
    ) {
        self.api = api
        self.preferences = preferences
    }

    var activeProfileID: String {
        preferences.activeProfileID
    }

    var effectiveProfileName: String {
        return activeProfileName
    }

    var activeProfileName: String {
        return profiles.first(where: { $0.id == activeProfileID })?.name ?? "Default"
    }

    func refreshAll() async {
        await refreshHealth()
        await refreshProfiles()
        await refreshHistory()
    }

    func refreshHealth() async {
        await perform {
            do {
                health = try await api.health()
                backendAvailability = .reachable
            } catch {
                backendAvailability = .unreachable
                throw error
            }
        }
    }

    func refreshProfiles() async {
        await perform {
            let response = try await api.profiles()
            profiles = response.profiles
            if !profiles.contains(where: { $0.id == preferences.activeProfileID }) {
                _ = preferences.setActiveProfileID(response.defaultProfile)
            }
        }
    }

    func refreshHistory() async {
        await perform {
            let response = try await api.history(limit: 25, offset: 0)
            applyHistoryPage(response)
        }
    }

    var canLoadMoreHistory: Bool {
        UInt64(historyItems.count) < historyTotal
    }

    func loadMoreHistory() async {
        guard canLoadMoreHistory, !isWorking else {
            return
        }

        await perform {
            let response = try await api.history(limit: 25, offset: historyOffset)
            let existingIDs = Set(historyItems.map(\.id))
            historyItems.append(contentsOf: response.items.filter { !existingIDs.contains($0.id) })
            historyOffset = UInt32(historyItems.count)
            historyTotal = response.total
        }
    }

    func loadHistoryDetail(id: UUID) async {
        await perform {
            selectedHistory = try await api.historyDetail(id: id)
        }
    }

    func toggleHistoryDetail(id: UUID) async {
        if selectedHistory?.id == id {
            selectedHistory = nil
            errorMessage = nil
            return
        }

        await loadHistoryDetail(id: id)
    }

    func selectHistoryVersion(id: UUID) async {
        await loadHistoryDetail(id: id)
    }

    func closeHistoryDetail() {
        selectedHistory = nil
        regenerationErrorMessage = nil
    }

    @discardableResult
    func regenerateHistory(
        id: UUID,
        editedText: String?,
        profile: String?
    ) async -> Bool {
        guard !isRegenerating else {
            return false
        }

        isRegenerating = true
        regenerationErrorMessage = nil
        defer {
            isRegenerating = false
        }

        do {
            selectedHistory = try await api.regenerateHistory(
                id: id,
                editedText: editedText,
                profile: profile
            )
            await refreshHistory()
            return true
        } catch {
            regenerationErrorMessage = DictationClientError.failureMessage(for: error)
            return false
        }
    }

    func clearRegenerationError() {
        regenerationErrorMessage = nil
    }

    func deleteHistory(id: UUID) async {
        await perform {
            try await api.deleteHistory(id: id)
            let response = try await api.history(limit: 25, offset: 0)
            applyHistoryPage(response)
        }
    }

    func selectProfile(_ profileID: String) {
        guard profiles.contains(where: { $0.id == profileID }) else {
            return
        }
        _ = preferences.setActiveProfileID(profileID)
        objectWillChange.send()
    }

    func setCleanupEnabled(_ enabled: Bool) {
        _ = preferences.setCleanupEnabled(enabled)
        objectWillChange.send()
    }

    func clearError() {
        errorMessage = nil
    }

    private func perform(_ operation: () async throws -> Void) async {
        isWorking = true
        errorMessage = nil
        defer {
            isWorking = false
        }

        do {
            try await operation()
        } catch {
            errorMessage = DictationClientError.failureMessage(for: error)
        }
    }

    private func applyHistoryPage(_ response: HistoryListResponse) {
        historyItems = response.items
        historyOffset = UInt32(response.items.count)
        historyTotal = response.total
        if let selectedHistory, !historyItems.contains(where: { $0.id == selectedHistory.id }) {
            self.selectedHistory = nil
        }
    }
}
