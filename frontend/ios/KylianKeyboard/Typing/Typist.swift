import Foundation
import Observation
import UIKit

/// The text field being typed into.
@MainActor
protocol TypingTarget: AnyObject {
    var textBeforeCursor: String { get }
    var textAfterCursor: String { get }
    var typingTraits: TypingTraits { get }
    func insertText(_ text: String)
    func deleteBackward()
}

/// What the text field asked of the keyboard.
struct TypingTraits: Equatable {
    var capitalization: UITextAutocapitalizationType = .sentences
    var corrects = true
    var smartQuotes = true
    var smartDashes = true
}

/// Turns key presses into text the way Apple's keyboard does: capitals, the double-space full
/// stop, curly quotes, and corrections that delete takes back.
@MainActor
@Observable
final class Typist {
    enum Shift: Equatable {
        case off
        case on
        case locked
    }

    private(set) var page: KeyPage = .letters
    private(set) var shift: Shift = .off

    @ObservationIgnored weak var target: (any TypingTarget)?
    @ObservationIgnored var corrector: WordCorrector?
    @ObservationIgnored var isEnglish = true
    /// Called with a word whose correction the user took back.
    @ObservationIgnored var onRejectedCorrection: ((String) -> Void)?

    private struct Correction {
        let original: String
        let replacement: String
    }

    @ObservationIgnored private var lastCorrection: Correction?
    @ObservationIgnored private var lastSpaceAt: TimeInterval?
    @ObservationIgnored private var lastShiftAt: TimeInterval?
    @ObservationIgnored private var isShiftHeld = false
    @ObservationIgnored private var typedDuringShift = false
    /// Whether anything was typed since leaving the letters, so space can bring them back.
    @ObservationIgnored private var typedOnOtherPage = false

    private static let doubleTap: TimeInterval = 0.35
    private static let doubleSpace: TimeInterval = 1.0
    private static let endsWord: Set<Character> = [".", ",", "?", "!", ":", ";", ")", "\"", "”"]

    // MARK: - Keys

    func type(_ character: String) {
        guard let target else { return }
        lastSpaceAt = nil
        var text = character
        if page == .letters {
            // Not for whole strings such as ".com".
            if shift != .off, text.count == 1 { text = text.uppercased() }
        } else {
            typedOnOtherPage = true
        }
        if let first = text.first, text.count == 1, Self.endsWord.contains(first) {
            correctLastWord()
        } else {
            lastCorrection = nil
        }
        insert(text, into: target)

        if page == .letters {
            typedDuringShift = true
            if shift == .on, !isShiftHeld { shift = .off }
        } else if character == "'" {
            show(.letters)
        }
        if page == .letters, !isShiftHeld { updateShift() }
    }

    func space(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let target else { return }
        if let lastSpaceAt, now - lastSpaceAt < Self.doubleSpace, endsWithWordAndSpace(target.textBeforeCursor) {
            target.deleteBackward()
            target.insertText(". ")
            self.lastSpaceAt = nil
            lastCorrection = nil
        } else {
            correctLastWord()
            target.insertText(" ")
            lastSpaceAt = now
        }
        if typedOnOtherPage { show(.letters) }
        updateShift()
    }

    func newline() {
        correctLastWord()
        target?.insertText("\n")
        lastCorrection = nil
        lastSpaceAt = nil
        if typedOnOtherPage { show(.letters) }
        updateShift()
    }

    func delete() {
        guard let target else { return }
        lastSpaceAt = nil
        if !takeBackCorrection(in: target) { target.deleteBackward() }
        updateShift()
    }

    /// Deletes back to the start of the word, for when delete is held.
    func deleteWord() {
        guard let target else { return }
        lastCorrection = nil
        lastSpaceAt = nil
        let text = target.textBeforeCursor
        let trimmed = text.reversed().drop { $0.isWhitespace }
        let word = trimmed.prefix { !$0.isWhitespace }
        let count = text.count - trimmed.count + word.count
        for _ in 0..<max(1, count) { target.deleteBackward() }
        updateShift()
    }

    /// For text that isn't typed letter by letter, such as emoji.
    func insertVerbatim(_ text: String) {
        lastCorrection = nil
        lastSpaceAt = nil
        target?.insertText(text)
        updateShift()
    }

    // MARK: - Shift and pages

