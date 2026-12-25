import Foundation

/// Something dictation got wrong, and what the user changed it to.
struct DictationFix: Equatable {
    let heard: String
    let meant: String
    /// False when `heard` is an ordinary word that has to keep working. Knowing `meant` still
    /// helps, because Parakeet can listen for it.
    let replaces: Bool

    /// What the dictionary should look for.
    var spoken: String { replaces ? heard : meant }
    /// Remembers that the user didn't want it.
    var key: String { "\(heard) → \(meant)" }
}

/// The fixes that Kylian still has to ask about. It asks about one at a time.
struct DictationFixQueue: Equatable {
    private(set) var waiting: [DictationFix] = []
    /// Fixes to this dictation that were already answered or ignored, so they don't come back.
    private var done: Set<String> = []

    var current: DictationFix? { waiting.first }

    /// Adds what is new. The one on screen stays there, unless the user changed that same word
    /// again. iOS leaves out text that is far from the cursor, so a fix missing here still counts.
    /// - Returns: whether anything changed.
    mutating func add(_ fixes: [DictationFix]) -> Bool {
        let before = waiting
        for fix in fixes where !done.contains(fix.key) {
            if let index = waiting.firstIndex(where: { $0.heard == fix.heard }) {
                waiting[index] = fix
            } else {
                waiting.append(fix)
            }
        }
        return waiting != before
    }

    /// Takes away the current one, once the user has answered.
    mutating func next() -> DictationFix? {
        guard let fix = waiting.first else { return nil }
        done.insert(fix.key)
        waiting.removeFirst()
        return fix
    }

    /// Whoever ignores one is busy with something else, so stop asking about the rest too.
    mutating func ignoreAll() {
        done.formUnion(waiting.map(\.key))
        waiting = []
    }

    /// A new dictation may get the same words wrong again.
    mutating func startOver() { done = [] }
}

/// Compares dictated text with what became of it. It only looks for words that were misheard:
/// most edits are a change of mind, and learning from those would ruin later dictations.
@MainActor
struct DictationFixFinder {
    let speller: any Speller

    private static let maxWords = 3
    /// Below this, the user meant something else.
    private static let leastLikeness = 0.5
    /// Comparing takes longer with every word, and fixes are made near the cursor.
    private static let maxCompared = 250

    /// - Parameters:
    ///   - before: the text that was already in front of the dictation.
    ///   - now: the text around the cursor. iOS may leave out the parts that are far away.
    /// - Returns: every fix, in the order of the text.
    func find(dictated: String, before: String, now: String) -> [DictationFix] {
        let lead = Self.words(before).suffix(3)
        let old = Array((lead + Self.words(dictated)).suffix(Self.maxCompared))
        let new = Array(Self.words(now).suffix(Self.maxCompared * 2))
        var fixes: [DictationFix] = []
        for fix in Self.changes(from: old, to: new).flatMap({ self.fixes(heard: $0, options: $1) }) {
            // The dictionary has room for one meaning of what was heard, so the last one counts.
            fixes.removeAll { $0.heard == fix.heard }
            fixes.append(fix)
        }
        return fixes
    }

