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

    var onShortcutEvent: ((KylianShortcutAction, GlobalShortcutEvent) -> Void)?

    var standardDictationShortcut: KeyboardShortcut {
        preferences.standardDictationShortcut
    }

    var aiComposeShortcut: KeyboardShortcut {
        preferences.aiComposeShortcut
    }

    var activeProfileID: String {
        preferences.activeProfileID
    }

    var isCleanupEnabled: Bool {
        preferences.isCleanupEnabled
    }

    var selectedAIModel: String? {
        preferences.selectedAIModel
    }

    var inputDeviceUID: String? {
        preferences.inputDeviceUID
    }

    /// AI Compose requires the local AI engine. Disabling AI makes the action
    /// unavailable without erasing its shortcut preference.
    var isAIComposeAvailable: Bool {
        isCleanupEnabled && !shortcutsPaused
    }

    init(
        store: any KylianPreferencesStoring,
        shortcutRegistrar: any GlobalShortcutRegistering,
        shortcutValidator: KylianShortcutValidator = KylianShortcutValidator(),
        assignmentProvider: any KylianShortcutAssignmentsProviding = CancellationShortcutAssignments()
    ) {
        self.store = store
        self.shortcutRegistrar = shortcutRegistrar
        self.shortcutValidator = shortcutValidator
        self.assignmentProvider = assignmentProvider
        preferences = store.load()
        shortcutsPaused = shortcutRegistrar.isPaused

        shortcutRegistrar.eventHandler = { [weak self] action, event in
            self?.onShortcutEvent?(action, event)
        }
    }

    @discardableResult
    func startShortcutService() -> Bool {
        do {
            try registerConfiguredShortcuts()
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
        updateShortcut(candidate, for: .standardDictation)
    }

    @discardableResult
    func resetStandardDictationShortcut() -> Bool {
        updateStandardDictationShortcut(.standardDictationDefault)
    }

    @discardableResult
    func updateAIComposeShortcut(_ candidate: KeyboardShortcut) -> Bool {
        updateShortcut(candidate, for: .aiCompose)
    }

    @discardableResult
    func resetAIComposeShortcut() -> Bool {
        updateAIComposeShortcut(.aiComposeDefault)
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
        guard isEnabled != preferences.isCleanupEnabled else {
            errorMessage = nil
            return true
        }

        do {
            // Make the shortcut service agree before committing the setting.
            try shortcutRegistrar.setActionSuspended(!isEnabled, for: .aiCompose)
        } catch {
            errorMessage = [
                isEnabled
                    ? "Kylian could not restore the AI Compose shortcut."
                    : "Kylian could not suspend the AI Compose shortcut.",
                error.localizedDescription,
                "The previous AI setting remains active."
            ].joined(separator: " ")
            return false
        }

        var proposed = preferences
        proposed.isCleanupEnabled = isEnabled
        guard persist(proposed) else {
            // Keep the shortcut state and saved preference aligned if the
            // preferences store rejects the change.
            try? shortcutRegistrar.setActionSuspended(isEnabled, for: .aiCompose)
            return false
        }

        errorMessage = nil
        return true
    }

    @discardableResult
    func setSelectedAIModel(_ model: String?) -> Bool {
        let normalizedModel = model?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedModel?.isEmpty != true else {
            return setSelectedAIModel(nil)
        }

        var proposed = preferences
        proposed.selectedAIModel = normalizedModel
        return persist(proposed)
    }

    @discardableResult
    func selectAvailableAIModel(from models: [OllamaModel]) -> Bool {
        let availableNames = Set(models.map(\.name))
        if let selectedAIModel, availableNames.contains(selectedAIModel) {
            return true
        }
        let preferredModel = models.max {
            ($0.size ?? 0) < ($1.size ?? 0)
        }
        return setSelectedAIModel(preferredModel?.name)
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

    private func registerConfiguredShortcuts() throws {
        try shortcutValidator.validate(
            standardDictationShortcut,
            for: .standardDictation,
            assignments: assignments(excluding: .standardDictation)
        )
        try shortcutRegistrar.replaceShortcut(standardDictationShortcut, for: .standardDictation)

        try shortcutValidator.validate(
            aiComposeShortcut,
            for: .aiCompose,
            assignments: assignments(excluding: .aiCompose)
        )
        try shortcutRegistrar.replaceShortcut(aiComposeShortcut, for: .aiCompose)
        try shortcutRegistrar.setActionSuspended(!isCleanupEnabled, for: .aiCompose)
    }

    private func updateShortcut(
        _ candidate: KeyboardShortcut,
        for action: KylianShortcutAction
    ) -> Bool {
        let previous = configuredShortcut(for: action)

        do {
            try shortcutValidator.validate(
                candidate,
                for: action,
                assignments: assignments(excluding: action)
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
            try shortcutRegistrar.replaceShortcut(candidate, for: action)
        } catch {
            errorMessage = [
                "\(candidate.displayString) could not be registered.",
                error.localizedDescription,
                "\(previous.displayString) remains configured and active."
            ].joined(separator: " ")
            return false
        }

        var proposed = preferences
        switch action {
        case .standardDictation:
            proposed.standardDictationShortcut = candidate
        case .aiCompose:
            proposed.aiComposeShortcut = candidate
        case .cancelRecording:
            errorMessage = "The cancellation shortcut cannot be changed."
            return false
        }

        do {
            try store.save(proposed)
        } catch {
            let rollbackDescription: String
            do {
                try shortcutRegistrar.replaceShortcut(previous, for: action)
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

    private func configuredShortcut(for action: KylianShortcutAction) -> KeyboardShortcut {
        switch action {
        case .standardDictation:
            standardDictationShortcut
        case .aiCompose:
            aiComposeShortcut
        case .cancelRecording:
            .escape
        }
    }

    /// Fixed assignments (Escape cancellation) plus the other configurable
    /// action's current shortcut, so conflicts between Kylian actions are
    /// always rejected.
    private func assignments(
        excluding action: KylianShortcutAction
    ) -> [KylianShortcutAssignment] {
        var assignments = assignmentProvider.assignments()
        for other in [KylianShortcutAction.standardDictation, .aiCompose] where other != action {
            assignments.append(
                KylianShortcutAssignment(
                    action: other,
                    shortcut: configuredShortcut(for: other)
                )
            )
        }
        return assignments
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
            "A shortcut could not be registered.",
            error.localizedDescription,
            "Open Shortcuts settings to choose another shortcut."
        ].joined(separator: " ")
    }
}
