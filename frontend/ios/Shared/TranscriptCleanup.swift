// The node does the same in `backend/src/cleanup.rs`; `backend/tests/fixtures/cleanup.json` keeps the two equal.

import Foundation

/// Deterministic transcript cleanup: fillers, stutters, spoken punctuation,
/// bullets, the personal dictionary, and fitting text to what precedes it.
///
/// Ported from LocalWhisper's `postprocess.py` (MIT, Copyright (c) 2026 Barron
/// Roth). See THIRD_PARTY_NOTICES.md.
///
/// Rust works on Unicode scalars, so this does too. Swift's own string functions
/// work on whole characters, where "\r\n" or a letter with an added accent is one.
public enum TranscriptCleanup {
    private typealias Scalars = [Unicode.Scalar]

    /// Words people repeat on purpose, including digits read aloud.
    private static let allowedDoubles: Set<String> = [
        "had", "that", "is", "was", "do", "can", "will", "very", "really", "so", "no", "bye", "ha",
        "plus", "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
    ]
    /// "Bullet" starting a sentence is a cue unless it begins one of these.
    private static let bulletPhrases = ["train", "proof", "hole", "points", "journal", "belt", "wound", "time"]
    private static let keepCapsFirst: Set<String> = ["I", "I'm", "I've", "I'll", "I'd"]
    /// The node only looks at this much of the context.
    private static let maxContextScalars = 1_000

