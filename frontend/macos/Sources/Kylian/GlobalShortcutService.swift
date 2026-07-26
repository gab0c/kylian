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
    var configuredShortcut: KeyboardShortcut? { get }
    var activeShortcut: KeyboardShortcut? { get }
    var isPaused: Bool { get }
    var eventHandler: ((GlobalShortcutEvent) -> Void)? { get set }

    /// Replaces the configured shortcut transactionally. If registration fails,
    /// the previous active shortcut and configuration remain unchanged.
    func replaceShortcut(_ shortcut: KeyboardShortcut) throws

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
    private var registration: Registration?
    private var escapeCancellationRegistrations: [Registration] = []
    private var eventGate = ShortcutEventGate()
    private var nextHotKeyID: UInt32 = 1

    private(set) var configuredShortcut: KeyboardShortcut?
    private(set) var isPaused = false
    var eventHandler: ((GlobalShortcutEvent) -> Void)?

    var activeShortcut: KeyboardShortcut? {
        registration?.shortcut
    }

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
        if let registration {
            UnregisterEventHotKey(registration.reference)
        }
        if let eventHandlerReference {
            RemoveEventHandler(eventHandlerReference)
        }
    }

    func replaceShortcut(_ shortcut: KeyboardShortcut) throws {
        guard shortcut != configuredShortcut else {
            return
        }

        if isPaused {
            let probe = try makeRegistration(for: shortcut)
            let status = UnregisterEventHotKey(probe.reference)
            guard status == noErr else {
                throw GlobalShortcutRegistrationError.unregistrationFailed(status: status)
            }
            configuredShortcut = shortcut
            return
        }

        let candidate = try makeRegistration(for: shortcut)

        do {
            try deactivateEscapeCancellationRegistration()
        } catch {
            UnregisterEventHotKey(candidate.reference)
            throw error
        }

        if let current = registration {
            let unregisterStatus = UnregisterEventHotKey(current.reference)
            guard unregisterStatus == noErr else {
                UnregisterEventHotKey(candidate.reference)
                throw GlobalShortcutRegistrationError.unregistrationFailed(status: unregisterStatus)
            }
        }

        let cancellation = eventGate.cancel()
        registration = candidate
        configuredShortcut = shortcut
        if let cancellation {
            eventHandler?(cancellation)
        }
    }

    func setPaused(_ shouldPause: Bool) throws {
        guard shouldPause != isPaused else {
            return
        }

        if shouldPause {
            try deactivateRegistration()
            isPaused = true
            return
        }

        guard let configuredShortcut else {
            throw GlobalShortcutRegistrationError.noShortcutConfigured
        }

        let candidate = try makeRegistration(for: configuredShortcut)
        registration = candidate
        isPaused = false
    }

    func unregister() throws {
        try deactivateRegistration()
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
            hotKeyID.id == registration?.hotKeyID.id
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

        guard let event = eventGate.receive(hardwareEvent) else {
            return
        }

        switch event {
        case .pressed:
            do {
                escapeCancellationRegistrations = try makeEscapeCancellationRegistrations()
                eventHandler?(.pressed)
            } catch {
                eventHandler?(.pressed)
                if let cancellation = eventGate.cancel() {
                    eventHandler?(cancellation)
                }
            }
        case .released:
            do {
                try deactivateEscapeCancellationRegistration()
            } catch {
                // A later pause, replacement, or shutdown retries cleanup.
            }
            eventHandler?(.released)
        case .cancelled:
            eventHandler?(.cancelled)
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
    /// modifiers needs its own registration.
    private func makeEscapeCancellationRegistrations() throws -> [Registration] {
        let heldModifiers = registration?.shortcut.modifiers ?? []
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
        return registrations
    }

    private func takeNextHotKeyID() -> UInt32 {
        let value = nextHotKeyID
        nextHotKeyID &+= 1
        if nextHotKeyID == 0 {
            nextHotKeyID = 1
        }
        return value
    }

    private func deactivateRegistration() throws {
        try deactivateEscapeCancellationRegistration()

        if let registration {
            let status = UnregisterEventHotKey(registration.reference)
            guard status == noErr else {
                throw GlobalShortcutRegistrationError.unregistrationFailed(status: status)
            }
            self.registration = nil
        }

        if let cancellation = eventGate.cancel() {
            eventHandler?(cancellation)
        }
    }

    private func receiveEscapeCancellationEvent(kind: UInt32) {
        guard kind == UInt32(kEventHotKeyPressed) else {
            return
        }

        do {
            try deactivateEscapeCancellationRegistration()
        } catch {
            // The primary key release or service shutdown retries cleanup.
        }

        if let cancellation = eventGate.cancel() {
            eventHandler?(cancellation)
        }
    }

    private func deactivateEscapeCancellationRegistration() throws {
        guard !escapeCancellationRegistrations.isEmpty else {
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
