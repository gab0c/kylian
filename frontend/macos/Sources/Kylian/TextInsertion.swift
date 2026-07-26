import AppKit
@preconcurrency import ApplicationServices
import Foundation

@MainActor
protocol AccessibilityAuthorizing {
    var isTrusted: Bool { get }
    func requestAccessIfNeeded()
}

@MainActor
final class SystemAccessibilityAuthorization: AccessibilityAuthorizing {
    var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    func requestAccessIfNeeded() {
        guard !isTrusted else {
            return
        }
        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}

@MainActor
final class CapturedTextTarget {
    let processIdentifier: pid_t?
    fileprivate let accessibilityElement: AXUIElement?

    init(
        processIdentifier: pid_t? = nil,
        accessibilityElement: AXUIElement? = nil
    ) {
        self.processIdentifier = processIdentifier
        self.accessibilityElement = accessibilityElement
    }
}

@MainActor
protocol ActiveTargetCapturing {
    func captureTarget() -> CapturedTextTarget
}

@MainActor
final class AccessibilityTargetCapture: ActiveTargetCapturing {
    func captureTarget() -> CapturedTextTarget {
        let processIdentifier = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )

        guard result == .success,
              let focusedValue,
              CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return CapturedTextTarget(processIdentifier: processIdentifier)
        }

        let focusedElement = focusedValue as! AXUIElement
        AXUIElementSetMessagingTimeout(focusedElement, 1)
        return CapturedTextTarget(
            processIdentifier: processIdentifier,
            accessibilityElement: focusedElement
        )
    }
}

enum TextDeliveryResult: Equatable {
    case inserted
    case copiedToClipboard

    var deliveryStatus: DeliveryStatus {
        switch self {
        case .inserted:
            .inserted
        case .copiedToClipboard:
            .copiedToClipboard
        }
    }
}

@MainActor
protocol TextDelivering {
    func deliver(_ text: String, to target: CapturedTextTarget) async -> TextDeliveryResult
}

@MainActor
protocol DirectTextInserting {
    func insert(
        _ text: String,
        into target: CapturedTextTarget
    ) -> DirectTextInsertionResult
}

enum DirectTextInsertionResult: Equatable {
    case inserted
    case notInserted
    case unverifiable
}

struct AccessibilityTextSnapshot: Equatable {
    let value: String
    let selectedRange: NSRange

    func replacingSelection(with text: String) -> String? {
        let value = value as NSString
        guard selectedRange.location <= value.length,
              selectedRange.length <= value.length - selectedRange.location else {
            return nil
        }

        return value.replacingCharacters(in: selectedRange, with: text)
    }
}

@MainActor
final class AccessibilityTextInserter: DirectTextInserting {
    typealias AccessCheck = @MainActor () -> Bool
    typealias SnapshotReader = @MainActor (CapturedTextTarget) -> AccessibilityTextSnapshot?
    typealias TextReader = @MainActor (CapturedTextTarget) -> String?
    typealias SelectedTextSetter = @MainActor (String, CapturedTextTarget) -> Bool

    private let hasRequiredAccess: AccessCheck
    private let readSnapshot: SnapshotReader
    private let readText: TextReader
    private let setSelectedText: SelectedTextSetter

    init(
        hasRequiredAccess: @escaping AccessCheck = {
            AXIsProcessTrusted()
        },
        readSnapshot: @escaping SnapshotReader = AccessibilityTextInserter.snapshot,
        readText: @escaping TextReader = AccessibilityTextInserter.text,
        setSelectedText: @escaping SelectedTextSetter = AccessibilityTextInserter.setSelectedText
    ) {
        self.hasRequiredAccess = hasRequiredAccess
        self.readSnapshot = readSnapshot
        self.readText = readText
        self.setSelectedText = setSelectedText
    }

    func insert(
        _ text: String,
        into target: CapturedTextTarget
    ) -> DirectTextInsertionResult {
        guard hasRequiredAccess(),
              let snapshot = readSnapshot(target),
              let expectedValue = snapshot.replacingSelection(with: text) else {
            return .notInserted
        }

        guard setSelectedText(text, target) else {
            return .notInserted
        }
        guard let resultingValue = readText(target) else {
            // The AX write has already been accepted. Retrying through paste
            // could insert the same text twice, so expose the uncertainty to
            // the delivery service instead.
            return .unverifiable
        }

        // Some web and Electron editors report a successful AXSelectedText
        // write without changing their content. Only report direct insertion
        // as a failure when the accessible value is definitely unchanged.
        // A target may normalize the inserted text, and pasting again after
        // any mutation could duplicate or corrupt the user's content.
        if resultingValue == expectedValue || resultingValue != snapshot.value {
            return .inserted
        }
        return .notInserted
    }

    fileprivate static func snapshot(_ target: CapturedTextTarget) -> AccessibilityTextSnapshot? {
        guard let value = text(target),
              let element = target.accessibilityElement else {
            return nil
        }

        var selectedRangeValue: CFTypeRef?
        let rangeResult = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &selectedRangeValue
        )
        guard rangeResult == .success,
              let selectedRangeValue,
              CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() else {
            return nil
        }

