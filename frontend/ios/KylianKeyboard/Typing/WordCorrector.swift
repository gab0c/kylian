import Foundation

/// Knows how words are spelled. The keyboard uses the dictionaries that come with iOS.
@MainActor
protocol Speller {
    func knows(_ word: String) -> Bool
    func suggestions(for word: String) -> [String]
}

/// Decides whether a word that was just typed should be replaced.
///
/// It is careful on purpose: a wrong correction is worse than a typo, because nobody looks
/// for it. So it only acts when a known word is a small slip of the finger away.
@MainActor
struct WordCorrector {
    let speller: any Speller
    /// What to type for a shortcut, from Settings → Keyboard → Text Replacement. Lowercase keys.
    var replacements: [String: String] = [:]
    /// Words to leave alone, such as contacts and the user's own dictionary. Lowercase.
    var knownWords: Set<String> = []

    /// Mistakes that spelling alone can't settle, because another word is just as close.
    private static let habits = [
        "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't", "wont": "won't", "didnt": "didn't",
        "doesnt": "doesn't", "isnt": "isn't", "arent": "aren't", "wasnt": "wasn't", "werent": "weren't",
        "couldnt": "couldn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't", "hasnt": "hasn't",
        "havent": "haven't", "hadnt": "hadn't", "youre": "you're", "youve": "you've", "youll": "you'll",
        "theyre": "they're", "theyve": "they've", "weve": "we've", "thats": "that's", "whats": "what's",
        "theres": "there's", "heres": "here's", "hes": "he's", "shes": "she's", "alot": "a lot",
        "wierd": "weird", "thier": "their", "untill": "until", "truely": "truly",
    ]

    /// When two words are equally close, one of these is nearly always the one that was meant.
    private static let common = Set("""
        the be to of and a in that have it for not on with he as you do at this but his by from they we say her she \
        or an will my one all would there their what so up out if about who get which go me when make can like time \
        no just him know take people into year your good some could them see other than then now look only come its \
        over think also back after use two how our work first well way even new want because any these give day most \
        us is are was were been has had did does going got really much very here thing things need should still \
        thanks thank please sorry yes yeah okay today tomorrow tonight morning night week home school house love \
        great where while before again never always every something nothing anything maybe though through being
        """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    /// - Parameters:
    ///   - startsSentence: whether a capital letter is expected, rather than a sign of a name.
    ///   - isEnglish: whether English shorthand such as "dont" can be expanded.
    func correction(for word: String, startsSentence: Bool, isEnglish: Bool = true) -> String? {
        let lowercase = word.lowercased()
        if let replacement = replacements[lowercase] { return replacement == word ? nil : replacement }
        guard !knownWords.contains(lowercase) else { return nil }
        if isEnglish {
            if word == "i" { return "I" }
            if let habit = Self.habits[lowercase], word == lowercase || startsSentence {
                return Self.matchCase(of: word, habit)
            }
        }
        guard word.count > 2, word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) else { return nil }
        // Capitals anywhere but the start of a sentence mean a name or an abbreviation.
        let hasCapital = word.contains(where: \.isUppercase)
        if hasCapital, !(startsSentence && word.dropFirst().allSatisfy({ !$0.isUppercase })) { return nil }
        guard !speller.knows(word), !speller.knows(lowercase) else { return nil }

        let allowed: Double = switch word.count {
        case ...3: 0.7
        case 4: 0.9
        case 5...7: 1.3
        default: 1.9
        }
        let best = speller.suggestions(for: word).prefix(8).enumerated()
            // The system lists likelier words first, so ties go to them.
            .map { rank, meant in
                let meantLowercase = meant.lowercased()
                let likelihood = Double(rank) * 0.08 - (Self.common.contains(meantLowercase) ? 0.3 : 0)
                return (meant, Self.cost(from: lowercase, to: meantLowercase) + likelihood)
            }
            .min { $0.1 < $1.1 }
        guard let best, best.1 <= allowed else { return nil }
        let corrected = Self.matchCase(of: word, best.0)
        return corrected == word ? nil : corrected
    }

    private static func matchCase(of word: String, _ correction: String) -> String {
        guard word.first?.isUppercase == true, let first = correction.first else { return correction }
        return first.uppercased() + correction.dropFirst()
    }

    // MARK: - How far apart two words are

    private static let positions: [Character: (Double, Double)] = {
        var positions: [Character: (Double, Double)] = [:]
        for (row, keys) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            for (column, key) in keys.enumerated() {
                positions[key] = (Double(column) + [0, 0.5, 1.5][row], Double(row))
            }
        }
        return positions
    }()

    private static func swapCost(_ typed: Character, _ meant: Character) -> Double {
        if typed == meant { return 0 }
        let plain = { (c: Character) in String(c).folding(options: .diacriticInsensitive, locale: nil) }
        if plain(typed) == plain(meant) { return 0.2 }
        guard let a = positions[typed], let b = positions[meant] else { return 1.4 }
        return hypot(a.0 - b.0, a.1 - b.1) < 1.3 ? 0.6 : 1.3
    }

    private static func insertCost(_ character: Character, after previous: Character?) -> Double {
        if character == "'" || character == "’" { return 0.2 }
        if character == " " || character == "-" { return 0.8 }
        return character == previous ? 0.5 : 0.8
    }

    static func cost(from typed: String, to meant: String) -> Double {
        let a = Array(typed), b = Array(meant)
        guard !a.isEmpty, !b.isEmpty else { return .infinity }
        var table = [[Double]](repeating: [Double](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count { table[i][0] = table[i - 1][0] + insertCost(a[i - 1], after: i > 1 ? a[i - 2] : nil) }
        for j in 1...b.count { table[0][j] = table[0][j - 1] + insertCost(b[j - 1], after: j > 1 ? b[j - 2] : nil) }
        for i in 1...a.count {
            for j in 1...b.count {
                var best = table[i - 1][j - 1] + swapCost(a[i - 1], b[j - 1])
                best = min(best, table[i - 1][j] + insertCost(a[i - 1], after: i > 1 ? a[i - 2] : nil))
                best = min(best, table[i][j - 1] + insertCost(b[j - 1], after: j > 1 ? b[j - 2] : nil))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, table[i - 2][j - 2] + 0.6)
                }
                table[i][j] = best
            }
        }
        // People rarely miss the first letter, so a different one is probably a different word.
        let startsSwapped = a.count > 1 && b.count > 1 && a[0] == b[1] && a[1] == b[0]
        return table[a.count][b.count] + (a[0] == b[0] || startsSwapped ? 0 : 0.4)
    }
}
