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
    private(set) var configuredShortcut: KeyboardShortcut?
    private(set) var activeShortcut: KeyboardShortcut?
    private(set) var isPaused = false
    var eventHandler: ((GlobalShortcutEvent) -> Void)?

    var replacementAttempts: [KeyboardShortcut] = []
    var nextReplacementError: Error?
    var nextPauseError: Error?

    func replaceShortcut(_ shortcut: KeyboardShortcut) throws {
        replacementAttempts.append(shortcut)
        if let nextReplacementError {
            self.nextReplacementError = nil
            throw nextReplacementError
        }

        configuredShortcut = shortcut
        if !isPaused {
            activeShortcut = shortcut
        }
    }

    func setPaused(_ shouldPause: Bool) throws {
        if let nextPauseError {
            self.nextPauseError = nil
            throw nextPauseError
        }

        isPaused = shouldPause
        activeShortcut = shouldPause ? nil : configuredShortcut
    }

    func unregister() throws {
        activeShortcut = nil
        isPaused = true
    }
}

@MainActor
final class FakeDictationAPIClient: DictationAPIClient {
    var healthResult: Result<HealthResponse, Error> = .failure(TestFailure.notImplemented)
    var profilesResult: Result<ProfilesResponse, Error> = .failure(TestFailure.notImplemented)
    var historyResult: Result<HistoryListResponse, Error> = .failure(TestFailure.notImplemented)

    private(set) var healthCallCount = 0
    private(set) var profilesCallCount = 0
    private(set) var historyCallCount = 0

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
        throw TestFailure.notImplemented
    }

    func deleteHistory(id: UUID) async throws {
        throw TestFailure.notImplemented
    }

    func dictate(
        audioURL: URL,
        profile: String,
        language: String,
        rewrite: Bool
    ) async throws -> DictateResponse {
        throw TestFailure.notImplemented
    }

    func updateDelivery(id: UUID, status: DeliveryStatus) async throws -> DeliveryUpdateResponse {
        throw TestFailure.notImplemented
    }
}
