import Carbon
import Foundation

enum GlobalShortcutEvent: Equatable, Sendable {
    case pressed
    case released
    case cancelled
}

enum GlobalShortcutHardwareEvent: Equatable, Sendable {
    case keyDown
    case keyUp
}

struct ShortcutEventGate: Sendable {
    private(set) var isPressed = false

    mutating func receive(_ event: GlobalShortcutHardwareEvent) -> GlobalShortcutEvent? {
        switch event {
        case .keyDown:
            guard !isPressed else {
                return nil
            }
            isPressed = true
            return .pressed
        case .keyUp:
            guard isPressed else {
                return nil
            }
            isPressed = false
            return .released
        }
    }

    mutating func cancel() -> GlobalShortcutEvent? {
        guard isPressed else {
            return nil
        }
        isPressed = false
        return .cancelled
    }
}

@MainActor
protocol GlobalShortcutRegistering: AnyObject {
    var isPaused: Bool { get }
    var eventHandler: ((KylianShortcutAction, GlobalShortcutEvent) -> Void)? { get set }

    func configuredShortcut(for action: KylianShortcutAction) -> KeyboardShortcut?
    func activeShortcut(for action: KylianShortcutAction) -> KeyboardShortcut?

    /// Replaces the configured shortcut for one action transactionally. If
    /// registration fails, the previous active shortcut and configuration
    /// remain unchanged.
    func replaceShortcut(_ shortcut: KeyboardShortcut, for action: KylianShortcutAction) throws

    /// Suspends one action's registration without erasing its configured
    /// shortcut, so a feature such as AI Compose can become unavailable while
    /// AI is disabled and return with its previous shortcut afterwards.
    func setActionSuspended(_ suspended: Bool, for action: KylianShortcutAction) throws

    func setPaused(_ isPaused: Bool) throws
    func unregister() throws
}

enum GlobalShortcutRegistrationError: LocalizedError, Equatable, Sendable {
    case eventHandlerInstallationFailed(status: OSStatus)
    case shortcutAlreadyInUse
    case registrationFailed(status: OSStatus)
    case unregistrationFailed(status: OSStatus)
    case noShortcutConfigured

    var errorDescription: String? {
        switch self {
        case .eventHandlerInstallationFailed:
            "Kylian could not start its global shortcut listener. Quit and reopen Kylian."
        case .shortcutAlreadyInUse:
            "macOS or another app is already using that shortcut. Choose a different shortcut."
        case .registrationFailed:
            "macOS refused to register that shortcut. Choose a different shortcut or reopen Kylian."
        case .unregistrationFailed:
            "Kylian could not update the active shortcut. Quit and reopen Kylian, then try again."
        case .noShortcutConfigured:
            "No shortcut is configured. Choose a shortcut before resuming shortcuts."
        }
    }
}

@MainActor
final class CarbonGlobalShortcutService: GlobalShortcutRegistering {
    private struct Registration {
        let shortcut: KeyboardShortcut
        let hotKeyID: EventHotKeyID
        let reference: EventHotKeyRef
    }

    private static let signature: OSType = 0x4B_59_4C_4E // "KYLN"

    private var eventHandlerReference: EventHandlerRef?
    private var registrations: [KylianShortcutAction: Registration] = [:]
    private var configuredShortcuts: [KylianShortcutAction: KeyboardShortcut] = [:]
    private var suspendedActions: Set<KylianShortcutAction> = []
    private var escapeCancellationRegistrations: [Registration] = []
    private var escapeSessionAction: KylianShortcutAction?
    private var eventGates: [KylianShortcutAction: ShortcutEventGate] = [:]
    private var nextHotKeyID: UInt32 = 1

    private(set) var isPaused = false
    var eventHandler: ((KylianShortcutAction, GlobalShortcutEvent) -> Void)?

    init() throws {
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]
        var installedHandler: EventHandlerRef?
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = eventTypes.withUnsafeMutableBufferPointer { buffer in
            InstallEventHandler(
                GetApplicationEventTarget(),
                carbonGlobalShortcutEventHandler,
                buffer.count,
                buffer.baseAddress,
                userData,
                &installedHandler
            )
        }

