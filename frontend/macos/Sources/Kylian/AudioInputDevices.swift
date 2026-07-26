import AVFoundation
import Foundation

struct AudioInputDevice: Identifiable, Equatable, Sendable {
    let uid: String
    let name: String

    var id: String { uid }
}

@MainActor
protocol AudioInputDeviceCataloging: AnyObject {
    var devicesChangedHandler: (() -> Void)? { get set }

    func inputDevices() -> [AudioInputDevice]
    func defaultInputDeviceUID() -> String?
}

@MainActor
protocol AudioInputDeviceResolving: AnyObject {
    func resolveInputDeviceUID() throws -> String
}

@MainActor
final class AudioInputDeviceController: ObservableObject, AudioInputDeviceResolving {
    static let systemDefaultPickerValue = ""

    @Published private(set) var devices: [AudioInputDevice] = []
    @Published private(set) var defaultDeviceUID: String?
    @Published private(set) var errorMessage: String?

    private let catalog: any AudioInputDeviceCataloging
    private let preferences: KylianPreferencesController

    var selectedPickerValue: String {
        preferences.inputDeviceUID ?? Self.systemDefaultPickerValue
    }

    var selectedDeviceIsUnavailable: Bool {
        guard let selectedUID = preferences.inputDeviceUID else {
            return false
        }
        return !devices.contains { $0.uid == selectedUID }
    }

    var systemDefaultLabel: String {
        guard let defaultDeviceUID,
              let device = devices.first(where: { $0.uid == defaultDeviceUID }) else {
            return "System Default"
        }
        return "System Default (\(device.name))"
    }

    init(
        catalog: any AudioInputDeviceCataloging,
        preferences: KylianPreferencesController
    ) {
        self.catalog = catalog
        self.preferences = preferences
        catalog.devicesChangedHandler = { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    func refresh() {
        devices = catalog.inputDevices().sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        defaultDeviceUID = catalog.defaultInputDeviceUID()
        errorMessage = nil
    }

    @discardableResult
    func selectPickerValue(_ value: String) -> Bool {
        let requestedUID = value == Self.systemDefaultPickerValue ? nil : value
        if let requestedUID,
           !devices.contains(where: { $0.uid == requestedUID }) {
            errorMessage = "That input device is no longer available."
            return false
        }

        let didPersist = preferences.setInputDeviceUID(requestedUID)
        if didPersist {
            errorMessage = nil
            objectWillChange.send()
        }
        return didPersist
    }

    func resolveInputDeviceUID() throws -> String {
        refresh()

        if let requestedUID = preferences.inputDeviceUID {
            guard devices.contains(where: { $0.uid == requestedUID }) else {
                throw AudioInputDeviceError.selectedDeviceUnavailable
            }
            return requestedUID
        }

        guard let defaultDeviceUID,
              devices.contains(where: { $0.uid == defaultDeviceUID }) else {
            throw AudioInputDeviceError.defaultInputUnavailable
        }
        return defaultDeviceUID
    }
}

@MainActor
final class SystemAudioInputDeviceCatalog: AudioInputDeviceCataloging {
    var devicesChangedHandler: (() -> Void)?

    private let discoverySession: AVCaptureDevice.DiscoverySession
    private let observerBag: NotificationObserverBag

    init(notificationCenter: NotificationCenter = .default) {
        observerBag = NotificationObserverBag(notificationCenter: notificationCenter)
        discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone],
            mediaType: .audio,
            position: .unspecified
        )

        for name in [
            AVCaptureDevice.wasConnectedNotification,
            AVCaptureDevice.wasDisconnectedNotification
        ] {
            observerBag.tokens.append(
                notificationCenter.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.devicesChangedHandler?()
                    }
                }
            )
        }
    }

    func inputDevices() -> [AudioInputDevice] {
        discoverySession.devices.map {
            AudioInputDevice(uid: $0.uniqueID, name: $0.localizedName)
        }
    }

    func defaultInputDeviceUID() -> String? {
        AVCaptureDevice.default(for: .audio)?.uniqueID
    }
}

private final class NotificationObserverBag: @unchecked Sendable {
    let notificationCenter: NotificationCenter
    var tokens: [NSObjectProtocol] = []

    init(notificationCenter: NotificationCenter) {
        self.notificationCenter = notificationCenter
    }

    deinit {
        for token in tokens {
            notificationCenter.removeObserver(token)
        }
    }
}

enum AudioInputDeviceError: LocalizedError {
    case selectedDeviceUnavailable
    case defaultInputUnavailable

    var errorDescription: String? {
        switch self {
        case .selectedDeviceUnavailable:
            "The selected microphone is disconnected. Reconnect it or choose another input device in Kylian Settings."
        case .defaultInputUnavailable:
            "No system input device is available. Connect a microphone and try again."
        }
    }
}
