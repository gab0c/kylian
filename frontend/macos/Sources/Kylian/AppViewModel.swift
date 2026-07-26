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
    @Published private(set) var errorMessage: String?
    @Published private(set) var isWorking = false

    let preferences: KylianPreferencesController

    private let api: any DictationAPIClient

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
        guard preferences.isCleanupEnabled else {
            return "Raw"
        }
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
            historyItems = response.items
            if let selectedHistory, !historyItems.contains(where: { $0.id == selectedHistory.id }) {
                self.selectedHistory = nil
            }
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

    func deleteHistory(id: UUID) async {
        await perform {
            try await api.deleteHistory(id: id)
            historyItems.removeAll { $0.id == id }
            if selectedHistory?.id == id {
                selectedHistory = nil
            }
        }
    }

    func selectProfile(_ profileID: String) {
        guard preferences.isCleanupEnabled,
              profiles.contains(where: { $0.id == profileID }) else {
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
}