        guard status == noErr else {
            throw GlobalShortcutRegistrationError.eventHandlerInstallationFailed(status: status)
        }
        eventHandlerReference = installedHandler
    }

    isolated deinit {
        for escapeCancellationRegistration in escapeCancellationRegistrations {
            UnregisterEventHotKey(escapeCancellationRegistration.reference)
        }
        for registration in registrations.values {
            UnregisterEventHotKey(registration.reference)
        }
        if let eventHandlerReference {
            RemoveEventHandler(eventHandlerReference)
        }
    }

    func configuredShortcut(for action: KylianShortcutAction) -> KeyboardShortcut? {
        configuredShortcuts[action]
    }

    func activeShortcut(for action: KylianShortcutAction) -> KeyboardShortcut? {
        registrations[action]?.shortcut
    }

    func replaceShortcut(_ shortcut: KeyboardShortcut, for action: KylianShortcutAction) throws {
        guard shortcut != configuredShortcuts[action] else {
            return
        }

        if isPaused || suspendedActions.contains(action) {
            let probe = try makeRegistration(for: shortcut)
            let status = UnregisterEventHotKey(probe.reference)
            guard status == noErr else {
                throw GlobalShortcutRegistrationError.unregistrationFailed(status: status)
            }
            configuredShortcuts[action] = shortcut
            return
        }

        let candidate = try makeRegistration(for: shortcut)

        do {
            try deactivateEscapeCancellationRegistration()
        } catch {
            UnregisterEventHotKey(candidate.reference)
            throw error
        }

        if let current = registrations[action] {
            let unregisterStatus = UnregisterEventHotKey(current.reference)
            guard unregisterStatus == noErr else {
                UnregisterEventHotKey(candidate.reference)
                throw GlobalShortcutRegistrationError.unregistrationFailed(status: unregisterStatus)
            }
        }

        let cancellation = cancelGate(for: action)
        registrations[action] = candidate
        configuredShortcuts[action] = shortcut
        if let cancellation {
            eventHandler?(action, cancellation)
        }
    }

    func setActionSuspended(_ suspended: Bool, for action: KylianShortcutAction) throws {
        if suspended {
            guard !suspendedActions.contains(action) else {
                return
            }
            try deactivateRegistration(for: action)
            suspendedActions.insert(action)
            return
        }

        guard suspendedActions.contains(action) else {
            return
        }

        guard !isPaused, let shortcut = configuredShortcuts[action] else {
            suspendedActions.remove(action)
            return
        }
        let candidate = try makeRegistration(for: shortcut)
        suspendedActions.remove(action)
        registrations[action] = candidate
    }

    func setPaused(_ shouldPause: Bool) throws {
        guard shouldPause != isPaused else {
            return
        }

        if shouldPause {
            try deactivateAllRegistrations()
            isPaused = true
            return
        }

        let resumableActions = KylianShortcutAction.allCases.filter {
            $0.isUserConfigurable && !suspendedActions.contains($0)
        }
        guard resumableActions.contains(where: { configuredShortcuts[$0] != nil }) else {
            throw GlobalShortcutRegistrationError.noShortcutConfigured
        }

        var activated: [KylianShortcutAction: Registration] = [:]
        do {
            for action in resumableActions {
                guard let shortcut = configuredShortcuts[action] else {
                    continue
                }
                activated[action] = try makeRegistration(for: shortcut)
            }
        } catch {
            for registration in activated.values {
                UnregisterEventHotKey(registration.reference)
            }
            throw error
        }
        registrations = activated
        isPaused = false
    }

    func unregister() throws {
        try deactivateAllRegistrations()
        isPaused = true
    }

    fileprivate func receiveCarbonEvent(
        kind: UInt32,
        hotKeyID: EventHotKeyID
    ) {
        if
            hotKeyID.signature == Self.signature,
            escapeCancellationRegistrations.contains(where: { $0.hotKeyID.id == hotKeyID.id })
        {
            receiveEscapeCancellationEvent(kind: kind)
            return
        }

        guard
            !isPaused,
            hotKeyID.signature == Self.signature,
            let (action, _) = registrations.first(where: { $0.value.hotKeyID.id == hotKeyID.id })
        else {
            return
        }

        let hardwareEvent: GlobalShortcutHardwareEvent
        switch kind {
        case UInt32(kEventHotKeyPressed):
            hardwareEvent = .keyDown
        case UInt32(kEventHotKeyReleased):
            hardwareEvent = .keyUp
        default:
            return
        }

        var gate = eventGates[action] ?? ShortcutEventGate()
        let event = gate.receive(hardwareEvent)
        eventGates[action] = gate
        guard let event else {
            return
        }

        switch event {
        case .pressed:
            do {
                try activateEscapeCancellationIfNeeded(for: action)
                eventHandler?(action, .pressed)
            } catch {
                eventHandler?(action, .pressed)
                if let cancellation = cancelGate(for: action) {
                    eventHandler?(action, cancellation)
                }
            }
        case .released:
            if escapeSessionAction == action {
                do {
                    try deactivateEscapeCancellationRegistration()
                } catch {
                    // A later pause, replacement, or shutdown retries cleanup.
                }
            }
            eventHandler?(action, .released)
        case .cancelled:
            eventHandler?(action, .cancelled)
        }
    }

    private func makeRegistration(for shortcut: KeyboardShortcut) throws -> Registration {
        let hotKeyID = EventHotKeyID(
            signature: Self.signature,
            id: takeNextHotKeyID()
        )
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers.carbonFlags,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &reference
        )

        guard status == noErr, let reference else {
            if status == eventHotKeyExistsErr {
                throw GlobalShortcutRegistrationError.shortcutAlreadyInUse
            }
            throw GlobalShortcutRegistrationError.registrationFailed(status: status)
        }

        return Registration(
            shortcut: shortcut,
            hotKeyID: hotKeyID,
            reference: reference
        )
    }

    /// Registers Escape for every modifier state it can arrive with while the
    /// active shortcut is held. A bare Escape registration never fires while
    /// the user still holds the shortcut's modifiers, so each subset of those
    /// modifiers needs its own registration. Only one action can own the
    /// Escape cancellation session at a time.
    private func activateEscapeCancellationIfNeeded(for action: KylianShortcutAction) throws {
        guard escapeCancellationRegistrations.isEmpty else {
            return
        }

        let heldModifiers = registrations[action]?.shortcut.modifiers ?? []
        var registrations: [Registration] = []

        for modifiers in heldModifiers.cancellationModifierStates {
            // The system or another app may already own one of these states
            // (for example Command-Option-Escape). That state simply will not
            // cancel; the remaining registrations still do.
            if let escape = try? makeRegistration(
                for: KeyboardShortcut(
                    keyCode: KeyboardShortcut.escapeKeyCode,
                    modifiers: modifiers
                )
            ) {
                registrations.append(escape)
            }
        }

        guard !registrations.isEmpty else {
            // Every state was refused, so cancellation could never fire. Fail
            // the press safe: the caller reports it and cancels the recording.
            throw GlobalShortcutRegistrationError.shortcutAlreadyInUse
        }
        escapeCancellationRegistrations = registrations
        escapeSessionAction = action
    }

    private func takeNextHotKeyID() -> UInt32 {
        let value = nextHotKeyID
        nextHotKeyID &+= 1
        if nextHotKeyID == 0 {
            nextHotKeyID = 1
        }
        return value
    }

    private func deactivateRegistration(for action: KylianShortcutAction) throws {
        if escapeSessionAction == action {
            try deactivateEscapeCancellationRegistration()
        }

        if let registration = registrations[action] {
            let status = UnregisterEventHotKey(registration.reference)
            guard status == noErr else {
                throw GlobalShortcutRegistrationError.unregistrationFailed(status: status)
            }
            registrations[action] = nil
        }

        if let cancellation = cancelGate(for: action) {
            eventHandler?(action, cancellation)
        }
    }

    private func deactivateAllRegistrations() throws {
        try deactivateEscapeCancellationRegistration()

        var failureStatus = noErr
        var remaining: [KylianShortcutAction: Registration] = [:]
        for (action, registration) in registrations {
            let status = UnregisterEventHotKey(registration.reference)
            if status == noErr {
                continue
            }
            failureStatus = status
            remaining[action] = registration
        }
        registrations = remaining

        for action in KylianShortcutAction.allCases where action.isUserConfigurable {
            if let cancellation = cancelGate(for: action) {
                eventHandler?(action, cancellation)
            }
        }

        guard remaining.isEmpty else {
            throw GlobalShortcutRegistrationError.unregistrationFailed(status: failureStatus)
        }
    }

    private func cancelGate(for action: KylianShortcutAction) -> GlobalShortcutEvent? {
        var gate = eventGates[action] ?? ShortcutEventGate()
        let cancellation = gate.cancel()
        eventGates[action] = gate
        return cancellation
    }

    private func receiveEscapeCancellationEvent(kind: UInt32) {
        guard kind == UInt32(kEventHotKeyPressed) else {
            return
        }

        let action = escapeSessionAction
        do {
            try deactivateEscapeCancellationRegistration()
        } catch {
            // The primary key release or service shutdown retries cleanup.
        }

        guard let action, let cancellation = cancelGate(for: action) else {
            return
        }
        eventHandler?(action, cancellation)
    }

    private func deactivateEscapeCancellationRegistration() throws {
        guard !escapeCancellationRegistrations.isEmpty else {
            escapeSessionAction = nil
            return
        }

        var failureStatus = noErr
        var remaining: [Registration] = []
        for registration in escapeCancellationRegistrations {
            let status = UnregisterEventHotKey(registration.reference)
            if status == noErr {
                continue
            }
            failureStatus = status
            remaining.append(registration)
        }
        escapeCancellationRegistrations = remaining

        guard remaining.isEmpty else {
            throw GlobalShortcutRegistrationError.unregistrationFailed(status: failureStatus)
        }
        escapeSessionAction = nil
    }
}

private func carbonGlobalShortcutEventHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let parameterStatus = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard parameterStatus == noErr else {
        return parameterStatus
    }

    let service = Unmanaged<CarbonGlobalShortcutService>
        .fromOpaque(userData)
        .takeUnretainedValue()
    let kind = GetEventKind(event)
    MainActor.assumeIsolated {
        service.receiveCarbonEvent(kind: kind, hotKeyID: hotKeyID)
    }
    return noErr
}

private extension KeyboardShortcutModifiers {
    var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.control) {
            flags |= UInt32(controlKey)
        }
        if contains(.option) {
            flags |= UInt32(optionKey)
        }
        if contains(.shift) {
            flags |= UInt32(shiftKey)
        }
        if contains(.command) {
            flags |= UInt32(cmdKey)
        }
        return flags
    }
}
