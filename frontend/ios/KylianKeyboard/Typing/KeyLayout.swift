import CoreGraphics

enum KeyPage: Equatable {
    case letters
    case numbers
    case symbols
}

/// The kinds of text field that change which keys iOS shows.
enum KeyboardField: Equatable {
    case text
    case email
    case url
    case webSearch
    case social
    case numberPad
    case decimalPad

    var isPad: Bool { self == .numberPad || self == .decimalPad }
}

enum Key: Hashable {
    case character(String)
    case shift
    case delete
    case space
    case returnKey
    case page(KeyPage)
    case emoji
    case globe

    var character: String? {
        if case .character(let text) = self { return text }
        return nil
    }
}

struct PlacedKey: Equatable {
    let key: Key
    let frame: CGRect
}

/// Where every key goes. The numbers were measured from Apple's own keyboard on iOS 27, so
/// that switching between the two needs no getting used to.
struct KeyLayout: Equatable {
    struct Metrics: Equatable {
        var keyHeight: CGFloat
        var rowGap: CGFloat
        var columnGap: CGFloat
        var margin: CGFloat
        /// Space above and below the keys that still counts as touching them.
        var top: CGFloat = 4
        /// None below: iOS adds its own row there, and Apple's keys end right above it.
        var bottom: CGFloat = 0

        static let portrait = Metrics(keyHeight: 43, rowGap: 11, columnGap: 6, margin: 6.5)
        static let landscape = Metrics(keyHeight: 33, rowGap: 7, columnGap: 6, margin: 5)

        var height: CGFloat { top + keyHeight * 4 + rowGap * 3 + bottom }
    }

    let keys: [PlacedKey]

    init(
        page: KeyPage,
        field: KeyboardField,
        width: CGFloat,
        metrics: Metrics = .portrait,
        showsGlobe: Bool = false,
        decimalSeparator: String = "."
    ) {
        guard !field.isPad else {
            keys = Self.pad(
                width: width, metrics: metrics, showsGlobe: showsGlobe,
                corner: field == .decimalPad ? decimalSeparator : nil
            )
            return
        }

        /// The distance from one letter to the next. Everything else is a multiple of it.
        let pitch = (width - 2 * metrics.margin + metrics.columnGap) / 10
        var placed: [PlacedKey] = []

        func frame(row: Int, from start: CGFloat, spanning units: CGFloat) -> CGRect {
            CGRect(
                x: metrics.margin + start * pitch,
                y: metrics.top + CGFloat(row) * (metrics.keyHeight + metrics.rowGap),
                width: units * pitch - metrics.columnGap,
                height: metrics.keyHeight
            )
        }
        func addRow(_ row: Int, _ keys: [(Key, CGFloat)], from start: CGFloat = 0) {
            var position = start
            for (key, units) in keys {
                placed.append(PlacedKey(key: key, frame: frame(row: row, from: position, spanning: units)))
                position += units
            }
        }
        func characters(_ text: String, each units: CGFloat = 1) -> [(Key, CGFloat)] {
            text.map { (.character(String($0)), units) }
        }

        switch page {
        case .letters:
            addRow(0, characters("qwertyuiop"))
            addRow(1, characters("asdfghjkl"), from: 0.5)
            addRow(2, characters("zxcvbnm"), from: 1.5)
        case .numbers:
            addRow(0, characters("1234567890"))
            addRow(1, characters("-/:;()$&@\""))
            addRow(2, characters(".,?!'", each: 7.0 / 5), from: 1.5)
        case .symbols:
            addRow(0, characters("[]{}#%^*+="))
            addRow(1, characters("_\\|~<>€£¥•"))
            addRow(2, characters(".,?!'", each: 7.0 / 5), from: 1.5)
        }

        // Shift and delete are a little narrower than the space beside the letters.
        let side = CGSize(width: 1.5 * pitch - 14, height: metrics.keyHeight)
        let sideY = metrics.top + 2 * (metrics.keyHeight + metrics.rowGap)
        let left: Key = switch page {
        case .letters: .shift
        case .numbers: .page(.symbols)
        case .symbols: .page(.numbers)
        }
        placed.append(PlacedKey(key: left, frame: CGRect(origin: CGPoint(x: metrics.margin, y: sideY), size: side)))
        placed.append(PlacedKey(
            key: .delete,
            frame: CGRect(origin: CGPoint(x: width - metrics.margin - side.width, y: sideY), size: side)
        ))

        let otherPage: Key = .page(page == .letters ? .numbers : .letters)
        addRow(3, [(otherPage, 1.25), (showsGlobe ? .globe : .emoji, 1.25)] + Self.bottomRow(for: field))
        keys = placed
    }

