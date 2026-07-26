import Foundation
import Testing
@testable import Kylian

@MainActor
@Suite
struct TextInsertionTests {
    @Test
    func accessibilityInsertionRequiresVerifiedTargetValueChange() {
        var currentValue = "before after"
        let inserter = AccessibilityTextInserter(
            hasRequiredAccess: { true },
            readSnapshot: { _ in
                AccessibilityTextSnapshot(
                    value: currentValue,
                    selectedRange: NSRange(location: 7, length: 5)
                )
            },
            readText: { _ in currentValue },
            setSelectedText: { text, _ in
                currentValue = "before \(text)"
                return true
            }
        )

        let result = inserter.insert("Kylian", into: CapturedTextTarget())

        #expect(result == .inserted)
        #expect(currentValue == "before Kylian")
    }

    @Test
    func accessibilityInsertionRejectsSilentEditorNoOp() {
        let currentValue = "before"
        let inserter = AccessibilityTextInserter(
            hasRequiredAccess: { true },
            readSnapshot: { _ in
                AccessibilityTextSnapshot(
                    value: currentValue,
                    selectedRange: NSRange(location: 6, length: 0)
                )
            },
            readText: { _ in currentValue },
            setSelectedText: { _, _ in true }
        )

        let result = inserter.insert(" after", into: CapturedTextTarget())

        #expect(result == .notInserted)
    }

    @Test
    func accessibilityInsertionAcceptsTargetNormalizedMutation() {
        var currentValue = "before"
        let inserter = AccessibilityTextInserter(
            hasRequiredAccess: { true },
            readSnapshot: { _ in
                AccessibilityTextSnapshot(
                    value: currentValue,
                    selectedRange: NSRange(location: 6, length: 0)
                )
            },
            readText: { _ in currentValue },
            setSelectedText: { _, _ in
                currentValue = "before after\n"
                return true
            }
        )

        let result = inserter.insert(" after", into: CapturedTextTarget())

        #expect(result == .inserted)
    }

    @Test
    func silentAccessibilityNoOpFallsBackToPaste() async {
        let currentValue = "before"
        let direct = AccessibilityTextInserter(
            hasRequiredAccess: { true },
            readSnapshot: { _ in
                AccessibilityTextSnapshot(
                    value: currentValue,
                    selectedRange: NSRange(location: 6, length: 0)
                )
            },
            readText: { _ in currentValue },
            setSelectedText: { _, _ in true }
        )
        let pasteboard = FakePasteboard()
        let pasteCommand = FakePasteCommand(result: .consumed)
        let service = TextInsertionService(
            directInserter: direct,
            pasteboard: pasteboard,
            pasteCommand: pasteCommand
        )

        let result = await service.deliver(" after", to: CapturedTextTarget())

        #expect(result == .inserted)
        #expect(pasteboard.writtenText == " after")
        #expect(pasteCommand.calls == 1)
    }

    @Test
    func accessibilityInsertionDoesNotWriteWhenVerificationStateIsUnavailable() {
        var setterCalls = 0
        let inserter = AccessibilityTextInserter(
            hasRequiredAccess: { true },
            readSnapshot: { _ in nil },
            readText: { _ in "unused" },
            setSelectedText: { _, _ in
                setterCalls += 1
                return true
            }
        )

        let result = inserter.insert("hello", into: CapturedTextTarget())

        #expect(result == .notInserted)
        #expect(setterCalls == 0)
    }

    @Test
    func acceptedAccessibilityWriteWithUnreadableResultIsUnverifiable() {
        var setterCalls = 0
        let inserter = AccessibilityTextInserter(
            hasRequiredAccess: { true },
            readSnapshot: { _ in
                AccessibilityTextSnapshot(
                    value: "before",
                    selectedRange: NSRange(location: 6, length: 0)
                )
            },
            readText: { _ in nil },
            setSelectedText: { _, _ in
                setterCalls += 1
                return true
            }
        )

        let result = inserter.insert(" after", into: CapturedTextTarget())

        #expect(result == .unverifiable)
        #expect(setterCalls == 1)
    }

    @Test
    func accessibilityReplacementUsesUTF16SelectionOffsets() {
        let snapshot = AccessibilityTextSnapshot(
            value: "a🙂c",
            selectedRange: NSRange(location: 1, length: 2)
        )

        #expect(snapshot.replacingSelection(with: "b") == "abc")
    }

    @Test
    func directInsertionDoesNotTouchPasteboard() async {
        let direct = FakeDirectInserter(result: .inserted)
        let pasteboard = FakePasteboard()
        let pasteCommand = FakePasteCommand(result: .consumed)
        let service = TextInsertionService(
            directInserter: direct,
            pasteboard: pasteboard,
            pasteCommand: pasteCommand
        )

        let result = await service.deliver("hello", to: CapturedTextTarget())

        #expect(result == .inserted)
        #expect(direct.insertions == ["hello"])
        #expect(pasteboard.writtenText == nil)
        #expect(pasteCommand.calls == 0)
    }