        let accessibilityValue = selectedRangeValue as! AXValue
        var selectedRange = CFRange(location: 0, length: 0)
        guard AXValueGetType(accessibilityValue) == .cfRange,
              AXValueGetValue(accessibilityValue, .cfRange, &selectedRange),
              selectedRange.location >= 0,
              selectedRange.length >= 0 else {
            return nil
        }

        return AccessibilityTextSnapshot(
            value: value,
            selectedRange: NSRange(
                location: selectedRange.location,
                length: selectedRange.length
            )
        )
    }

    fileprivate static func text(_ target: CapturedTextTarget) -> String? {
        guard let element = target.accessibilityElement else {
            return nil
        }

        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &value
        )
        guard result == .success else {
            return nil
        }

        return value as? String
    }

    private static func setSelectedText(_ text: String, in target: CapturedTextTarget) -> Bool {
        guard let element = target.accessibilityElement else {
            return false
        }

        var isSettable = DarwinBoolean(false)
        let settableResult = AXUIElementIsAttributeSettable(
            element,
            kAXSelectedTextAttribute as CFString,
            &isSettable
        )
        guard settableResult == .success, isSettable.boolValue else {
            return false
        }

        return AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFString
        ) == .success
    }
}

struct PasteboardItemSnapshot: Equatable {
    struct Representation: Equatable {
        let type: String
        let data: Data
    }

    let representations: [Representation]
}

struct PasteboardSnapshot: Equatable {
    let items: [PasteboardItemSnapshot]
}

@MainActor
protocol PasteboardAccessing {
    func snapshot() -> PasteboardSnapshot
    func writeText(_ text: String) -> Int
    func restore(_ snapshot: PasteboardSnapshot, ifUnchangedSince changeCount: Int)
}

@MainActor
final class SystemPasteboard: PasteboardAccessing {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func snapshot() -> PasteboardSnapshot {
        let sourceItems: [NSPasteboardItem] = pasteboard.pasteboardItems ?? []
        let items: [PasteboardItemSnapshot] = sourceItems.map { item in
            let representations = item.types.compactMap { type -> PasteboardItemSnapshot.Representation? in
                guard let data = item.data(forType: type) else {
                    return nil
                }
                return PasteboardItemSnapshot.Representation(type: type.rawValue, data: data)
            }
            return PasteboardItemSnapshot(representations: representations)
        }
        return PasteboardSnapshot(items: items)
    }

    func writeText(_ text: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return pasteboard.changeCount
    }

