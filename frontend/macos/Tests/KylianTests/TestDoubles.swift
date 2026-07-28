import Foundation
@testable import Kylian

enum TestFailure: LocalizedError {
    case registration
    case persistence
    case pause
    case notImplemented

    var errorDescription: String? {
        switch self {
        case .registration:
            "The test registrar refused the shortcut."
        case .persistence:
            "The test store could not save."
        case .pause:
            "The test registrar could not change pause state."
        case .notImplemented:
            "The test double does not implement this call."
        }
    }
}

@MainActor
final class InMemoryPreferencesStore: KylianPreferencesStoring {
    var storedPreferences: KylianPreferences
    var saveCount = 0
    var nextSaveError: Error?

    init(_ preferences: KylianPreferences = .defaults) {
        storedPreferences = preferences
    }

    func load() -> KylianPreferences {
        storedPreferences
    }

    func save(_ preferences: KylianPreferences) throws {
        saveCount += 1
        if let nextSaveError {
            self.nextSaveError = nil
            throw nextSaveError
        }
        storedPreferences = preferences
    }
}

@MainActor
final class FakeGlobalShortcutRegistrar: GlobalShortcutRegistering {
    private(set) var isPaused = false
    var eventHandler: ((KylianShortcutAction, GlobalShortcutEvent) -> Void)?

    private var configuredShortcuts: [KylianShortcutAction: KeyboardShortcut] = [:]
    private var suspendedActions: Set<KylianShortcutAction> = []

    var replacementAttempts: [KeyboardShortcut] = []
    var suspensionChanges: [(action: KylianShortcutAction, suspended: Bool)] = []
    var nextReplacementError: Error?
    var nextPauseError: Error?
    var nextSuspensionError: Error?

    // Convenience accessors retained for the Standard Dictation tests while
    // the fake also tracks the independent AI Compose registration.
    var configuredShortcut: KeyboardShortcut? {
        configuredShortcut(for: .standardDictation)
    }

    var activeShortcut: KeyboardShortcut? {
        activeShortcut(for: .standardDictation)
    }

    func configuredShortcut(for action: KylianShortcutAction) -> KeyboardShortcut? {
        configuredShortcuts[action]
    }

    func activeShortcut(for action: KylianShortcutAction) -> KeyboardShortcut? {
        guard !isPaused, !suspendedActions.contains(action) else {
            return nil
        }
        return configuredShortcuts[action]
    }

    func replaceShortcut(_ shortcut: KeyboardShortcut, for action: KylianShortcutAction) throws {
        replacementAttempts.append(shortcut)
        if let nextReplacementError {
            self.nextReplacementError = nil
            throw nextReplacementError
        }

        configuredShortcuts[action] = shortcut
    }

    func setActionSuspended(_ suspended: Bool, for action: KylianShortcutAction) throws {
        suspensionChanges.append((action, suspended))
        if let nextSuspensionError {
            self.nextSuspensionError = nil
            throw nextSuspensionError
        }

        if suspended {
            suspendedActions.insert(action)
        } else {
            suspendedActions.remove(action)
        }
    }

    func setPaused(_ shouldPause: Bool) throws {
        if let nextPauseError {
            self.nextPauseError = nil
            throw nextPauseError
        }

        isPaused = shouldPause
    }

    func unregister() throws {
        isPaused = true
    }
}

@MainActor
final class FakeDictationAPIClient: DictationAPIClient {
    var healthResult: Result<HealthResponse, Error> = .failure(TestFailure.notImplemented)
    var profilesResult: Result<ProfilesResponse, Error> = .failure(TestFailure.notImplemented)
    var historyResult: Result<HistoryListResponse, Error> = .failure(TestFailure.notImplemented)
    var historyDetailResults: [UUID: Result<HistoryDetail, Error>] = [:]
    var regenerateResults: [Result<HistoryDetail, Error>] = []

    private(set) var healthCallCount = 0
    private(set) var profilesCallCount = 0
    private(set) var historyCallCount = 0
    private(set) var historyDetailCallCount = 0
    private(set) var deleteHistoryCalls: [UUID] = []
    private(set) var regenerateCalls: [(id: UUID, editedText: String?, profile: String?)] = []
    private(set) var deliveryReports: [(id: UUID, status: DeliveryStatus)] = []

    func health() async throws -> HealthResponse {
        healthCallCount += 1
        return try healthResult.get()
    }

    func profiles() async throws -> ProfilesResponse {
        profilesCallCount += 1
        return try profilesResult.get()
    }

    func history(limit: UInt32, offset: UInt32) async throws -> HistoryListResponse {
        historyCallCount += 1
        return try historyResult.get()
    }

    func historyDetail(id: UUID) async throws -> HistoryDetail {
        historyDetailCallCount += 1
        guard let result = historyDetailResults[id] else {
            throw TestFailure.notImplemented
        }
        return try result.get()
    }

    func deleteHistory(id: UUID) async throws {
        deleteHistoryCalls.append(id)
    }

    func dictate(
        audioURL: URL,
        submission: DictationSubmission,
        language: String
    ) async throws -> DictateResponse {
        throw TestFailure.notImplemented
    }

    func updateDelivery(id: UUID, status: DeliveryStatus) async throws -> DeliveryUpdateResponse {
        deliveryReports.append((id, status))
        return DeliveryUpdateResponse(id: id, deliveryStatus: status)
    }

    func regenerateHistory(id: UUID, editedText: String?, profile: String?) async throws -> HistoryDetail {
        regenerateCalls.append((id, editedText, profile))
        guard !regenerateResults.isEmpty else {
            throw TestFailure.notImplemented
        }
        return try regenerateResults.removeFirst().get()
    }
}
