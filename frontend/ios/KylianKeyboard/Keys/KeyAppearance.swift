import UIKit

/// The colours of Apple's keyboard on iOS 27, where every key is flat and the same shade.
struct KeyColors {
    let key: UIColor
    let pressedLetter: UIColor
    let pressedKey: UIColor
    let bubble: UIColor
    let selected: UIColor
    let text: UIColor

    static let light = KeyColors(
        key: .white,
        pressedLetter: UIColor(white: 0.84, alpha: 1),
        pressedKey: UIColor(red: 0.765, green: 0.765, blue: 0.785, alpha: 1),
        bubble: .white,
        selected: UIColor(white: 0.895, alpha: 1),
        text: .black
    )
    static let dark = KeyColors(
        key: UIColor(white: 1, alpha: 0.16),
        pressedLetter: UIColor(white: 1, alpha: 0.32),
        pressedKey: UIColor(white: 1, alpha: 0.44),
        bubble: UIColor(white: 0.34, alpha: 1),
        selected: UIColor(white: 1, alpha: 0.22),
        text: .white
    )
}

/// What the return key says. iOS 27 uses symbols instead of words.
struct ReturnKeyStyle: Equatable {
    let symbol: String
    let isProminent: Bool
    let label: String

    init(_ type: UIReturnKeyType) {
        (symbol, isProminent, label) = switch type {
        case .go: ("arrow.right", true, "Go")
        case .join: ("arrow.right", true, "Join")
        case .route: ("arrow.right", true, "Route")
        case .google, .search, .yahoo: ("magnifyingglass", true, "Search")
        case .send: ("arrow.up", true, "Send")
        case .done: ("checkmark", true, "Done")
        case .emergencyCall: ("phone", true, "Emergency Call")
        case .next: ("chevron.forward", false, "Next")
        case .continue: ("chevron.forward", false, "Continue")
        default: ("return.left", false, "Return")
        }
    }
}

final class KeyView: UIView {
    static let cornerRadius: CGFloat = 8.5

    private let label = UILabel()
    private let caption = UILabel()
    private let icon = UIImageView()
    private var fill = UIColor.clear
    private var labelRise: CGFloat = 0
    private var iconRise: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = Self.cornerRadius
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        caption.textAlignment = .center
        caption.font = .systemFont(ofSize: 10, weight: .bold)
        icon.contentMode = .center
        [label, caption, icon].forEach(addSubview)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Fractions of a point, to sit exactly where Apple's do.
        icon.frame = bounds.offsetBy(dx: 0, dy: iconRise)
        if caption.text == nil {
            label.frame = bounds.insetBy(dx: 1, dy: 0).offsetBy(dx: 0.33, dy: labelRise)
        } else {
            label.frame = CGRect(x: 0, y: 3, width: bounds.width, height: bounds.height * 0.6)
            caption.frame = CGRect(x: 0, y: bounds.height * 0.66, width: bounds.width, height: 12)
        }
    }

    func show(_ key: Key, state: KeySurfaceView.State, colors: KeyColors) {
        var text: String?
        var symbol: (name: String, size: CGFloat)?
        var size: CGFloat = 23
        fill = colors.key
        var ink = colors.text
        caption.text = nil
        labelRise = key.character == nil ? -0.67 : 0.5
        iconRise = key == .returnKey ? -1 : 0

        switch key {
        case .character(let character):
            let isUppercase = state.page == .letters && state.shift != .off && character.count == 1
            text = isUppercase ? character.uppercased() : character
            let isLowercaseLetter = character.first?.isLetter == true && !isUppercase
            size = character.count > 1 ? 18 : (isLowercaseLetter ? 24.5 : 22.5)
            accessibilityLabel = character
            if state.field.isPad {
                size = 25
                caption.text = Self.captions[character]
                if character.first?.isNumber != true { fill = .clear }
            }
        case .shift:
            symbol = switch state.shift {
            case .off: ("shift", 19)
            case .on: ("shift.fill", 19)
            case .locked: ("capslock.fill", 19)
            }
            accessibilityLabel = state.shift == .locked ? "Caps lock" : "Shift"
        case .delete:
            symbol = ("delete.left", state.field.isPad ? 22 : 19)
            if state.field.isPad { fill = .clear }
            accessibilityLabel = "Delete"
        case .space:
            accessibilityLabel = "Space"
        case .returnKey:
            symbol = (state.returnKey.symbol, 20)
            accessibilityLabel = state.returnKey.label
            if state.returnKey.isProminent {
                fill = .systemBlue
                ink = .white
            }
            if !state.isReturnEnabled {
                fill = colors.key
                ink = colors.text.withAlphaComponent(0.3)
            }
        case .page(let page):
            switch page {
            case .letters: (text, size) = ("ABC", 18)
            case .numbers: (text, size) = ("123", 18)
            case .symbols: (text, size) = ("#+=", 15)
            }
            accessibilityLabel = switch page {
            case .letters: "Letters"
            case .numbers: "Numbers"
            case .symbols: "Symbols"
            }
        case .emoji:
            symbol = ("emoji.face.grinning", 19)
            accessibilityLabel = "Emoji"
        case .globe:
            symbol = ("globe", 19)
            accessibilityLabel = "Next keyboard"
        }

        label.text = text
        label.font = .systemFont(ofSize: size)
        label.textColor = ink
        caption.textColor = ink
        caption.isHidden = caption.text == nil
        icon.image = symbol.flatMap {
            UIImage(systemName: $0.name, withConfiguration: UIImage.SymbolConfiguration(pointSize: $0.size, weight: .regular))
        }
        icon.tintColor = ink
        backgroundColor = fill
        setNeedsLayout()
    }

    func setPressed(_ color: UIColor?) {
        if let color {
            layer.removeAllAnimations()
            backgroundColor = color
        } else {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction]) {
                self.backgroundColor = self.fill
            }
        }
    }

    func setFaded(_ isFaded: Bool) {
        [label, caption, icon].forEach { $0.alpha = isFaded ? 0 : 1 }
        alpha = isFaded ? 0.55 : 1
    }

    private static let captions = [
        "2": "A B C", "3": "D E F", "4": "G H I", "5": "J K L", "6": "M N O", "7": "P Q R S", "8": "T U V", "9": "W X Y Z",
    ]
}