    @Test
    func pasteInsertionRestoresAllPriorRepresentations() async {
        let snapshot = PasteboardSnapshot(
            items: [
                PasteboardItemSnapshot(
                    representations: [
                        .init(type: "public.utf8-plain-text", data: Data("before".utf8)),
                        .init(type: "public.html", data: Data("<b>before</b>".utf8))
                    ]
                )
            ]
        )
        let direct = FakeDirectInserter(result: .notInserted)
        let pasteboard = FakePasteboard(snapshot: snapshot)
        let pasteCommand = FakePasteCommand(result: .consumed)
        let service = TextInsertionService(
            directInserter: direct,
            pasteboard: pasteboard,
            pasteCommand: pasteCommand
        )

        let result = await service.deliver("hello", to: CapturedTextTarget())

        #expect(result == .inserted)
        #expect(pasteboard.writtenText == "hello")
        #expect(pasteboard.restoredSnapshot == snapshot)
        #expect(pasteboard.restoredChangeCount == pasteboard.kylianChangeCount)
        #expect(pasteCommand.pastedTexts == ["hello"])
    }

    @Test
    func definitelyDroppedPasteLeavesOutputOnClipboard() async {
        let direct = FakeDirectInserter(result: .notInserted)
        let pasteboard = FakePasteboard()
        let pasteCommand = FakePasteCommand(result: .notConsumed)
        let service = TextInsertionService(
            directInserter: direct,
            pasteboard: pasteboard,
            pasteCommand: pasteCommand
        )

        let result = await service.deliver("recoverable output", to: CapturedTextTarget())

        #expect(result == .copiedToClipboard)
        #expect(pasteboard.writtenText == "recoverable output")
        #expect(pasteboard.restoredSnapshot == nil)
    }

    @Test
    func unverifiablePasteLeavesOutputOnClipboard() async {
        let direct = FakeDirectInserter(result: .notInserted)
        let pasteboard = FakePasteboard()
        let pasteCommand = FakePasteCommand(result: .unverifiable)
        let service = TextInsertionService(
            directInserter: direct,
            pasteboard: pasteboard,
            pasteCommand: pasteCommand
        )

        let result = await service.deliver("recoverable output", to: CapturedTextTarget())

        #expect(result == .copiedToClipboard)
        #expect(pasteboard.writtenText == "recoverable output")
        #expect(pasteboard.restoredSnapshot == nil)
    }

    @Test
    func unverifiableDirectWriteNeverRetriesWithPaste() async {
        let direct = FakeDirectInserter(result: .unverifiable)
        let pasteboard = FakePasteboard()
        let pasteCommand = FakePasteCommand(result: .consumed)
        let service = TextInsertionService(
            directInserter: direct,
            pasteboard: pasteboard,
            pasteCommand: pasteCommand
        )

        let result = await service.deliver(
            "recoverable output",
            to: CapturedTextTarget()
        )

        #expect(result == .copiedToClipboard)
        #expect(pasteboard.writtenText == "recoverable output")
        #expect(pasteboard.restoredSnapshot == nil)
        #expect(pasteCommand.calls == 0)
    }

    @Test
    func pasteSenderVerifiesConsumedPasteUsingUTF16SelectionOffsets() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        let sender = makeSystemPasteCommandSender(
            application: application,
            readSnapshot: { _ in
                AccessibilityTextSnapshot(
                    value: "a🙂c",
                    selectedRange: NSRange(location: 1, length: 2)
                )
            },
            readText: { _ in "abc" }
        )

        let result = await sender.sendPaste(
            "b",
            to: CapturedTextTarget(processIdentifier: 21)
        )

