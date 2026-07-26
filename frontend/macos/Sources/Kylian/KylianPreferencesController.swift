import Combine
import Foundation

@MainActor
final class KylianPreferencesController: ObservableObject {
    @Published private(set) var preferences: KylianPreferences
    @Published private(set) var shortcutsPaused: Bool
    @Published private(set) var errorMessage: String?

    private let store: any KylianPreferencesStoring
    private let shortcutRegistrar: any GlobalShortcutRegistering
    private let shortcutValidator: KylianShortcutValidator
    private let assignmentProvider: any KylianShortcutAssignmentsProviding

    var onShortcutEvent: ((GlobalShortcutEvent) -> Void)?

    var standardDictationShortcut: KeyboardShortcut {
        preferences.standardDictationShortcut
    }

    var activeProfileID: String {
        preferences.activeProfileID
    }

    var isCleanupEnabled: Bool {
        preferences.isCleanupEnabled
    }

    var inputDeviceUID: String? {
        preferences.inputDeviceUID
    }

    init(
        store: any KylianPreferencesStoring,
        shortcutRegistrar: any GlobalShortcutRegistering,
        shortcutValidator: KylianShortcutValidator = KylianShortcutValidator(),
        assignmentProvider: any KylianShortcutAssignmentsProviding = MilestoneOneShortcutAssignments()
    ) {
        self.store = store
        self.shortcutRegistrar = shortcutRegistrar
        self.shortcutValidator = shortcutValidator
        self.assignmentProvider = assignmentProvider
        preferences = store.load()
        shortcutsPaused = shortcutRegistrar.isPaused

        shortcutRegistrar.eventHandler = { [weak self] event in
            self?.onShortcutEvent?(event)
        }
    }

    @discardableResult
    func startShortcutService() -> Bool {
        do {
            try shortcutValidator.validate(
                standardDictationShortcut,
                for: .standardDictation,
                assignments: assignmentProvider.assignments()
            )
            try shortcutRegistrar.replaceShortcut(standardDictationShortcut)
            if shortcutRegistrar.isPaused {
                try shortcutRegistrar.setPaused(false)
            }
            shortcutsPaused = shortcutRegistrar.isPaused
            errorMessage = nil
            return true
        } catch {
            shortcutsPaused = shortcutRegistrar.isPaused
            errorMessage = startupErrorMessage(for: error)
            return false
        }
    }

    @discardableResult
    func updateStandardDictationShortcut(_ candidate: KeyboardShortcut) -> Bool {
        let previous = standardDictationShortcut

        do {
            try shortcutValidator.validate(
                candidate,
                for: .standardDictation,
                assignments: assignmentProvider.assignments()
            )
        } catch {
            errorMessage = "\(error.localizedDescription) \(previous.displayString) remains configured."
            return false
        }

        guard candidate != previous else {
            errorMessage = nil
            return true
        }

        do {
            try shortcutRegistrar.replaceShortcut(candidate)
        } catch {
            errorMessage = [
                "\(candidate.displayString) could not be registered.",
                error.localizedDescription,
                "\(previous.displayString) remains configured and active."
            ].joined(separator: " ")
            return false
        }

        var proposed = preferences
        proposed.standardDictationShortcut = candidate

        do {
            try store.save(proposed)
        } catch {
            let rollbackDescription: String
            do {
                try shortcutRegistrar.replaceShortcut(previous)
                rollbackDescription = "\(previous.displayString) remains configured and active."
            } catch {
                rollbackDescription = "Reopen Kylian to restore the previous shortcut."
            }
            errorMessage = [
                "Kylian could not save the new shortcut.",
                rollbackDescription
            ].joined(separator: " ")
            return false
        }

        preferences = proposed
        shortcutsPaused = shortcutRegistrar.isPaused
        errorMessage = nil
        return true
    }

    @discardableResult
    func resetStandardDictationShortcut() -> Bool {
        updateStandardDictationShortcut(.standardDictationDefault)
    }

    @discardableResult
    func setActiveProfileID(_ profileID: String) -> Bool {
        let normalizedProfileID = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedProfileID.isEmpty else {
            errorMessage = "Choose a valid profile before saving."
            return false
        }

        var proposed = preferences
        proposed.activeProfileID = normalizedProfileID
        return persist(proposed)
    }

    @discardableResult
    func setCleanupEnabled(_ isEnabled: Bool) -> Bool {
        var proposed = preferences
        proposed.isCleanupEnabled = isEnabled
        return persist(proposed)
    }

    @discardableResult
    func setInputDeviceUID(_ deviceUID: String?) -> Bool {
        let normalizedUID = deviceUID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var proposed = preferences
        proposed.inputDeviceUID = normalizedUID?.isEmpty == true ? nil : normalizedUID
        return persist(proposed)
    }

    @discardableResult
    func setShortcutsPaused(_ shouldPause: Bool) -> Bool {
        do {
            try shortcutRegistrar.setPaused(shouldPause)
            shortcutsPaused = shortcutRegistrar.isPaused
            errorMessage = nil
            return true
        } catch {
            shortcutsPaused = shortcutRegistrar.isPaused
            let action = shouldPause ? "pause" : "resume"
            errorMessage = "Kylian could not \(action) shortcuts. \(error.localizedDescription)"
            return false
        }
    }

    func unregisterShortcuts() {
        do {
            try shortcutRegistrar.unregister()
            shortcutsPaused = shortcutRegistrar.isPaused
        } catch {
            errorMessage = "Kylian could not unregister shortcuts. \(error.localizedDescription)"
        }
    }

    private func persist(_ proposed: KylianPreferences) -> Bool {
        guard proposed != preferences else {
            errorMessage = nil
            return true
        }

        do {
            try store.save(proposed)
            preferences = proposed
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Kylian could not save preferences. Check that your user settings are writable."
            return false
        }
    }

    private func startupErrorMessage(for error: Error) -> String {
        [
            "\(standardDictationShortcut.displayString) could not be registered.",
            error.localizedDescription,
            "Open Shortcuts settings to choose another shortcut."
        ].joined(separator: " ")
    }
}