    func restore(_ snapshot: PasteboardSnapshot, ifUnchangedSince changeCount: Int) {
        guard pasteboard.changeCount == changeCount else {
            return
        }

        pasteboard.clearContents()
        guard !snapshot.items.isEmpty else {
            return
        }

        let items = snapshot.items.map { snapshotItem in
            let item = NSPasteboardItem()
            for representation in snapshotItem.representations {
                item.setData(
                    representation.data,
                    forType: NSPasteboard.PasteboardType(representation.type)
                )
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}

@MainActor
protocol PasteCommandSending {
    func sendPaste(_ text: String, to target: CapturedTextTarget) async -> PasteCommandResult
}

enum PasteCommandResult: Equatable {
    case consumed
    case notConsumed
    case unverifiable
}

@MainActor
protocol PasteTargetApplication: AnyObject {
    var isActive: Bool { get }
    var isTerminated: Bool { get }

    func requestActivation() -> Bool
}

extension NSRunningApplication: PasteTargetApplication {
    func requestActivation() -> Bool {
        activate(options: [])
    }
}

@MainActor
final class SystemPasteCommandSender: PasteCommandSending {
    typealias AccessCheck = @MainActor () -> Bool
    typealias ApplicationProvider = @MainActor (pid_t) -> (any PasteTargetApplication)?
    typealias TargetFocus = @MainActor (CapturedTextTarget) -> Bool
    typealias EventPoster = @MainActor () -> Bool
    typealias SnapshotReader = @MainActor (CapturedTextTarget) -> AccessibilityTextSnapshot?
    typealias TextReader = @MainActor (CapturedTextTarget) -> String?
    typealias Pause = @MainActor (Duration) async throws -> Void

    private static let vKeyCode: CGKeyCode = 9
    private let hasRequiredAccess: AccessCheck
    private let applicationProvider: ApplicationProvider
    private let focusTarget: TargetFocus
    private let postPasteEvent: EventPoster
    private let readSnapshot: SnapshotReader
    private let readText: TextReader
    private let pause: Pause
    private let activationPollAttempts: Int

    init(
        hasRequiredAccess: @escaping AccessCheck = {
            AXIsProcessTrusted() && CGPreflightPostEventAccess()
        },
        applicationProvider: @escaping ApplicationProvider = {
            NSRunningApplication(processIdentifier: $0)
        },
        focusTarget: @escaping TargetFocus = SystemPasteCommandSender.focus,
        postPasteEvent: @escaping EventPoster = SystemPasteCommandSender.postPaste,
        readSnapshot: @escaping SnapshotReader = AccessibilityTextInserter.snapshot,
        readText: @escaping TextReader = AccessibilityTextInserter.text,
        pause: @escaping Pause = {
            try await Task.sleep(for: $0)
        },
        activationPollAttempts: Int = 20
    ) {
        self.hasRequiredAccess = hasRequiredAccess
        self.applicationProvider = applicationProvider
        self.focusTarget = focusTarget
        self.postPasteEvent = postPasteEvent
        self.readSnapshot = readSnapshot
        self.readText = readText
        self.pause = pause
        self.activationPollAttempts = max(activationPollAttempts, 0)
    }

    func sendPaste(_ text: String, to target: CapturedTextTarget) async -> PasteCommandResult {
        guard hasRequiredAccess(),
              let processIdentifier = target.processIdentifier,
              let application = applicationProvider(processIdentifier),
              !application.isTerminated else {
            return .notConsumed
        }

        guard await activateIfNeeded(application),
              focusTarget(target),
              !application.isTerminated,
              application.isActive else {
            return .notConsumed
        }

        let snapshot = readSnapshot(target)
        guard postPasteEvent() else {
            return .notConsumed
        }

        do {
            try await pause(.milliseconds(250))
        } catch {
            // The event was already posted, so cancellation leaves its
            // consumption unknown. Keeping Kylian's text on the clipboard is
            // safer than restoring stale clipboard contents.
            return .unverifiable
        }

        guard !application.isTerminated else {
            return .unverifiable
        }
        guard let snapshot,
              let expectedValue = snapshot.replacingSelection(with: text),
              let resultingValue = readText(target) else {
            // Some valid paste targets (for example secure or canvas-backed
            // editors) do not expose readable Accessibility text. The paste
            // is still attempted, but without proof of consumption the
            // dictated text must remain available on the clipboard.
            return .unverifiable
        }

        if resultingValue != snapshot.value {
            // Accept an exact replacement as well as target-side
            // normalization. Any observed mutation avoids a duplicate paste.
            return .consumed
        }

        if expectedValue != snapshot.value {
            // The requested replacement would have changed the value, so an
            // unchanged readable value is a definite dropped paste.
            return .notConsumed
        }

        // Replacing a selection with identical text has no observable
        // mutation, so consumption cannot be proven.
        return .unverifiable
    }

    private func activateIfNeeded(_ application: any PasteTargetApplication) async -> Bool {
        guard !application.isTerminated else {
            return false
        }
        guard !application.isActive else {
            return true
        }
        guard application.requestActivation() else {
            return false
        }

        for _ in 0 ..< activationPollAttempts {
            guard !application.isTerminated else {
                return false
            }
            if application.isActive {
                return true
            }

            do {
                try await pause(.milliseconds(25))
            } catch {
                return false
            }
        }

        return !application.isTerminated && application.isActive
    }

    private static func focus(_ target: CapturedTextTarget) -> Bool {
        guard let element = target.accessibilityElement else {
            return true
        }

        let setResult = AXUIElementSetAttributeValue(
            element,
            kAXFocusedAttribute as CFString,
            kCFBooleanTrue
        )
        if setResult == .success {
            return true
        }

        var focusedValue: CFTypeRef?
        let readResult = AXUIElementCopyAttributeValue(
            element,
            kAXFocusedAttribute as CFString,
            &focusedValue
        )
        return readResult == .success && (focusedValue as? Bool) == true
    }

    private static func postPaste() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: vKeyCode,
                  keyDown: true
              ),
              let keyUp = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: vKeyCode,
                  keyDown: false
              ) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}

@MainActor
final class TextInsertionService: TextDelivering {
    private let directInserter: any DirectTextInserting
    private let pasteboard: any PasteboardAccessing
    private let pasteCommand: any PasteCommandSending

    init(
        directInserter: any DirectTextInserting,
        pasteboard: any PasteboardAccessing,
        pasteCommand: any PasteCommandSending
    ) {
        self.directInserter = directInserter
        self.pasteboard = pasteboard
        self.pasteCommand = pasteCommand
    }

    func deliver(_ text: String, to target: CapturedTextTarget) async -> TextDeliveryResult {
        switch directInserter.insert(text, into: target) {
        case .inserted:
            return .inserted
        case .unverifiable:
            _ = pasteboard.writeText(text)
            return .copiedToClipboard
        case .notInserted:
            break
        }

        let previousClipboard = pasteboard.snapshot()
        let kylianChangeCount = pasteboard.writeText(text)
        guard await pasteCommand.sendPaste(text, to: target) == .consumed else {
            return .copiedToClipboard
        }

        pasteboard.restore(previousClipboard, ifUnchangedSince: kylianChangeCount)
        return .inserted
    }
}