    private static func bottomRow(for field: KeyboardField) -> [(Key, CGFloat)] {
        switch field {
        case .email: [(.space, 2.5), (.character("@"), 1.25), (.character("."), 1.25), (.returnKey, 2.5)]
        case .url:
            [(.character("."), 5.0 / 3), (.character("/"), 5.0 / 3), (.character(".com"), 5.0 / 3), (.returnKey, 2.5)]
        case .webSearch: [(.space, 4.75), (.character("."), 1), (.returnKey, 1.75)]
        case .social: [(.space, 5), (.character("@"), 1.25), (.character("#"), 1.25)]
        case .text, .numberPad, .decimalPad: [(.space, 5), (.returnKey, 2.5)]
        }
    }

    private static func pad(width: CGFloat, metrics: Metrics, showsGlobe: Bool, corner: String?) -> [PlacedKey] {
        let gap = metrics.columnGap
        let rowGap = metrics.rowGap - 5
        let height = metrics.keyHeight + 3.75
        let columnWidth = (width - 2 * metrics.margin - 2 * gap) / 3
        let bottomLeft: Key? = corner.map(Key.character) ?? (showsGlobe ? .globe : nil)
        let rows: [[Key?]] = [
            [.character("1"), .character("2"), .character("3")],
            [.character("4"), .character("5"), .character("6")],
            [.character("7"), .character("8"), .character("9")],
            [bottomLeft, .character("0"), .delete],
        ]
        return rows.enumerated().flatMap { row, keys in
            keys.enumerated().compactMap { column, key in
                key.map {
                    PlacedKey(key: $0, frame: CGRect(
                        x: metrics.margin + CGFloat(column) * (columnWidth + gap),
                        y: metrics.top + CGFloat(row) * (height + rowGap),
                        width: columnWidth,
                        height: height
                    ))
                }
            }
        }
    }

    /// The key nearest to a touch. Gaps between keys belong to whichever key is closer, so no
    /// touch is ever lost.
    func key(at point: CGPoint) -> PlacedKey? {
        keys.min { Self.distance(from: point, to: $0.frame) < Self.distance(from: point, to: $1.frame) }
    }

    private static func distance(from point: CGPoint, to frame: CGRect) -> CGFloat {
        let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return dx * dx + dy * dy
    }
}

/// The extra characters shown when a key is held, nearest first.
enum KeyAlternatives {
    private static let table: [String: String] = [
        "a": "àáâäæãåā", "c": "çćč", "d": "ð", "e": "éèêëēėę", "g": "ğ", "i": "íîïìīį", "l": "ł",
        "n": "ñń", "o": "óôöòœøōõ", "s": "ßśš", "u": "úûüùū", "y": "ýÿ", "z": "žźż",
        "0": "°", "-": "–—•", "/": "\\", "$": "¢€£¥₩", "&": "§", "\"": "“”„»«",
        ".": "…", "?": "¿", "!": "¡", "'": "’‘`", "%": "‰", "=": "≠≈",
    ]
    private static let domains = [".com", ".ca", ".org", ".net", ".edu", ".io"]

    /// Includes the key's own character, first.
    static func forKey(_ character: String, field: KeyboardField) -> [String] {
        if character == ".com" { return domains }
        if character == ".", field == .url || field == .email {
            return [character] + domains
        }
        guard let extras = table[character] else { return [] }
        return [character] + extras.map(String.init)
    }
}
