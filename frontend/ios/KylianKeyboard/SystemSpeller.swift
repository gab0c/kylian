import UIKit

/// The spelling dictionaries that come with iOS, for the languages the phone is set to.
@MainActor
final class SystemSpeller: Speller {
    private let checker = UITextChecker()
    /// The one to take suggestions from.
    private let primary: String?
    private let accepted: [String]

    init(preferred: [String] = Locale.preferredLanguages) {
        let available = UITextChecker.availableLanguages
        var languages: [String] = []
        for language in preferred {
            let wanted = language.replacingOccurrences(of: "-", with: "_")
            let base = String(wanted.prefix(2))
            let match = available.first { $0 == wanted }
                ?? available.first { $0 == base }
                ?? available.first { $0.hasPrefix(base + "_") }
            if let match, !languages.contains(match) { languages.append(match) }
        }
        primary = languages.first
        // "Color" is not a mistake in Canada, nor "colour" in the United States.
        let isEnglish = languages.contains { $0.hasPrefix("en") }
        accepted = languages + (isEnglish ? ["en_US", "en_GB"].filter { available.contains($0) && !languages.contains($0) } : [])
    }

    /// People mix languages, so a word is right if it is right in any of theirs.
    func knows(_ word: String) -> Bool {
        // Without a dictionary nothing can be called wrong.
        guard !accepted.isEmpty else { return true }
        let range = NSRange(location: 0, length: word.utf16.count)
        return accepted.contains {
            checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: $0).location == NSNotFound
        }
    }

    func suggestions(for word: String) -> [String] {
        guard let language = primary else { return [] }
        let range = NSRange(location: 0, length: word.utf16.count)
        return checker.guesses(forWordRange: range, in: word, language: language) ?? []
    }
}
