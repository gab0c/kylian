import UIKit

/// Emoji inside this keyboard. iOS has no way to open Apple's emoji keyboard directly.
final class EmojiPanelView: UIView {
    struct Actions {
        var insert: (String) -> Void = { _ in }
        var delete: () -> Void = {}
        var close: () -> Void = {}
        var feedback: () -> Void = {}
    }

    var actions = Actions()
    var isDark = false {
        didSet { if isDark != oldValue { applyColors() } }
    }

    private var sections: [(category: EmojiCatalog.Category, emoji: [Emoji])] = []
    private var history: EmojiHistory
    private let saveHistory: (EmojiHistory) -> Void
    private let collection: UICollectionView
    private let flow = UICollectionViewFlowLayout()
    private let bar = UIStackView()
    private let letters = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private var tabs: [UIButton] = []
    private var toneBar: AlternativesBar?
    private var toneBarStart: CGFloat = 0
    private var toneEmoji: Emoji?
    private var deleteTimer: Timer?

    private static let barHeight: CGFloat = 40
    private static let rows: CGFloat = 4

    init(catalog: EmojiCatalog, history: EmojiHistory, saveHistory: @escaping (EmojiHistory) -> Void) {
        self.history = history
        self.saveHistory = saveHistory
        flow.scrollDirection = .horizontal
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        collection = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: .zero)

        let recent = history.frequent.map { Emoji(text: $0, hasSkinTones: false) }
        sections = (recent.isEmpty ? [] : [(.recent, recent)]) + catalog.sections

        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(EmojiCell.self, forCellWithReuseIdentifier: "emoji")
        addSubview(collection)

        letters.setTitle("ABC", for: .normal)
        letters.titleLabel?.font = .systemFont(ofSize: 17)
        letters.accessibilityLabel = "Letters"
        letters.addAction(UIAction { [weak self] _ in
            self?.actions.feedback()
            self?.actions.close()
        }, for: .touchUpInside)

        let symbol = UIImage.SymbolConfiguration(pointSize: 18)
        deleteButton.setImage(UIImage(systemName: "delete.left", withConfiguration: symbol), for: .normal)
        deleteButton.accessibilityLabel = "Delete"
        deleteButton.addAction(UIAction { [weak self] _ in self?.startDeleting() }, for: .touchDown)
        deleteButton.addAction(
            UIAction { [weak self] _ in self?.deleteTimer?.invalidate() },
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )

        let small = UIImage.SymbolConfiguration(pointSize: 15)
        tabs = sections.enumerated().map { index, section in
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: section.category.symbolName, withConfiguration: small), for: .normal)
            button.accessibilityLabel = section.category.title
            button.addAction(UIAction { [weak self] _ in self?.scroll(to: index) }, for: .touchUpInside)
            return button
        }
        bar.distribution = .fillEqually
        tabs.forEach(bar.addArrangedSubview)
        [letters, bar, deleteButton].forEach(addSubview)

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.35
        collection.addGestureRecognizer(hold)
        applyColors()
        select(tab: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gridHeight = bounds.height - Self.barHeight
        collection.frame = CGRect(x: 0, y: 0, width: bounds.width, height: gridHeight)
        let columns = (bounds.width / 46).rounded()
        let size = CGSize(width: (bounds.width - 12) / columns, height: (gridHeight / Self.rows).rounded(.down))
        if flow.itemSize != size {
            flow.itemSize = size
            flow.sectionInset = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 12)
            flow.invalidateLayout()
        }
        letters.frame = CGRect(x: 4, y: gridHeight, width: 52, height: Self.barHeight)
        deleteButton.frame = CGRect(x: bounds.width - 52, y: gridHeight, width: 48, height: Self.barHeight)
        bar.frame = CGRect(x: 58, y: gridHeight, width: bounds.width - 112, height: Self.barHeight)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { deleteTimer?.invalidate() }
    }

    private func applyColors() {
        let ink: UIColor = isDark ? .white : .black
        letters.tintColor = ink
        deleteButton.tintColor = ink
        select(tab: selectedTab)
    }

    private var selectedTab = 0

    private func select(tab index: Int) {
        selectedTab = index
        let ink: UIColor = isDark ? .white : .black
        for (position, button) in tabs.enumerated() {
            button.tintColor = ink.withAlphaComponent(position == index ? 1 : 0.4)
            button.accessibilityTraits = position == index ? [.button, .selected] : .button
        }
    }

    private func scroll(to section: Int) {
        actions.feedback()
        guard !sections[section].emoji.isEmpty else { return }
        layoutIfNeeded()
        collection.scrollToItem(at: IndexPath(item: 0, section: section), at: .left, animated: false)
        select(tab: section)
    }

    private func startDeleting() {
        actions.feedback()
        actions.delete()
        deleteTimer?.invalidate()
        var ticks = 0
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            ticks += 1
            if ticks > 4 { self?.actions.delete() }
        }
        RunLoop.main.add(timer, forMode: .common)
        deleteTimer = timer
    }

    private func shown(_ emoji: Emoji) -> String {
        history.tones[emoji.text] ?? emoji.text
    }

    private func insert(_ text: String, of emoji: Emoji) {
        actions.feedback()
        actions.insert(text)
        history.use(text, of: emoji)
        saveHistory(history)
    }

    // MARK: - Skin tones

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            guard let index = collection.indexPathForItem(at: gesture.location(in: collection)),
                  let cell = collection.cellForItem(at: index) else { return }
            let emoji = sections[index.section].emoji[index.item]
            guard emoji.hasSkinTones else { return }
            let frame = collection.convert(cell.frame, to: self)
            let bar = AlternativesBar(
                options: [emoji.text] + Emoji.tones.map(emoji.withTone),
                growsLeft: frame.midX > bounds.midX, isUppercase: false,
                colors: isDark ? .dark : .light
            )
            addSubview(bar)
            bar.place(above: frame, in: bounds.width, top: -46)
            (toneBar, toneBarStart, toneEmoji) = (bar, point.x, emoji)
            actions.feedback()
        case .changed:
            if toneBar?.select(movedBy: point.x - toneBarStart) == true { actions.feedback() }
        case .ended:
            if let toneBar, let toneEmoji {
                insert(toneBar.selectedOption, of: toneEmoji)
                collection.reloadData()
            }
            fallthrough
        default:
            toneBar?.removeFromSuperview()
            toneBar = nil
        }
    }
}

extension EmojiPanelView: UICollectionViewDataSource, UICollectionViewDelegate {
    func numberOfSections(in collectionView: UICollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].emoji.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "emoji", for: indexPath)
        (cell as? EmojiCell)?.label.text = shown(sections[indexPath.section].emoji[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let emoji = sections[indexPath.section].emoji[indexPath.item]
        insert(shown(emoji), of: emoji)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        let middle = CGPoint(x: scrollView.contentOffset.x + bounds.width * 0.3, y: 10)
        if let index = collection.indexPathForItem(at: middle), index.section != selectedTab {
            select(tab: index.section)
        }
    }
}

private final class EmojiCell: UICollectionViewCell {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 31)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }

    override var accessibilityLabel: String? {
        get { label.text }
        set {}
    }

    override var isHighlighted: Bool {
        didSet { label.transform = isHighlighted ? CGAffineTransform(scaleX: 1.18, y: 1.18) : .identity }
    }
}
