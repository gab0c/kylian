import CoreText
import Foundation

struct Emoji: Hashable {
    let text: String
    let hasSkinTones: Bool

    static let tones: [Unicode.Scalar] = ["\u{1F3FB}", "\u{1F3FC}", "\u{1F3FD}", "\u{1F3FE}", "\u{1F3FF}"]

    /// The tone goes right after the first character, replacing any "show as emoji" mark.
    func withTone(_ tone: Unicode.Scalar) -> String {
        var scalars = Array(text.unicodeScalars)
        guard hasSkinTones, !scalars.isEmpty else { return text }
        if scalars.count > 1, scalars[1] == "\u{FE0F}" { scalars.remove(at: 1) }
        scalars.insert(tone, at: 1)
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars)
        return String(result)
    }

    static func removingTone(from text: String) -> String {
        var result = String.UnicodeScalarView()
        result.append(contentsOf: text.unicodeScalars.filter { !tones.contains($0) })
        return String(result)
    }
}

/// Every emoji, in the order and groups of Apple's keyboard.
struct EmojiCatalog {
    enum Category: String, CaseIterable {
        case recent
        case people
        case nature
        case food
        case activity
        case travel
        case objects
        case symbols
        case flags

        var symbolName: String {
            switch self {
            case .recent: "clock"
            case .people: "face.smiling"
            case .nature: "pawprint"
            case .food: "fork.knife"
            case .activity: "basketball"
            case .travel: "car"
            case .objects: "lightbulb"
            case .symbols: "music.note"
            case .flags: "flag"
            }
        }

        var title: String {
            switch self {
            case .recent: "Frequently Used"
            case .people: "Smileys & People"
            case .nature: "Animals & Nature"
            case .food: "Food & Drink"
            case .activity: "Activity"
            case .travel: "Travel & Places"
            case .objects: "Objects"
            case .symbols: "Symbols"
            case .flags: "Flags"
            }
        }
    }

    let sections: [(category: Category, emoji: [Emoji])]

    /// - Parameter canDraw: whether this phone has a picture for a recently added emoji.
    init(list: String, canDraw: (String) -> Bool = Self.isDrawable) {
        var sections: [(Category, [Emoji])] = []
        for line in list.split(separator: "\n") {
            if line.hasPrefix("[") {
                guard let category = Category(rawValue: String(line.dropFirst().dropLast())) else { continue }
                sections.append((category, []))
                continue
            }
            guard !sections.isEmpty else { continue }
            let parts = line.split(separator: " ")
            guard var text = parts.first else { continue }
            let hasSkinTones = text.hasSuffix("+")
            if hasSkinTones { text = text.dropLast() }
            if parts.count > 1, !canDraw(String(text)) { continue }
            sections[sections.count - 1].1.append(Emoji(text: String(text), hasSkinTones: hasSkinTones))
        }
        self.sections = sections
    }

    static func bundled() -> EmojiCatalog {
        let url = Bundle.main.url(forResource: "emoji", withExtension: "txt")
        return EmojiCatalog(list: url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
    }

    /// Whether the phone has one picture for this. A missing emoji comes out as a box from
    /// another font, or as its separate parts.
    static func isDrawable(_ text: String) -> Bool {
        let name = "AppleColorEmoji"
        let font = CTFontCreateWithName(name as CFString, 20, nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
        )
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], runs.count == 1, CTRunGetGlyphCount(runs[0]) == 1,
              let used = (CTRunGetAttributes(runs[0]) as NSDictionary)[kCTFontAttributeName] else { return false }
        return (CTFontCopyPostScriptName(used as! CTFont) as String).hasPrefix(name)
    }
}

/// The emoji used most, with recent use counting for more.
struct EmojiHistory: Codable, Equatable {
    private(set) var scores: [String: Double] = [:]
    /// The skin tone last picked for an emoji, keyed by its plain form.
    private(set) var tones: [String: String] = [:]

    static let limit = 32
    /// What Apple's keyboard starts with as well, until the user has favourites.
    private static let starters = "😂 ❤️ 😍 😒 👌 ☺️ 😊 😘 😭 😩 💕 😔 😏 😁 😳 👍 ✌️ 😉 😌 💁 🙈 😎 🎶 👀 😑 😴 😄 😜 😋 👏"
        .split(separator: " ").map(String.init)

    mutating func use(_ text: String, of emoji: Emoji? = nil) {
        // Everything else fades a little, so old favourites make room.
        for key in scores.keys { scores[key]! *= 0.97 }
        scores[text, default: 0] += 1
        if scores.count > Self.limit * 2 {
            for (key, _) in scores.sorted(by: { $0.value < $1.value }).prefix(scores.count - Self.limit * 2) {
                scores[key] = nil
            }
        }
        if let emoji, emoji.hasSkinTones { tones[emoji.text] = text }
    }

    var frequent: [String] {
        let used = scores.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(Self.limit).map(\.key)
        // With a skin tone it is still the same emoji.
        let known = Set(scores.keys.map { Emoji.removingTone(from: $0) })
        return Array((used + Self.starters.filter { !known.contains(Emoji.removingTone(from: $0)) }).prefix(Self.limit))
    }
}
