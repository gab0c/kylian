import Testing
@testable import Kylian

@MainActor
@Suite("Audio input devices")
struct AudioInputDevicesTests {
    private let builtIn = AudioInputDevice(
        uid: "built-in",
        name: "MacBook Microphone"
    )
    private let studio = AudioInputDevice(
        uid: "studio",
        name: "Studio Microphone"
    )

    @Test
    func systemDefaultResolvesCurrentDefaultWithoutPersistingHardwareUID() throws {
        let preferences = makePreferences()
        let catalog = FakeAudioInputDeviceCatalog(
            devices: [studio, builtIn],
            defaultUID: builtIn.uid
        )
        let controller = AudioInputDeviceController(
            catalog: catalog,
            preferences: preferences
        )

        #expect(
            controller.selectedPickerValue
                == AudioInputDeviceController.systemDefaultPickerValue
        )
        #expect(try controller.resolveInputDeviceUID() == builtIn.uid)
        #expect(preferences.inputDeviceUID == nil)
        #expect(controller.systemDefaultLabel == "System Default (MacBook Microphone)")
    }

    @Test
    func explicitSelectionPersistsAcrossControllers() throws {
        let store = InMemoryPreferencesStore()
        let firstPreferences = makePreferences(store: store)
        let firstController = AudioInputDeviceController(
            catalog: FakeAudioInputDeviceCatalog(
                devices: [builtIn, studio],
                defaultUID: builtIn.uid
            ),
            preferences: firstPreferences
        )

        #expect(firstController.selectPickerValue(studio.uid))

        let reloadedPreferences = makePreferences(store: store)
        let reloadedController = AudioInputDeviceController(
            catalog: FakeAudioInputDeviceCatalog(
                devices: [builtIn, studio],
                defaultUID: builtIn.uid
            ),
            preferences: reloadedPreferences
        )
        #expect(reloadedController.selectedPickerValue == studio.uid)
        #expect(try reloadedController.resolveInputDeviceUID() == studio.uid)
    }

    @Test
    func disconnectedSelectionIsPreservedAndRecoversWhenDeviceReturns() throws {
        let stored = KylianPreferences(
            standardDictationShortcut: .standardDictationDefault,
            activeProfileID: "default",
            isCleanupEnabled: true,
            inputDeviceUID: studio.uid
        )
        let store = InMemoryPreferencesStore(stored)
        let preferences = makePreferences(store: store)
        let catalog = FakeAudioInputDeviceCatalog(
            devices: [builtIn],
            defaultUID: builtIn.uid
        )
        let controller = AudioInputDeviceController(
            catalog: catalog,
            preferences: preferences
        )

        #expect(controller.selectedDeviceIsUnavailable)
        #expect(controller.selectedPickerValue == studio.uid)
        #expect(throws: AudioInputDeviceError.self) {
            try controller.resolveInputDeviceUID()
        }
        #expect(store.storedPreferences.inputDeviceUID == studio.uid)

        catalog.devices.append(studio)
        catalog.notifyDevicesChanged()

        #expect(!controller.selectedDeviceIsUnavailable)
        #expect(try controller.resolveInputDeviceUID() == studio.uid)
        #expect(store.storedPreferences.inputDeviceUID == studio.uid)
    }

    @Test
    func switchingBackToSystemDefaultClearsPersistedUID() {
        let store = InMemoryPreferencesStore()
        let preferences = makePreferences(store: store)
        let controller = AudioInputDeviceController(
            catalog: FakeAudioInputDeviceCatalog(
                devices: [builtIn, studio],
                defaultUID: builtIn.uid
            ),
            preferences: preferences
        )

        #expect(controller.selectPickerValue(studio.uid))
        #expect(
            controller.selectPickerValue(
                AudioInputDeviceController.systemDefaultPickerValue
            )
        )
        #expect(store.storedPreferences.inputDeviceUID == nil)
    }

    @Test
    func stalePickerChoiceIsRejectedWithoutChangingPersistence() {
        let store = InMemoryPreferencesStore()
        let preferences = makePreferences(store: store)
        let controller = AudioInputDeviceController(
            catalog: FakeAudioInputDeviceCatalog(
                devices: [builtIn],
                defaultUID: builtIn.uid
            ),
            preferences: preferences
        )

        #expect(!controller.selectPickerValue("already-gone"))
        #expect(store.storedPreferences.inputDeviceUID == nil)
        #expect(controller.errorMessage?.contains("no longer available") == true)
    }

    private func makePreferences(
        store: InMemoryPreferencesStore = InMemoryPreferencesStore()
    ) -> KylianPreferencesController {
        KylianPreferencesController(
            store: store,
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )
    }
}

@MainActor
private final class FakeAudioInputDeviceCatalog: AudioInputDeviceCataloging {
    var devicesChangedHandler: (() -> Void)?
    var devices: [AudioInputDevice]
    var defaultUID: String?

    init(devices: [AudioInputDevice], defaultUID: String?) {
        self.devices = devices
        self.defaultUID = defaultUID
    }

    func inputDevices() -> [AudioInputDevice] {
        devices
    }

    func defaultInputDeviceUID() -> String? {
        defaultUID
    }

    func notifyDevicesChanged() {
        devicesChangedHandler?()
    }
}
