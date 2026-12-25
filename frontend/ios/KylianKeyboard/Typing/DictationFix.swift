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

/// Compares dictated text with what became of it. It only looks for words that were misheard:
/// most edits are a change of mind, and learning from those would ruin later dictations.
@MainActor
struct DictationFixFinder {
    let speller: any Speller

    private static let maxWords = 3
    /// Comparing takes longer with every word, and fixes are made near the cursor.
    private static let maxCompared = 250

    /// - Parameters:
    ///   - before: the text that was already in front of the dictation.
    ///   - now: the text around the cursor. iOS may leave out the parts that are far away.
    func find(dictated: String, before: String, now: String) -> DictationFix? {
        let lead = Self.words(before).suffix(3)
        let old = Array((lead + Self.words(dictated)).suffix(Self.maxCompared))
        let new = Array(Self.words(now).suffix(Self.maxCompared * 2))
        // The latest one is most likely the one the user just made.
        return Self.changes(from: old, to: new).reversed().lazy.compactMap { fix(heard: $0, options: $1) }.first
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

    private func fix(heard: [String], options: [[String]]) -> DictationFix? {
        options
            .map { ($0, Self.likeness(heard.joined(), $0.joined())) }
            .filter { $0.1 >= 0.5 }
            .max { $0.1 < $1.1 }
            .flatMap { fix(heard: heard, meant: $0.0) }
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