    private static let newParagraph = pattern(#"(?i)\s*[,.]?\s*\bnew paragraph\b[.,]?\s*"#)
    private static let newLine = pattern(#"(?i)\s*[,.]?\s*\bnew line\b[.,]?\s*"#)
    private static let exclamation = pattern(#"(?i)[ \t]*[.,;:]?[ \t]*\bexclamation\s+(?:point|mark)\b[.,;:]?"#)
    private static let question = pattern(#"(?i)[ \t]*[.,;:]?[ \t]*\bquestion\s+mark\b[.,;:]?"#)
    private static let doubleExclamation = pattern(#"!\s*!"#)
    private static let doubleQuestion = pattern(#"\?\s*\?"#)
    private static let markBeforeWord = pattern(#"([!?])([A-Za-z0-9])"#)
    private static let leadingFiller = pattern(#"(?i)(^|[.!?]\s+|\n)(?:um+|uh+|uhm+|erm+|hmm+|mm-?hmm)(?:[,\s]+|\z)"#)
    private static let midFiller = pattern(#"(?i)(?:,\s*)?\b(?:um+|uh+|uhm+|erm+|hmm+|mm-?hmm)\b(?:,\s*|\s+)"#)
    private static let doubleComma = pattern(#",\s*,+"#)
    private static let spaceBeforeMark = pattern(#"[ \t]+([,.;:!?])"#)
    private static let multiSpace = pattern(#"[ \t]{2,}"#)
    private static let leadingMarks = pattern(#"^[,;:\s]+"#)
    private static let explicitBullet = pattern(
        #"(?i)[ \t]*[.,;:]?[ \t]*\b(?:(?:next|new)\s+bullet(?:\s+point)?|bullet\s+point)\b[ \t]*[:,.-]?[ \t]*"#
    )
    private static let startBullet = pattern(#"(?i)(^|\n|[.!?][ \t]+)bullet\b(\s*[:,.-]?[ \t]*)"#)
    private static let sentenceStart = pattern(#"(^|[.!?]\s+|\n|-\s+)([a-z])"#)

    /// - Parameter isEnglish: what counts as a filler or a stutter is only known for English.
    ///   "Um" is a word in Portuguese and German, and French says "nous nous" on purpose.
    public static func clean(_ rawText: String, options: DictationOptions, isEnglish: Bool = true) -> String {
        var text = trim(rawText)
        guard !text.isEmpty else { return text }

        text = replace(newParagraph, in: text, with: "\n\n")
        text = replace(newLine, in: text, with: "\n")
        text = applySpokenPunctuation(text)
        if isEnglish {
            text = removeFillers(text)
            text = collapseStutters(text)
        }
        text = formatBullets(text)
        text = replace(sentenceStart, in: text) { match, source in
            source.substring(with: match.range(at: 1)) + source.substring(with: match.range(at: 2)).uppercased()
        }

        var protected: Set<Scalars> = []
        if options.mode == .veryCasual {
            var ignored: Set<Scalars> = []
            text = applyDictionary(text, options.dictionary.filter { !$0.caseSensitive }, protected: &ignored)
            text = lowercase(text)
            text = applyDictionary(text, options.dictionary.filter(\.caseSensitive), protected: &protected)
        } else {
            text = applyDictionary(text, options.dictionary, protected: &protected)
        }
        if options.mode != .formal {
            text = withoutTrailingPeriod(text)
        }

        text = replace(spaceBeforeMark, in: text, with: "$1")
        text = replace(multiSpace, in: text, with: " ")
        text = trim(lines(text).map(trim).joined(separator: "\n"))
        return fitToContext(text, options: options, protected: protected)
    }

    private static func applySpokenPunctuation(_ text: String) -> String {
        var text = replace(exclamation, in: text, with: "!")
        text = replace(question, in: text, with: "?")
        text = replace(doubleExclamation, in: text, with: "!")
        text = replace(doubleQuestion, in: text, with: "?")
        return replace(markBeforeWord, in: text, with: "$1 $2")
    }

    private static func removeFillers(_ text: String) -> String {
        var text = text
        for _ in 0..<4 {
            let next = replace(leadingFiller, in: text, with: "$1")
            if next == text { break }
            text = next
        }
        text = replace(midFiller, in: text, with: " ")
        text = replace(doubleComma, in: text, with: ",")
        text = replace(spaceBeforeMark, in: text, with: "$1")
        text = replace(multiSpace, in: text, with: " ")
        return replace(leadingMarks, in: trim(text), with: "")
    }

    /// "I I think" becomes "I think", and "I I'm" becomes "I'm".
    private static func collapseStutters(_ text: String) -> String {
        let scalars = Scalars(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var copied = 0
        var previous: Range<Int>?
        var end = 0
        while let start = scalars[end...].firstIndex(where: isWordLetter) {
            end = scalars[start...].firstIndex { !isWordLetter($0) } ?? scalars.count
            let isWhole = (start == 0 || !isAlphanumeric(scalars[start - 1]))
                && (end == scalars.count || !isAlphanumeric(scalars[end]))
            guard isWhole else {
                previous = nil
                continue
            }
            // A line break between them was asked for, so those are not a stutter.
            if let before = previous,
               scalars[before.upperBound..<start].allSatisfy({ $0.properties.isWhitespace && $0 != "\n" }) {
                // Both words are ASCII, so whole-character comparisons are safe.
                let first = string(scalars[before]).lowercased()
                let second = string(scalars[start..<end]).lowercased()
                if second == first || second.hasPrefix(first + "'"), !allowedDoubles.contains(first) {
                    out.append(contentsOf: scalars[copied..<before.upperBound])
                    copied = start + before.count
                }
            }
            previous = start..<end
        }
        out.append(contentsOf: scalars[copied...])
        return String(out)
    }

    private static func formatBullets(_ text: String) -> String {
        let text = replace(explicitBullet, in: text, with: "\n- ")
        let out = replace(startBullet, in: text) { match, source in
            let whole = source.substring(with: match.range)
            let lead = source.substring(with: match.range(at: 1))
            let after = source.substring(from: match.range(at: 2).location)
            let next = source.substring(from: NSMaxRange(match.range)).unicodeScalars.first
            let isSeparated = after.unicodeScalars.first?.properties.isWhitespace ?? false
            let phrase = after.unicodeScalars.drop(while: \.properties.isWhitespace).lazy.map(asciiLowercase)
            if isSeparated && bulletPhrases.contains(where: { phrase.starts(with: $0.unicodeScalars) })
                || next?.properties.isWhitespace ?? true {
                return whole
            }
            // Keep the previous sentence's mark, which starts the match.
            let mark = trim(lead)
            return mark.isEmpty ? lead + "- " : mark + "\n- "
        }
        let isList = lines(out).contains { $0.starts(with: "- ".unicodeScalars) }
        return isList ? lines(out).map(trim).filter { !$0.isEmpty }.joined(separator: "\n") : out
    }

    /// Longest phrases first, so "whisper flow" wins over "whisper". Records words
    /// whose capitals came from the dictionary, so they aren't lowercased later.
    ///
    /// Compares scalars instead of building a regex per entry: that is cheaper, and
    /// `NSRegularExpression` would also match "ss" with "ß", which Rust does not.
    private static func applyDictionary(
        _ text: String,
        _ entries: [DictionaryEntry],
        protected: inout Set<Scalars>
    ) -> String {
        let phrases = entries.enumerated()
            .map { (order: $0.offset, entry: $0.element, spoken: Scalars(trim($0.element.spoken).unicodeScalars)) }
            .filter { !$0.spoken.isEmpty }
            .sorted { ($1.spoken.count, $0.order) < ($0.spoken.count, $1.order) }
        guard !phrases.isEmpty else { return text }

        var scalars = Scalars(text.unicodeScalars)
        var folded = scalars.map(foldCase)
        for (_, entry, spoken) in phrases {
            let matches = entry.caseSensitive
                ? occurrences(of: spoken, in: scalars)
                : occurrences(of: spoken.map(foldCase), in: folded)
            guard !matches.isEmpty else { continue }
            var out = Scalars()
            var copied = 0
            for start in matches {
                out += scalars[copied..<start]
                out += entry.replacement.unicodeScalars
                copied = start + spoken.count
            }
            scalars = out + scalars[copied...]
            folded = scalars.map(foldCase)

            let words = entry.replacement.unicodeScalars.split(whereSeparator: \.properties.isWhitespace)
            if let first = words.first, first.contains(where: \.properties.isUppercase) {
                protected.insert(Scalars(first))
            }
        }
        return string(scalars)
    }

    /// Where `phrase` starts in `text`, as whole words if it starts or ends with one.
    private static func occurrences(of phrase: Scalars, in text: Scalars) -> [Int] {
        let needsStart = isAlphanumeric(phrase[0]) || phrase[0] == "_"
        let needsEnd = isAlphanumeric(phrase[phrase.count - 1]) || phrase[phrase.count - 1] == "_"
        var found: [Int] = []
        var start = 0
        while start + phrase.count <= text.count {
            let end = start + phrase.count
            if text[start] == phrase[0], text[start..<end].elementsEqual(phrase),
               !needsStart || isWordBoundary(start, in: text),
               !needsEnd || isWordBoundary(end, in: text) {
                found.append(start)
                start = end
            } else {
                start += 1
            }
        }
        return found
    }

    private static func withoutTrailingPeriod(_ text: String) -> String {
        guard text.utf8.last == UInt8(ascii: "."), text.utf8.dropLast().last != UInt8(ascii: ".") else { return text }
        return String(text.unicodeScalars.dropLast())
    }

    private static func fitToContext(_ text: String, options: DictationOptions, protected: Set<Scalars>) -> String {
        let context = (options.context ?? "").unicodeScalars.suffix(maxContextScalars)
        guard let last = context.last, let next = text.unicodeScalars.first else { return text }
        var text = text

        let isMidSentence = context.last { $0 != " " && $0 != "\t" }
            .map { !".!?\n\r([{—–".unicodeScalars.contains($0) } ?? false
        if isMidSentence, options.mode != .veryCasual, isASCIIUppercase(next) {
            let first = Scalars(text.unicodeScalars.prefix(while: isWordLetter))
            // Capitals after the first letter mean an acronym or a brand.
            let isPlain = !first.dropFirst().contains(where: isASCIIUppercase)
            if isPlain, !keepCapsFirst.contains(string(first)), !protected.contains(first) {
                text = string([asciiLowercase(next)]) + String(text.unicodeScalars.dropFirst())
            }
        }

        let needsSpace = options.smartSpacing
            && !last.properties.isWhitespace && !"([{\"'\u{201c}\u{2018}/".unicodeScalars.contains(last)
            && !next.properties.isWhitespace && !".,!?;:)]}\"'".unicodeScalars.contains(next)
        return needsSpace ? " " + text : text
    }
}

// MARK: - Matching what Rust does

extension TranscriptCleanup {
    /// Takes patterns as written in Rust, and changes the two things that
    /// `NSRegularExpression` would match differently: `\b` looks past combining
    /// accents, and ignoring case makes "st" match the single letter "ﬆ".
    private static func pattern(_ pattern: String) -> NSRegularExpression {
        let boundary = #"(?:(?<=\w)(?!\w)|(?<!\w)(?=\w))"#
        let pattern = pattern
            .replacingOccurrences(of: #"\b"#, with: boundary)
            .replacingOccurrences(of: "st", with: "s(?:t)")
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Static pattern is invalid: \(error)")
        }
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: template
        )
    }

    private static func replace(
        _ regex: NSRegularExpression,
        in text: String,
        with replacement: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let source = text as NSString
        var out = ""
        var copied = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: copied, length: match.range.location - copied))
            out += replacement(match, source)
            copied = NSMaxRange(match.range)
        }
        return out + source.substring(from: copied)
    }

    private static func trim(_ text: String) -> String {
        trim(text.unicodeScalars[...])
    }

    private static func trim(_ scalars: Substring.UnicodeScalarView) -> String {
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
        else { return "" }
        return String(scalars[first...last])
    }

    private static func lines(_ text: String) -> [Substring.UnicodeScalarView] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// `lowercased()`, except that Rust also writes a Greek sigma ending a word as "ς".
    private static func lowercase(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.contains("Σ") else { return text.lowercased() }
        func meetsLetter(_ neighbours: some Sequence<Unicode.Scalar>) -> Bool {
            neighbours.first { !$0.properties.isCaseIgnorable }?.properties.isCased ?? false
        }
        var out = ""
        for index in scalars.indices {
            let scalar = scalars[index]
            if scalar == "Σ" {
                let endsWord = meetsLetter(scalars[..<index].reversed())
                    && !meetsLetter(scalars[scalars.index(after: index)...])
                out += endsWord ? "ς" : "σ"
            } else {
                out += scalar.properties.lowercaseMapping
            }
        }
        return out
    }

    /// Unicode's simple case folding, which Swift has no function for. Two scalars
    /// differ only by case if this gives the same scalar for both.
    private static func foldCase(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.isASCII { return asciiLowercase(scalar) }
        // Turkish dotless i, whose capital is the ordinary "I".
        if scalar == "ı" { return scalar }
        func single(_ mapping: String) -> Unicode.Scalar? {
            mapping.unicodeScalars.count == 1 ? mapping.unicodeScalars.first : nil
        }
        let upper = single(scalar.properties.uppercaseMapping) ?? scalar
        return single(upper.properties.lowercaseMapping) ?? upper
    }

    private static func isWordBoundary(_ index: Int, in text: Scalars) -> Bool {
        let before = index > 0 && isWord(text[index - 1])
        let after = index < text.count && isWord(text[index])
        return before != after
    }

    /// The regex class `\w`.
    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isAlphabetic || scalar.properties.isJoinControl { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation: return true
        default: return false
        }
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isAlphabetic { return true }
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    private static func isWordLetter(_ scalar: Unicode.Scalar) -> Bool {
        "a"..."z" ~= scalar || "A"..."Z" ~= scalar || scalar == "'"
    }

    private static func isASCIIUppercase(_ scalar: Unicode.Scalar) -> Bool {
        "A"..."Z" ~= scalar
    }

    private static func asciiLowercase(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        isASCIIUppercase(scalar) ? Unicode.Scalar(UInt8(scalar.value) + 32) : scalar
    }
}
