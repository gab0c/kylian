import Combine
import Foundation

@MainActor
final class KylianAppEnvironment: ObservableObject {
    let preferences: KylianPreferencesController
    let audioInputDevices: AudioInputDeviceController
    let permissions: PermissionController
    let coordinator: DictationCoordinator
    let viewModel: AppViewModel

    private var hasStarted = false

    init() {
        let registrar: any GlobalShortcutRegistering
        do {
            registrar = try CarbonGlobalShortcutService()
        } catch {
            registrar = UnavailableGlobalShortcutService(error: error)
        }

        let preferences = KylianPreferencesController(
            store: UserDefaultsKylianPreferencesStore(),
            shortcutRegistrar: registrar
        )
        let audioInputDevices = AudioInputDeviceController(
            catalog: SystemAudioInputDeviceCatalog(),
            preferences: preferences
        )
        let accessibilityAuthorization = SystemAccessibilityAuthorization()
        let permissions = PermissionController(
            service: SystemPermissionService(
                accessibilityAuthorization: accessibilityAuthorization
            )
        )
        let api = DictationAPI(baseURL: Self.backendURL())
        let insertion = TextInsertionService(
            directInserter: AccessibilityTextInserter(),
            pasteboard: SystemPasteboard(),
            pasteCommand: SystemPasteCommandSender()
        )
        let targetScreenContext = TargetScreenContext()
        let coordinator = DictationCoordinator(
            audio: AudioRecorder(inputDevices: audioInputDevices),
            api: api,
            targetCapture: ScreenTrackingTargetCapture(
                base: AccessibilityTargetCapture(),
                screenContext: targetScreenContext
            ),
            textDelivery: insertion,
            settings: preferences,
            pill: FloatingPillPresenter(
                targetScreenContext: targetScreenContext
            )
        )

        self.preferences = preferences
        self.audioInputDevices = audioInputDevices
        self.permissions = permissions
        self.coordinator = coordinator
        let viewModel = AppViewModel(api: api, preferences: preferences)
        self.viewModel = viewModel

        coordinator.onHistoryChanged = { [weak viewModel] in
            Task { @MainActor in
                await viewModel?.refreshHistory()
            }
        }

        preferences.onShortcutEvent = { [weak coordinator] event in
            coordinator?.handleShortcutEvent(event)
        }
        _ = preferences.startShortcutService()
    }

    func start() async {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        permissions.requestAccessibilityAccessIfNeeded()
        _ = preferences.startShortcutService()
        await viewModel.refreshAll()
    }

    private static func backendURL() -> URL {
        if let configured = ProcessInfo.processInfo.environment["KYLIAN_BACKEND_URL"],
           let url = URL(string: configured),
           let scheme = url.scheme,
           ["http", "https"].contains(scheme),
           let host = url.host,
           LoopbackHostValidator.isAllowed(host) {
            return url
        }

        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = 8787
        // These fixed components always form a valid URL.
        return components.url!
    }
}

enum LoopbackHostValidator {
    static func isAllowed(_ host: String) -> Bool {
        let normalizedHost = host.lowercased()
        if normalizedHost == "localhost"
            || normalizedHost == "::1"
            || normalizedHost == "[::1]" {
            return true
        }

        let octets = normalizedHost.split(
            separator: ".",
            omittingEmptySubsequences: false
        )
        guard octets.count == 4,
              octets[0] == "127" else {
            return false
        }

        return octets.allSatisfy { octet in
            guard !octet.isEmpty,
                  octet.utf8.allSatisfy({ (48 ... 57).contains($0) }),
                  let value = UInt8(octet) else {
                return false
            }

            // Reject ambiguous forms such as 127.000.000.001. A canonical
            // decimal dotted-quad cannot be reinterpreted as a hostname or an
            // octal address by another URL/network layer.
            return String(value) == octet
        }
    }
}

extension KylianPreferencesController: DictationSettingsProviding {
    var cleanupEnabled: Bool {
        isCleanupEnabled
    }
}

@MainActor
private final class UnavailableGlobalShortcutService: GlobalShortcutRegistering {
    private let underlyingError: Error

    private(set) var configuredShortcut: KeyboardShortcut?
    private(set) var activeShortcut: KeyboardShortcut?
    private(set) var isPaused = true
    var eventHandler: ((GlobalShortcutEvent) -> Void)?

    init(error: Error) {
        underlyingError = error
    }

    func replaceShortcut(_ shortcut: KeyboardShortcut) throws {
        throw underlyingError
    }

    func setPaused(_ isPaused: Bool) throws {
        if !isPaused {
            throw underlyingError
        }
        self.isPaused = true
    }

    func unregister() throws {
        activeShortcut = nil
        isPaused = true
    }
}