    func shiftDown(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        isShiftHeld = true
        typedDuringShift = false
        if let lastShiftAt, now - lastShiftAt < Self.doubleTap {
            shift = .locked
            self.lastShiftAt = nil
            return
        }
        lastShiftAt = now
        shift = shift == .off ? .on : .off
    }

    func shiftUp() {
        isShiftHeld = false
        if typedDuringShift, shift == .on { shift = .off }
    }

    func show(_ page: KeyPage) {
        self.page = page
        typedOnOtherPage = false
        lastShiftAt = nil
        if page == .letters { updateShift() }
    }

    /// The cursor moved or the text changed without this keyboard typing.
    func textChanged() {
        guard !isShiftHeld else { return }
        updateShift()
    }

    /// A different text field, or the keyboard was opened again.
    func startOver(on page: KeyPage = .letters) {
        lastCorrection = nil
        lastSpaceAt = nil
        isShiftHeld = false
        if shift == .locked { shift = .off }
        show(page)
    }

    private func updateShift() {
        guard shift != .locked, let target else { return }
        // Shift that was just pressed wins, until it is used.
        if let lastShiftAt, !typedDuringShift, ProcessInfo.processInfo.systemUptime - lastShiftAt < Self.doubleTap {
            return
        }
        let text = target.textBeforeCursor
        let capital = switch target.typingTraits.capitalization {
        case .none: false
        case .allCharacters: true
        case .words: text.last?.isWhitespace ?? true
        default: Self.startsSentence(after: text)
        }
        shift = capital ? .on : .off
    }

    static func startsSentence(after text: String) -> Bool {
        guard let last = text.last else { return true }
        if last.isNewline { return true }
        guard last.isWhitespace else { return false }
        let closing: Set<Character> = ["\"", "”", "'", "’", ")"]
        guard let end = text.reversed().drop(while: { $0 == " " }).drop(while: closing.contains).first else { return true }
        return end == "." || end == "?" || end == "!" || end.isNewline
    }

    // MARK: - Corrections

    private func correctLastWord() {
        lastCorrection = nil
        guard let target, target.typingTraits.corrects, let corrector else { return }
        // In the middle of a word there is nothing finished to correct.
        if let next = target.textAfterCursor.first, next.isLetter || next.isNumber { return }
        let text = target.textBeforeCursor
        let word = String(text.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
        guard !word.isEmpty else { return }
        let before = text.dropLast(word.count)
        // Part of an address, a handle or a file name.
        if let previous = before.last, !previous.isWhitespace, !"([\"“‘—–".contains(previous) { return }
        let replacement = corrector.correction(
            for: word,
            startsSentence: Self.startsSentence(after: String(before)),
            isEnglish: isEnglish
        )
        guard let replacement else { return }
        for _ in 0..<word.count { target.deleteBackward() }
        target.insertText(replacement)
        lastCorrection = Correction(original: word, replacement: replacement)
    }

    /// Delete right after a correction brings the typed word back, and stops correcting it.
    private func takeBackCorrection(in target: any TypingTarget) -> Bool {
        guard let correction = lastCorrection else { return false }
        lastCorrection = nil
        let text = target.textBeforeCursor
        guard let separator = text.last, text.dropLast().hasSuffix(correction.replacement) else { return false }
        for _ in 0..<(correction.replacement.count + 1) { target.deleteBackward() }
        target.insertText(correction.original + String(separator))
        corrector?.knownWords.insert(correction.original.lowercased())
        onRejectedCorrection?(correction.original)
        return true
    }

    // MARK: - Punctuation

    private func insert(_ text: String, into target: any TypingTarget) {
        let traits = target.typingTraits
        let before = target.textBeforeCursor
        let opensQuote = before.last.map { $0.isWhitespace || "([{“‘—".contains($0) } ?? true
        switch text {
        case "\"" where traits.smartQuotes:
            target.insertText(opensQuote ? "“" : "”")
        case "'" where traits.smartQuotes:
            target.insertText(opensQuote ? "‘" : "’")
        case "-" where traits.smartDashes && before.hasSuffix("-") && !before.hasSuffix("--"):
            target.deleteBackward()
            target.insertText("—")
        default:
            target.insertText(text)
        }
    }

    private func endsWithWordAndSpace(_ text: String) -> Bool {
        guard text.last == " ", let previous = text.dropLast().last else { return false }
        return previous.isLetter || previous.isNumber || ")\"”’'".contains(previous)
    }
}
