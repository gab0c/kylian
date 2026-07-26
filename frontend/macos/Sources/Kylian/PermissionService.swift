import AppKit
@preconcurrency import ApplicationServices
import AVFoundation
import Combine
import Foundation

enum KylianPermission: Equatable {
    case microphone
    case accessibility
}

enum KylianPermissionStatus: Equatable {
    case ready
    case notDetermined
    case denied
    case restricted
    case unknown

    func description(for permission: KylianPermission) -> String {
        switch (permission, self) {
        case (_, .ready):
            "Ready"
        case (.microphone, .notDetermined):
            "Kylian will ask when you first dictate"
        case (.accessibility, .notDetermined):
            "Permission needed; clipboard fallback remains available"
        case (.microphone, .denied):
            "Denied; enable Kylian in Privacy & Security"
        case (.accessibility, .denied):
            "Permission needed; clipboard fallback remains available"
        case (_, .restricted):
            "Restricted on this Mac"
        case (_, .unknown):
            "Unknown"
        }
    }
}

@MainActor
protocol PermissionServicing: AnyObject {
    func status(for permission: KylianPermission) -> KylianPermissionStatus
    func requestAccessibilityAccessIfNeeded()

    @discardableResult
    func openSystemSettings(for permission: KylianPermission) -> Bool
}

@MainActor
final class SystemPermissionService: PermissionServicing {
    typealias MicrophoneStatusProvider = @MainActor () -> AVAuthorizationStatus
    typealias SettingsOpener = @MainActor (URL) -> Bool

    private let accessibilityAuthorization: any AccessibilityAuthorizing
    private let microphoneStatusProvider: MicrophoneStatusProvider
    private let settingsOpener: SettingsOpener

    init(
        accessibilityAuthorization: any AccessibilityAuthorizing,
        microphoneStatusProvider: @escaping MicrophoneStatusProvider = {
            AVCaptureDevice.authorizationStatus(for: .audio)
        },
        settingsOpener: @escaping SettingsOpener = {
            NSWorkspace.shared.open($0)
        }
    ) {
        self.accessibilityAuthorization = accessibilityAuthorization
        self.microphoneStatusProvider = microphoneStatusProvider
        self.settingsOpener = settingsOpener
    }

    func status(for permission: KylianPermission) -> KylianPermissionStatus {
        switch permission {
        case .microphone:
            switch microphoneStatusProvider() {
            case .authorized:
                .ready
            case .notDetermined:
                .notDetermined
            case .denied:
                .denied
            case .restricted:
                .restricted
            @unknown default:
                .unknown
            }
        case .accessibility:
            accessibilityAuthorization.isTrusted ? .ready : .denied
        }
    }

    func requestAccessibilityAccessIfNeeded() {
        accessibilityAuthorization.requestAccessIfNeeded()
    }

    @discardableResult
    func openSystemSettings(for permission: KylianPermission) -> Bool {
        settingsOpener(Self.settingsURL(for: permission))
    }

    static func settingsURL(for permission: KylianPermission) -> URL {
        let anchor = switch permission {
        case .microphone:
            "Privacy_Microphone"
        case .accessibility:
            "Privacy_Accessibility"
        }

        var components = URLComponents()
        components.scheme = "x-apple.systempreferences"
        components.path = "com.apple.preference.security"
        components.query = anchor
        // These fixed components always form a valid System Settings URL.
        return components.url!
    }
}

@MainActor
final class PermissionController: ObservableObject {
    @Published private(set) var microphoneStatus: KylianPermissionStatus
    @Published private(set) var accessibilityStatus: KylianPermissionStatus
    @Published private(set) var errorMessage: String?

    private let service: any PermissionServicing

    init(service: any PermissionServicing) {
        self.service = service
        microphoneStatus = service.status(for: .microphone)
        accessibilityStatus = service.status(for: .accessibility)
    }

    var microphoneStatusDescription: String {
        microphoneStatus.description(for: .microphone)
    }

    var accessibilityStatusDescription: String {
        accessibilityStatus.description(for: .accessibility)
    }

    func refresh() {
        microphoneStatus = service.status(for: .microphone)
        accessibilityStatus = service.status(for: .accessibility)
    }

    func requestAccessibilityAccessIfNeeded() {
        service.requestAccessibilityAccessIfNeeded()
        refresh()
    }

    func openSystemSettings(for permission: KylianPermission) {
        guard service.openSystemSettings(for: permission) else {
            errorMessage = "Could not open Privacy & Security settings."
            return
        }
        errorMessage = nil
    }
}