/// The enlarged letter above a pressed key.
final class KeyBubble: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        label.textAlignment = .center
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func show(_ text: String, colors: KeyColors) {
        label.text = text
        label.font = .systemFont(ofSize: 34)
        label.textColor = colors.text
        backgroundColor = colors.bubble
    }
}

/// The row of accents shown while a key is held.
final class AlternativesBar: UIView {
    static let cellWidth: CGFloat = 37.5

    let options: [String]
    private(set) var selected: Int
    private let initial: Int
    private let labels: [UILabel]
    private let highlight = UIView()
    private let isMenu: Bool

    var selectedOption: String { options[selected] }

    /// - Parameter options: the key's own character first. They are laid out towards the
    ///   middle of the keyboard, where there is room.
    init(options: [String], growsLeft: Bool, isUppercase: Bool, colors: KeyColors) {
        self.options = growsLeft ? options.reversed() : options
        initial = growsLeft ? options.count - 1 : 0
        selected = initial
        isMenu = options.contains { $0.count > 1 }
        labels = self.options.map { option in
            let label = UILabel()
            label.text = isUppercase && option.count == 1 ? option.uppercased() : option
            label.textAlignment = .center
            label.textColor = colors.text
            return label
        }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = colors.bubble
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)
        highlight.backgroundColor = colors.selected
        highlight.layer.cornerRadius = 9
        highlight.layer.cornerCurve = .continuous
        addSubview(highlight)
        labels.forEach { $0.font = .systemFont(ofSize: isMenu ? 17 : 23); addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var cell: CGFloat { isMenu ? 52 : Self.cellWidth }

    func place(above key: CGRect, in width: CGFloat, top: CGFloat) {
        let size = CGSize(width: CGFloat(options.count) * cell + 12, height: min(62, key.minY - 3 - top))
        let ideal = key.midX - 6 - (CGFloat(initial) + 0.5) * cell
        frame = CGRect(
            origin: CGPoint(x: min(max(ideal, 3), width - size.width - 3), y: key.minY - 3 - size.height),
            size: size
        )
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = min(7, bounds.height * 0.1)
        for (index, label) in labels.enumerated() {
            label.frame = CGRect(x: 6 + CGFloat(index) * cell, y: inset, width: cell, height: bounds.height - 2 * inset)
        }
        highlight.frame = labels[selected].frame
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    /// - Parameter distance: how far the finger has moved since the bar appeared.
    func select(movedBy distance: CGFloat) -> Bool {
        let next = min(max(initial + Int((distance / cell).rounded()), 0), options.count - 1)
        guard next != selected else { return false }
        selected = next
        highlight.frame = labels[selected].frame
        return true
    }
}
