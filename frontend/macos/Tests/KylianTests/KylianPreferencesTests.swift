import Foundation
import Testing
@testable import Kylian

@Suite("Kylian preferences")
struct KylianPreferencesTests {
    @Test
    @MainActor
    func testDefaultsUseDefaultProfileAndCleanupEnabled() {
        let store = InMemoryPreferencesStore()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )

        #expect(controller.standardDictationShortcut == .standardDictationDefault)
        #expect(controller.aiComposeShortcut == .aiComposeDefault)
        #expect(controller.activeProfileID == "default")
        #expect(controller.isCleanupEnabled)
        #expect(controller.selectedAIModel == nil)
        #expect(controller.inputDeviceUID == nil)
    }

    @Test
    @MainActor
    func testUserDefaultsStorePersistsAllPreferences() throws {
        let suiteName = "KylianPreferencesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let storageKey = "test.preferences"
        let store = UserDefaultsKylianPreferencesStore(
            userDefaults: defaults,
            storageKey: storageKey
        )
        let expected = KylianPreferences(
            standardDictationShortcut: KeyboardShortcut(
                keyCode: 40,
                modifiers: [.command, .shift]
            ),
            activeProfileID: "formal",
            isCleanupEnabled: false,
            inputDeviceUID: "studio-microphone"
        )

        try store.save(expected)

        let reloadedStore = UserDefaultsKylianPreferencesStore(
            userDefaults: defaults,
            storageKey: storageKey
        )
        #expect(reloadedStore.load() == expected)
    }

    @Test
    @MainActor
    func testProfileAndCleanupChangesPersistAcrossControllers() {
        let store = InMemoryPreferencesStore()
        let firstController = KylianPreferencesController(
            store: store,
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )

        #expect(firstController.setActiveProfileID("formal"))
        #expect(firstController.setCleanupEnabled(false))

        let reloadedController = KylianPreferencesController(
            store: store,
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )
        #expect(reloadedController.activeProfileID == "formal")
        #expect(!reloadedController.isCleanupEnabled)
    }

    @Test
    @MainActor
    func testSelectedAIModelPersistsAndFallsBackToAnInstalledModel() {
        let store = InMemoryPreferencesStore()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )

        #expect(controller.setSelectedAIModel("llama3.2:3b"))
        #expect(controller.selectedAIModel == "llama3.2:3b")
        #expect(
            controller.selectAvailableAIModel(
                from: [
                    OllamaModel(name: "llama3.2:1b", size: 1),
                    OllamaModel(name: "qwen2.5:7b", size: 7)
                ]
            )
        )
        #expect(controller.selectedAIModel == "qwen2.5:7b")
        #expect(store.storedPreferences.selectedAIModel == "qwen2.5:7b")
    }

    @Test
    @MainActor
    func testReenablingCleanupRestoresRememberedProfile() {
        let controller = KylianPreferencesController(
            store: InMemoryPreferencesStore(),
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )

        #expect(controller.setActiveProfileID("happy"))
        #expect(controller.setCleanupEnabled(false))
        #expect(controller.activeProfileID == "happy")
        #expect(!controller.isCleanupEnabled)

        #expect(controller.setCleanupEnabled(true))
        #expect(controller.activeProfileID == "happy")
        #expect(controller.isCleanupEnabled)
    }

    @Test
    @MainActor
    func testResetRegistersAndPersistsDefaultShortcut() {
        let customShortcut = KeyboardShortcut(
            keyCode: 40,
            modifiers: [.command, .shift]
        )
        let store = InMemoryPreferencesStore(
            KylianPreferences(
                standardDictationShortcut: customShortcut,
                activeProfileID: "default",
                isCleanupEnabled: true
            )
        )
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: registrar
        )

        #expect(controller.startShortcutService())
        #expect(controller.resetStandardDictationShortcut())

        #expect(controller.standardDictationShortcut == .standardDictationDefault)
        #expect(
            store.storedPreferences.standardDictationShortcut
                == .standardDictationDefault
        )
        #expect(registrar.activeShortcut == .standardDictationDefault)
    }

    @Test
    @MainActor
    func testAIComposeShortcutIsIndependentAndCanBeReset() {
        let customShortcut = KeyboardShortcut(
            keyCode: 40,
            modifiers: [.command, .shift]
        )
        let store = InMemoryPreferencesStore()
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: registrar
        )

        #expect(controller.startShortcutService())
        #expect(controller.updateAIComposeShortcut(customShortcut))
        #expect(controller.aiComposeShortcut == customShortcut)
        #expect(controller.standardDictationShortcut == .standardDictationDefault)
        #expect(registrar.activeShortcut(for: .aiCompose) == customShortcut)

        #expect(controller.resetAIComposeShortcut())
        #expect(controller.aiComposeShortcut == .aiComposeDefault)
        #expect(store.storedPreferences.aiComposeShortcut == .aiComposeDefault)
    }

    @Test
    @MainActor
    func testAIComposeShortcutConflictsWithStandardDictation() {
        let store = InMemoryPreferencesStore()
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: registrar
        )
        #expect(controller.startShortcutService())

        #expect(!controller.updateAIComposeShortcut(.standardDictationDefault))
        #expect(controller.aiComposeShortcut == .aiComposeDefault)
        #expect(
            controller.errorMessage?.contains("Standard Dictation") == true
        )
    }

    @Test
    @MainActor
    func testDisablingAIOnlySuspendsComposeAndReenablingRestoresIt() {
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: InMemoryPreferencesStore(),
            shortcutRegistrar: registrar
        )
        #expect(controller.startShortcutService())

        #expect(controller.setCleanupEnabled(false))
        #expect(!controller.isAIComposeAvailable)
        #expect(registrar.activeShortcut(for: .aiCompose) == nil)
        #expect(controller.aiComposeShortcut == .aiComposeDefault)

        #expect(controller.setCleanupEnabled(true))
        #expect(controller.isAIComposeAvailable)
        #expect(registrar.activeShortcut(for: .aiCompose) == .aiComposeDefault)
    }

    @Test
    @MainActor
    func testRegistrationFailureKeepsPreviousShortcutAndPersistence() {
        let store = InMemoryPreferencesStore()
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: registrar
        )
        #expect(controller.startShortcutService())

        let rejected = KeyboardShortcut(keyCode: 40, modifiers: [.command, .shift])
        registrar.nextReplacementError = TestFailure.registration

        #expect(!controller.updateStandardDictationShortcut(rejected))
        #expect(controller.standardDictationShortcut == .standardDictationDefault)
        #expect(
            store.storedPreferences.standardDictationShortcut
                == .standardDictationDefault
        )
        #expect(registrar.activeShortcut == .standardDictationDefault)
        #expect(store.saveCount == 0)
        #expect(
            controller.errorMessage?.contains("remains configured and active")
                == true
        )
    }

    @Test
    @MainActor
    func testPersistenceFailureRollsRegistrationBack() {
        let store = InMemoryPreferencesStore()
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: registrar
        )
        #expect(controller.startShortcutService())

        store.nextSaveError = TestFailure.persistence
        let candidate = KeyboardShortcut(keyCode: 40, modifiers: [.command])

        #expect(!controller.updateStandardDictationShortcut(candidate))
        #expect(controller.standardDictationShortcut == .standardDictationDefault)
        #expect(registrar.activeShortcut == .standardDictationDefault)
        #expect(
            registrar.replacementAttempts
                == [
                    .standardDictationDefault,
                    .aiComposeDefault,
                    candidate,
                    .standardDictationDefault
                ]
        )
    }

    @Test
    @MainActor
    func testConflictAndReservedEscapeNeverReachRegistrarOrStore() {
        let conflictingShortcut = KeyboardShortcut(
            keyCode: 40,
            modifiers: [.command, .shift]
        )
        let assignments = FixedKylianShortcutAssignments(
            values: [
                KylianShortcutAssignment(
                    action: .cancelRecording,
                    shortcut: conflictingShortcut
                )
            ]
        )
        let store = InMemoryPreferencesStore()
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: store,
            shortcutRegistrar: registrar,
            assignmentProvider: assignments
        )
        #expect(controller.startShortcutService())
        let attemptsAfterStart = registrar.replacementAttempts

        #expect(!controller.updateStandardDictationShortcut(conflictingShortcut))
        #expect(controller.errorMessage?.contains("Cancel Recording") == true)

        let reservedEscape = KeyboardShortcut(
            keyCode: KeyboardShortcut.escapeKeyCode,
            modifiers: [.command]
        )
        #expect(!controller.updateStandardDictationShortcut(reservedEscape))
        #expect(controller.errorMessage?.contains("reserved") == true)

        #expect(registrar.replacementAttempts == attemptsAfterStart)
        #expect(store.saveCount == 0)
    }

    @Test
    @MainActor
    func testPauseUnregistersAndResumeRestoresConfiguredShortcut() {
        let registrar = FakeGlobalShortcutRegistrar()
        let controller = KylianPreferencesController(
            store: InMemoryPreferencesStore(),
            shortcutRegistrar: registrar
        )
        #expect(controller.startShortcutService())

        #expect(controller.setShortcutsPaused(true))
        #expect(controller.shortcutsPaused)
        #expect(registrar.activeShortcut == nil)

        #expect(controller.setShortcutsPaused(false))
        #expect(!controller.shortcutsPaused)
        #expect(registrar.activeShortcut == .standardDictationDefault)
    }
}