    // MARK: - What changed

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
    }

    /// Every short run of words that was replaced by another, with the runs it may have been
    /// replaced by.
    private static func changes(from old: [String], to new: [String]) -> [(heard: [String], options: [[String]])] {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        // The longest common subsequence. Cells count matches from there to the end.
        var lengths = [[Int32]](repeating: [Int32](repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in old.indices.reversed() {
            for j in new.indices.reversed() {
                lengths[i][j] = old[i] == new[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }

        var changes: [(heard: [String], options: [[String]])] = []
        var i = 0, j = 0
        var removed = 0, added = 0
        // Text that iOS left out looks as if it was replaced, unless a word before it stayed.
        var hasAnchor = false
        func close(atEnd: Bool) {
            defer { (removed, added) = (0, 0) }
            guard (1...maxWords).contains(removed), added > 0, hasAnchor || i == removed && j == added else { return }
            let heard = Array(old[i - removed..<i]), run = Array(new[j - added..<j])
            if added <= maxWords, !atEnd {
                changes.append((heard, [run]))
            } else if atEnd {
                // Whatever the user typed after it is part of this run too.
                changes.append((heard, (1...min(maxWords, added)).map { Array(run.prefix($0)) }))
            }
        }
        while i < old.count, j < new.count {
            if old[i] == new[j] {
                close(atEnd: false)
                hasAnchor = true
                (i, j) = (i + 1, j + 1)
            } else if lengths[i + 1][j] >= lengths[i][j + 1] {
                (i, removed) = (i + 1, removed + 1)
            } else {
                (j, added) = (j + 1, added + 1)
            }
        }
        (removed, i) = (removed + old.count - i, old.count)
        (added, j) = (added + new.count - j, new.count)
        close(atEnd: true)
        return changes
    }

    // MARK: - Whether it is worth learning

    private func fixes(heard: [String], options: [[String]]) -> [DictationFix] {
        let best = options
            .map { ($0, Self.likeness(heard.joined(), $0.joined())) }
            .filter { $0.1 >= Self.leastLikeness }
            .max { $0.1 < $1.1 }
        guard let meant = best?.0 else { return [] }
        return separate(heard: heard, meant: meant) ?? fix(heard: heard, meant: meant).map { [$0] } ?? []
    }

    /// Neighboring words that were each misheard are worth more apart, because they also turn up
    /// without each other. Nil when any part means nothing by itself, as in "whisper flow".
    private func separate(heard: [String], meant: [String]) -> [DictationFix]? {
        for i in heard.indices.dropFirst() {
            for j in meant.indices.dropFirst() {
                let first = (heard: Array(heard[..<i]), meant: Array(meant[..<j]))
                let rest = (heard: Array(heard[i...]), meant: Array(meant[j...]))
                guard let fix = standalone(first.heard, first.meant),
                      let others = separate(heard: rest.heard, meant: rest.meant)
                        ?? standalone(rest.heard, rest.meant).map({ [$0] }) else { continue }
                return [fix] + others
            }
        }
        return nil
    }

    private func standalone(_ heard: [String], _ meant: [String]) -> DictationFix? {
        guard Self.likeness(heard.joined(), meant.joined()) >= Self.leastLikeness,
              let fix = fix(heard: heard, meant: meant), fix.replaces else { return nil }
        return fix
    }

    private func fix(heard: [String], meant: [String]) -> DictationFix? {
        let text = meant.joined(separator: " ")
        guard text.count(where: \.isLetter) >= 3, !(heard + meant).contains(where: { $0.contains(where: \.isNumber) }),
              // Two ordinary words that sound alike, such as "their" and "there", both have to stay.
              !meant.allSatisfy(isOrdinary) else { return nil }
        let isSameWord = heard.joined(separator: " ").lowercased() == text.lowercased()
        // On its own, "Will" could just be the start of a sentence.
        if isSameWord, heard.allSatisfy(isOrdinary) { return nil }
        let replaces = heard.count > 1 || isSameWord || !isOrdinary(heard[0])
        return DictationFix(heard: heard.joined(separator: " ").lowercased(), meant: text, replaces: replaces)
    }

    private func isOrdinary(_ word: String) -> Bool { speller.knows(word.lowercased()) }

    /// From 0 for nothing in common to 1 for the same letters, ignoring case and accents.
    static func likeness(_ first: String, _ second: String) -> Double {
        func letters(_ text: String) -> [Character] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let a = letters(first), b = letters(second)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = Array(0...b.count)
        for (i, character) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let cost = character == b[j] ? diagonal : min(diagonal, row[j], row[j + 1]) + 1
                (diagonal, row[j + 1]) = (row[j + 1], cost)
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }
}
