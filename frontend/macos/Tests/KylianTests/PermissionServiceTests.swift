import AVFoundation
import Foundation
import Testing
@testable import Kylian

@MainActor
@Suite("Permission service")
struct PermissionServiceTests {
    @Test
    func mapsSystemPermissionStatuses() {
        let accessibility = PermissionTestAccessibilityAuthorization()
        let service = SystemPermissionService(
            accessibilityAuthorization: accessibility,
            microphoneStatusProvider: { .notDetermined },
            settingsOpener: { _ in true }
        )

        #expect(service.status(for: .microphone) == .notDetermined)
        #expect(service.status(for: .accessibility) == .denied)

        accessibility.isTrusted = true

        #expect(service.status(for: .accessibility) == .ready)
    }

    @Test
    func usesDedicatedPrivacySettingsURLs() {
        #expect(
            SystemPermissionService.settingsURL(for: .microphone).absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        )
        #expect(
            SystemPermissionService.settingsURL(for: .accessibility).absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
    }

    @Test
    func presentsCalmActionablePermissionDescriptions() {
        #expect(
            KylianPermissionStatus.notDetermined.description(for: .microphone)
                == "Kylian will ask when you first dictate"
        )
        #expect(
            KylianPermissionStatus.denied.description(for: .accessibility)
                == "Permission needed; clipboard fallback remains available"
        )
    }

    @Test
    func opensRequestedPermissionPaneThroughInjectedBoundary() throws {
        let accessibility = PermissionTestAccessibilityAuthorization()
        var openedURLs: [URL] = []
        let service = SystemPermissionService(
            accessibilityAuthorization: accessibility,
            microphoneStatusProvider: { .authorized },
            settingsOpener: {
                openedURLs.append($0)
                return true
            }
        )

        #expect(service.openSystemSettings(for: .microphone))
        #expect(
            try #require(openedURLs.first).absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        )
    }

    @Test
    func controllerRefreshesStatusesAndDelegatesAccessibilityPrompt() {
        let service = PermissionTestService()
        let controller = PermissionController(service: service)

        #expect(controller.microphoneStatus == .notDetermined)
        #expect(controller.accessibilityStatus == .denied)

        service.microphoneStatus = .ready
        service.accessibilityStatus = .ready
        controller.requestAccessibilityAccessIfNeeded()

        #expect(service.accessibilityRequestCount == 1)
        #expect(controller.microphoneStatus == .ready)
        #expect(controller.accessibilityStatus == .ready)
    }

    @Test
    func controllerSurfacesSettingsOpenFailure() {
        let service = PermissionTestService()
        service.settingsOpenResult = false
        let controller = PermissionController(service: service)

        controller.openSystemSettings(for: .accessibility)

        #expect(controller.errorMessage == "Could not open Privacy & Security settings.")
        #expect(service.openedPermission == .accessibility)
    }
}

@MainActor
private final class PermissionTestAccessibilityAuthorization: AccessibilityAuthorizing {
    var isTrusted = false
    private(set) var requestCount = 0

    func requestAccessIfNeeded() {
        requestCount += 1
    }
}

@MainActor
private final class PermissionTestService: PermissionServicing {
    var microphoneStatus: KylianPermissionStatus = .notDetermined
    var accessibilityStatus: KylianPermissionStatus = .denied
    var settingsOpenResult = true
    private(set) var accessibilityRequestCount = 0
    private(set) var openedPermission: KylianPermission?

    func status(for permission: KylianPermission) -> KylianPermissionStatus {
        switch permission {
        case .microphone:
            microphoneStatus
        case .accessibility:
            accessibilityStatus
        }
    }

    func requestAccessibilityAccessIfNeeded() {
        accessibilityRequestCount += 1
    }

    func openSystemSettings(for permission: KylianPermission) -> Bool {
        openedPermission = permission
        return settingsOpenResult
    }
}