        #expect(result == .consumed)
    }

    @Test
    func pasteSenderReportsDefiniteDroppedPaste() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        let sender = makeSystemPasteCommandSender(
            application: application,
            readText: { _ in "before" }
        )

        let result = await sender.sendPaste(
            " after",
            to: CapturedTextTarget(processIdentifier: 22)
        )

        #expect(result == .notConsumed)
    }

    @Test
    func pasteSenderReportsUnverifiableWhenTargetTextIsUnreadable() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        let sender = makeSystemPasteCommandSender(
            application: application,
            readSnapshot: { _ in nil },
            readText: { _ in nil }
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 23)
        )

        #expect(result == .unverifiable)
    }

    @Test
    func pasteSenderReportsUnverifiableWhenTargetTerminatesAfterPosting() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        let sender = makeSystemPasteCommandSender(
            application: application,
            pause: { _ in
                application.isTerminated = true
            }
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 24)
        )

        #expect(result == .unverifiable)
    }

    @Test
    func pasteSenderDoesNotReactivateAnAlreadyActiveTarget() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        var postCalls = 0
        let sender = makeSystemPasteCommandSender(
            application: application,
            postPasteEvent: {
                postCalls += 1
                return true
            }
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 42)
        )

        #expect(result == .consumed)
        #expect(application.activationCalls == 0)
        #expect(postCalls == 1)
    }

    @Test
    func pasteSenderWaitsForTargetActivationBeforePosting() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 3)
        var pauseCalls = 0
        var postCalls = 0
        let sender = makeSystemPasteCommandSender(
            application: application,
            postPasteEvent: {
                postCalls += 1
                return true
            },
            pause: { _ in
                pauseCalls += 1
            }
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 84)
        )

        #expect(result == .consumed)
        #expect(application.activationCalls == 1)
        #expect(postCalls == 1)
        #expect(pauseCalls == 2)
    }

    @Test
    func pasteSenderFailsWhenTargetNeverBecomesActive() async {
        let application = FakePasteTargetApplication(activeAfterCheck: nil)
        var postCalls = 0
        let sender = makeSystemPasteCommandSender(
            application: application,
            postPasteEvent: {
                postCalls += 1
                return true
            },
            activationPollAttempts: 2
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 126)
        )

        #expect(result == .notConsumed)
        #expect(application.activationCalls == 1)
        #expect(postCalls == 0)
    }

    @Test
    func pasteSenderFailsWhenTargetCannotBeFocused() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        var postCalls = 0
        let sender = makeSystemPasteCommandSender(
            application: application,
            focusTarget: { _ in false },
            postPasteEvent: {
                postCalls += 1
                return true
            }
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 168)
        )

        #expect(result == .notConsumed)
        #expect(postCalls == 0)
    }

    @Test
    func pasteSenderFailsWhenEventCannotBePosted() async {
        let application = FakePasteTargetApplication(activeAfterCheck: 1)
        var pauseCalls = 0
        let sender = makeSystemPasteCommandSender(
            application: application,
            postPasteEvent: { false },
            pause: { _ in
                pauseCalls += 1
            }
        )

        let result = await sender.sendPaste(
            "hello",
            to: CapturedTextTarget(processIdentifier: 210)
        )

        #expect(result == .notConsumed)
        #expect(pauseCalls == 0)
    }

    private func makeSystemPasteCommandSender(
        application: FakePasteTargetApplication,
        focusTarget: @escaping SystemPasteCommandSender.TargetFocus = { _ in true },
        postPasteEvent: @escaping SystemPasteCommandSender.EventPoster = { true },
        readSnapshot: @escaping SystemPasteCommandSender.SnapshotReader = { _ in
            AccessibilityTextSnapshot(
                value: "before",
                selectedRange: NSRange(location: 6, length: 0)
            )
        },
        readText: @escaping SystemPasteCommandSender.TextReader = { _ in "beforehello" },
        pause: @escaping SystemPasteCommandSender.Pause = { _ in },
        activationPollAttempts: Int = 20
    ) -> SystemPasteCommandSender {
        SystemPasteCommandSender(
            hasRequiredAccess: { true },
            applicationProvider: { _ in application },
            focusTarget: focusTarget,
            postPasteEvent: postPasteEvent,
            readSnapshot: readSnapshot,
            readText: readText,
            pause: pause,
            activationPollAttempts: activationPollAttempts
        )
    }
}

@MainActor
private final class FakeDirectInserter: DirectTextInserting {
    let result: DirectTextInsertionResult
    private(set) var insertions: [String] = []

    init(result: DirectTextInsertionResult) {
        self.result = result
    }

    func insert(
        _ text: String,
        into target: CapturedTextTarget
    ) -> DirectTextInsertionResult {
        insertions.append(text)
        return result
    }
}

@MainActor
private final class FakePasteboard: PasteboardAccessing {
    let initialSnapshot: PasteboardSnapshot
    let kylianChangeCount = 42
    private(set) var writtenText: String?
    private(set) var restoredSnapshot: PasteboardSnapshot?
    private(set) var restoredChangeCount: Int?

    init(snapshot: PasteboardSnapshot = PasteboardSnapshot(items: [])) {
        initialSnapshot = snapshot
    }

    func snapshot() -> PasteboardSnapshot {
        initialSnapshot
    }

    func writeText(_ text: String) -> Int {
        writtenText = text
        return kylianChangeCount
    }

    func restore(_ snapshot: PasteboardSnapshot, ifUnchangedSince changeCount: Int) {
        restoredSnapshot = snapshot
        restoredChangeCount = changeCount
    }
}

@MainActor
private final class FakePasteCommand: PasteCommandSending {
    let result: PasteCommandResult
    private(set) var calls = 0
    private(set) var pastedTexts: [String] = []

    init(result: PasteCommandResult) {
        self.result = result
    }

    func sendPaste(_ text: String, to target: CapturedTextTarget) async -> PasteCommandResult {
        calls += 1
        pastedTexts.append(text)
        return result
    }
}

@MainActor
private final class FakePasteTargetApplication: PasteTargetApplication {
    private let activeAfterCheck: Int?
    private let activationResult: Bool
    private var activeChecks = 0

    var isTerminated = false
    private(set) var activationCalls = 0

    var isActive: Bool {
        activeChecks += 1
        guard let activeAfterCheck else {
            return false
        }
        return activeChecks >= activeAfterCheck
    }

    init(activeAfterCheck: Int?, activationResult: Bool = true) {
        self.activeAfterCheck = activeAfterCheck
        self.activationResult = activationResult
    }

    func requestActivation() -> Bool {
        activationCalls += 1
        return activationResult
    }
}
