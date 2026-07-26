import Testing
@testable import Kylian

@Suite("Shortcut domain")
struct ShortcutDomainTests {
    @Test
    func testDefaultShortcutIsControlOptionSpace() {
        let shortcut = KeyboardShortcut.standardDictationDefault

        #expect(shortcut.keyCode == KeyboardShortcut.spaceKeyCode)
        #expect(shortcut.modifiers == [.control, .option])
        #expect(shortcut.displayString == "⌃⌥Space")
        #expect(
            KeyboardShortcut(keyCode: 40, modifiers: [.command]).displayString
                == "⌘K"
        )
    }

    @Test
    func testEscapeIsReservedEvenWithModifiers() {
        let candidate = KeyboardShortcut(
            keyCode: KeyboardShortcut.escapeKeyCode,
            modifiers: [.control, .option]
        )

        #expect(throws: ShortcutValidationError.reservedEscape) {
            try KylianShortcutValidator().validate(
                candidate,
                for: .standardDictation,
                assignments: []
            )
        }
    }

    @Test
    func testStandardDictationRequiresAtLeastOneModifier() {
        let candidate = KeyboardShortcut(keyCode: 40, modifiers: [])

        #expect(throws: ShortcutValidationError.modifierRequired) {
            try KylianShortcutValidator().validate(
                candidate,
                for: .standardDictation,
                assignments: []
            )
        }
    }

    @Test
    func testShortcutConflictNamesTheOtherKylianAction() {
        let candidate = KeyboardShortcut(keyCode: 40, modifiers: [.command, .shift])
        let assignments = [
            KylianShortcutAssignment(
                action: .cancelRecording,
                shortcut: candidate
            )
        ]

        #expect(throws: ShortcutValidationError.conflict(action: .cancelRecording)) {
            try KylianShortcutValidator().validate(
                candidate,
                for: .standardDictation,
                assignments: assignments
            )
        }
    }

    @Test
    func testEventGateSuppressesRepeatsAndCancelsOnce() {
        var gate = ShortcutEventGate()

        #expect(gate.receive(.keyDown) == .pressed)
        #expect(gate.receive(.keyDown) == nil)
        #expect(gate.cancel() == .cancelled)
        #expect(gate.cancel() == nil)
        #expect(gate.receive(.keyUp) == nil)

        #expect(gate.receive(.keyDown) == .pressed)
        #expect(gate.receive(.keyUp) == .released)
        #expect(gate.receive(.keyUp) == nil)
    }

    @Test
    func testCancellationStatesCoverEverySubsetOfTheHeldModifiers() {
        let states = KeyboardShortcut.standardDictationDefault.modifiers
            .cancellationModifierStates

        // While Control+Option+Space is held, Escape arrives with Control and
        // Option still held — a bare-Escape registration never matches.
        #expect(states.first == [.control, .option])
        #expect(states.last == [])
        #expect(states.count == 4)
        #expect(Set(states) == [
            [.control, .option],
            [.control],
            [.option],
            []
        ])
    }

    @Test
    func testCancellationStatesStayWithinTheHeldModifiers() {
        let states = KeyboardShortcutModifiers([.control, .option, .shift, .command])
            .cancellationModifierStates

        #expect(states.count == 16)
        #expect(Set(states).count == 16)
        #expect(states.allSatisfy { $0.isSubset(of: [.control, .option, .shift, .command]) })

        let single = KeyboardShortcutModifiers.command.cancellationModifierStates
        #expect(single == [[.command], []])

        let none = KeyboardShortcutModifiers().cancellationModifierStates
        #expect(none == [[]])
    }
}
