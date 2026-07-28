import Foundation

struct KeyboardShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt8

    static let control = Self(rawValue: 1 << 0)
    static let option = Self(rawValue: 1 << 1)
    static let shift = Self(rawValue: 1 << 2)
    static let command = Self(rawValue: 1 << 3)
}

extension KeyboardShortcutModifiers {
    /// The modifier states a cancellation key press can carry while a shortcut
    /// with these modifiers is held. macOS matches global hotkeys against the
    /// exact held modifier state, and the user may release some of the
    /// shortcut's modifiers before pressing Escape, so cancellation must be
    /// registered for every subset. Ordered most-held first.
    var cancellationModifierStates: [KeyboardShortcutModifiers] {
        let held: [KeyboardShortcutModifiers] = [.control, .option, .shift, .command]
            .filter { contains($0) }

        var states: [KeyboardShortcutModifiers] = []
        for mask in 0 ..< (1 << held.count) {
            var state: KeyboardShortcutModifiers = []
            for (index, member) in held.enumerated() where mask & (1 << index) != 0 {
                state.insert(member)
            }
            states.append(state)
        }

        return states.sorted { lhs, rhs in
            let lhsBitCount = lhs.rawValue.nonzeroBitCount
            let rhsBitCount = rhs.rawValue.nonzeroBitCount
            if lhsBitCount != rhsBitCount {
                return lhsBitCount > rhsBitCount
            }
            return lhs.rawValue > rhs.rawValue
        }
    }
}

struct KeyboardShortcut: Codable, Equatable, Hashable, Sendable {
    static let spaceKeyCode: UInt32 = 49
    static let escapeKeyCode: UInt32 = 53

    static let standardDictationDefault = Self(
        keyCode: spaceKeyCode,
        modifiers: [.control, .option]
    )

    static let aiComposeDefault = Self(
        keyCode: spaceKeyCode,
        modifiers: [.control, .option, .command]
    )

    static let escape = Self(keyCode: escapeKeyCode, modifiers: [])

    let keyCode: UInt32
    let modifiers: KeyboardShortcutModifiers

    var displayString: String {
        let modifierSymbols = [
            modifiers.contains(.control) ? "⌃" : nil,
            modifiers.contains(.option) ? "⌥" : nil,
            modifiers.contains(.shift) ? "⇧" : nil,
            modifiers.contains(.command) ? "⌘" : nil
        ]
        .compactMap { $0 }
        .joined()

        return modifierSymbols + keyDisplayName
    }

    private var keyDisplayName: String {
        if let commonKeyName = Self.commonKeyNames[keyCode] {
            return commonKeyName
        }
        return "Key \(keyCode)"
    }

    private static let commonKeyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G",
        6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q",
        13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
        24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        48: "Tab", spaceKeyCode: "Space", 50: "`", 51: "Delete",
        escapeKeyCode: "Escape", 115: "Home", 116: "Page Up",
        117: "Forward Delete", 119: "End", 121: "Page Down",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
        97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 123: "←", 124: "→", 125: "↓",
        126: "↑"
    ]
}

enum KylianShortcutAction: String, Codable, CaseIterable, Hashable, Sendable {
    case standardDictation
    case aiCompose
    case cancelRecording

    var displayName: String {
        switch self {
        case .standardDictation:
            "Standard Dictation"
        case .aiCompose:
            "AI Compose"
        case .cancelRecording:
            "Cancel Recording"
        }
    }

    /// Actions with a user-configurable global hotkey. Cancellation stays
    /// bound to Escape and is managed internally by the shortcut service.
    var isUserConfigurable: Bool {
        switch self {
        case .standardDictation, .aiCompose:
            true
        case .cancelRecording:
            false
        }
    }
}

struct KylianShortcutAssignment: Equatable, Hashable, Sendable {
    let action: KylianShortcutAction
    let shortcut: KeyboardShortcut
}

protocol KylianShortcutAssignmentsProviding: Sendable {
    func assignments() -> [KylianShortcutAssignment]
}

struct CancellationShortcutAssignments: KylianShortcutAssignmentsProviding {
    func assignments() -> [KylianShortcutAssignment] {
        [
            KylianShortcutAssignment(
                action: .cancelRecording,
                shortcut: .escape
            )
        ]
    }
}

struct FixedKylianShortcutAssignments: KylianShortcutAssignmentsProviding {
    let values: [KylianShortcutAssignment]

    func assignments() -> [KylianShortcutAssignment] {
        values
    }
}

struct KylianShortcutValidator: Sendable {
    func validate(
        _ candidate: KeyboardShortcut,
        for action: KylianShortcutAction,
        assignments: [KylianShortcutAssignment]
    ) throws {
        if action != .cancelRecording, candidate.keyCode == KeyboardShortcut.escapeKeyCode {
            throw ShortcutValidationError.reservedEscape
        }

        if action.isUserConfigurable, candidate.modifiers.isEmpty {
            throw ShortcutValidationError.modifierRequired
        }

        if let conflict = assignments.first(where: {
            $0.action != action && $0.shortcut == candidate
        }) {
            throw ShortcutValidationError.conflict(action: conflict.action)
        }
    }
}

enum ShortcutValidationError: LocalizedError, Equatable, Sendable {
    case modifierRequired
    case reservedEscape
    case conflict(action: KylianShortcutAction)

    var errorDescription: String? {
        switch self {
        case .modifierRequired:
            "Include Control, Option, Shift, or Command in the shortcut."
        case .reservedEscape:
            "Escape is reserved for cancelling a recording. Choose a different shortcut."
        case .conflict(let action):
            "That shortcut is already assigned to \(action.displayName). Choose a different shortcut."
        }
    }
}
