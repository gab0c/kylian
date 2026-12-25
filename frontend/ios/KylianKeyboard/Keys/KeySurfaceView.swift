import UIKit

/// The keys. One view follows every finger, because separate buttons lose letters when the
/// next key is touched before the last one is let go.
final class KeySurfaceView: UIView {
    struct State: Equatable {
        var page: KeyPage = .letters
        var shift: Typist.Shift = .off
        var field: KeyboardField = .text
        var returnKey = ReturnKeyStyle(.default)
        var isReturnEnabled = true
        var showsGlobe = false
        var isDark = false
        var metrics: KeyLayout.Metrics = .portrait
    }

    struct Actions {
        var character: (String) -> Void = { _ in }
        var space: () -> Void = {}
        var newline: () -> Void = {}
        var delete: () -> Void = {}
        var deleteWord: () -> Void = {}
        var shiftDown: () -> Void = {}
        var shiftUp: () -> Void = {}
        var page: (KeyPage) -> Void = { _ in }
        var emoji: () -> Void = {}
        var moveCursor: (Int) -> Void = { _ in }
        var globe: (UIButton, UIEvent) -> Void = { _, _ in }
        /// A key went down: click and vibrate.
        var feedback: () -> Void = {}
        /// The highlight moved to another accent, or the trackpad took over.
        var tick: () -> Void = {}
    }

    var actions = Actions()
    var state = State() {
        didSet { if state != oldValue { rebuild() } }
    }
    /// How far a bubble may reach above the keys.
    var headroom: CGFloat = 48

    private final class Press {
        var key: PlacedKey
        let start: CGPoint
        var timer: Timer?
        var bar: AlternativesBar?
        var barStart: CGFloat = 0
        var isTrackpad = false
        var trackpadX: CGFloat = 0
        /// The page to go back to when a finger slides from 123 to a key.
        var slidFrom: KeyPage?

        init(key: PlacedKey, start: CGPoint) {
            self.key = key
            self.start = start
        }
    }

    private static let holdDelay: TimeInterval = 0.42
    private static let repeatDelay: TimeInterval = 0.45
    private static let pointsPerCharacter: CGFloat = 9

    private var layoutPlan: KeyLayout?
    private var keyViews: [KeyView] = []
    private var presses: [UITouch: Press] = [:]
    private let bubble = KeyBubble()
    private var bubbleHide: Timer?
    private let globeButton = UIButton(type: .custom)
    private var builtWidth: CGFloat = 0

    private var colors: KeyColors { state.isDark ? .dark : .light }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        clipsToBounds = false
        bubble.isHidden = true
        globeButton.isHidden = true
        globeButton.accessibilityLabel = "Next keyboard"
        // iOS needs a real button here to offer its list of keyboards on a long press.
        globeButton.addTarget(self, action: #selector(globeTouched(_:with:)), for: .allTouchEvents)
        addSubview(globeButton)
        addSubview(bubble)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != builtWidth { rebuild() }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { forgetPresses() }
    }

    private func rebuild() {
        guard bounds.width > 0 else { return }
        builtWidth = bounds.width
        let layout = KeyLayout(
            page: state.page, field: state.field, width: bounds.width, metrics: state.metrics,
            showsGlobe: state.showsGlobe, decimalSeparator: Locale.current.decimalSeparator ?? "."
        )
        layoutPlan = layout
        while keyViews.count < layout.keys.count {
            let view = KeyView()
            insertSubview(view, belowSubview: globeButton)
            keyViews.append(view)
        }
        for (index, view) in keyViews.enumerated() {
            view.isHidden = index >= layout.keys.count
            guard index < layout.keys.count else { continue }
            view.frame = layout.keys[index].frame
            view.show(layout.keys[index].key, state: state, colors: colors)
        }
        let globe = layout.keys.first { $0.key == .globe }
        globeButton.isHidden = globe == nil
        globeButton.frame = globe?.frame ?? .zero
        for press in presses.values { highlight(press, true) }
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            // Typing fast, the next finger lands before the last one lifts. The first letter
            // has to come first.
            for (other, press) in presses where press.key.key.character != nil || press.key.key == .space {
                finish(press)
                presses[other] = nil
            }
            let point = touch.location(in: self)
            guard let key = layoutPlan?.key(at: point) else { continue }
            let press = Press(key: key, start: point)
            presses[touch] = press
            actions.feedback()
            begin(press)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = presses[touch] else { continue }
            move(press, to: touch.location(in: self))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = presses.removeValue(forKey: touch) else { continue }
            finish(press, at: touch.location(in: self))
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = presses.removeValue(forKey: touch) else { continue }
            forget(press)
        }
    }

    private func begin(_ press: Press) {
        switch press.key.key {
        case .character:
            highlight(press, true)
            holdCharacter(press)
        case .space:
            highlight(press, true)
            press.timer = after(Self.holdDelay) { [weak self, weak press] in
                guard let self, let press else { return }
                startTrackpad(press)
            }
        case .delete:
            highlight(press, true)
            actions.delete()
            press.timer = after(Self.repeatDelay) { [weak self, weak press] in
                guard let press else { return }
                self?.repeatDelete(press, count: 0)
            }
        case .shift:
            actions.shiftDown()
            highlight(press, true)
        case .page(let page):
            press.slidFrom = state.page
            actions.page(page)
            highlight(press, true)
        case .returnKey, .emoji:
            highlight(press, true)
        case .globe:
            break
        }
    }

    private func move(_ press: Press, to point: CGPoint) {
        if press.isTrackpad {
            let steps = Int((point.x - press.trackpadX) / Self.pointsPerCharacter)
            if steps != 0 {
                press.trackpadX += CGFloat(steps) * Self.pointsPerCharacter
                actions.moveCursor(steps)
            }
            return
        }
        if let bar = press.bar {
            if bar.select(movedBy: point.x - press.barStart) { actions.tick() }
            return
        }
        // A finger may slide to the key it meant, also from 123 straight to a digit.
        guard press.key.key.character != nil || press.slidFrom != nil,
              hypot(point.x - press.start.x, point.y - press.start.y) > 8,
              let next = layoutPlan?.key(at: point), next.key.character != nil, next != press.key else { return }
        press.timer?.invalidate()
        highlight(press, false)
        press.key = next
        highlight(press, true)
        holdCharacter(press)
    }

    private func finish(_ press: Press, at point: CGPoint? = nil) {
        let bar = press.bar
        let isTrackpad = press.isTrackpad
        forget(press)
        guard !isTrackpad else { return }
        switch press.key.key {
        case .character(let character):
            actions.character(bar?.selectedOption ?? character)
            if let page = press.slidFrom { actions.page(page) }
        case .space:
            actions.space()
        case .returnKey:
            // Sliding off is how to change your mind.
            guard state.isReturnEnabled, point.map({ layoutPlan?.key(at: $0) == press.key }) ?? true else { return }
            actions.newline()
        case .emoji:
            actions.emoji()
        case .shift, .delete, .page, .globe:
            break
        }
    }

    /// Ends a press without typing anything.
    private func forget(_ press: Press) {
        press.timer?.invalidate()
        press.timer = nil
        highlight(press, false)
        press.bar?.removeFromSuperview()
        press.bar = nil
        if press.isTrackpad { fadeKeys(false) }
        if press.key.key == .shift { actions.shiftUp() }
    }

    private func forgetPresses() {
        let all = presses.values
        presses = [:]
        all.forEach(forget)
        bubble.isHidden = true
    }

    // MARK: - Holding a key

    private func after(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Timer {
        // It runs on the main run loop, so this is the main actor.
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated(work) }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func holdCharacter(_ press: Press) {
        guard let character = press.key.key.character else { return }
        let options = KeyAlternatives.forKey(character, field: state.field)
        guard options.count > 1, !state.field.isPad else { return }
        press.timer = after(Self.holdDelay) { [weak self, weak press] in
            guard let self, let press else { return }
            showAlternatives(options, for: press)
        }
    }

    private func showAlternatives(_ options: [String], for press: Press) {
        let bar = AlternativesBar(
            options: options,
            growsLeft: press.key.frame.midX > bounds.midX,
            isUppercase: state.page == .letters && state.shift != .off,
            colors: colors
        )
        hideBubble()
        addSubview(bar)
        bar.place(above: press.key.frame, in: bounds.width, top: 2 - headroom)
        press.bar = bar
        press.barStart = presses.first { $0.value === press }?.key.location(in: self).x ?? press.start.x
        actions.tick()
    }

    private func startTrackpad(_ press: Press) {
        press.isTrackpad = true
        press.trackpadX = presses.first { $0.value === press }?.key.location(in: self).x ?? press.start.x
        highlight(press, false)
        fadeKeys(true)
        actions.tick()
    }

    private func fadeKeys(_ isFaded: Bool) {
        UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.keyViews.forEach { $0.setFaded(isFaded) }
        }
    }

    /// Letter by letter at first, then whole words.
    private func repeatDelete(_ press: Press, count: Int) {
        guard press.timer != nil else { return }
        let isWord = count >= 18
        isWord ? actions.deleteWord() : actions.delete()
        press.timer = after(isWord ? 0.26 : 0.09) { [weak self, weak press] in
            guard let press else { return }
            self?.repeatDelete(press, count: count + 1)
        }
    }

    // MARK: - Appearance

    private func highlight(_ press: Press, _ isPressed: Bool) {
        // Found by place, since switching pages puts another key under the finger.
        let center = CGPoint(x: press.key.frame.midX, y: press.key.frame.midY)
        guard let index = layoutPlan?.keys.firstIndex(where: { $0.frame.contains(center) }) else { return }
        let isCharacter = press.key.key.character != nil
        let showsBubble = isCharacter && !state.field.isPad
        keyViews[index].setPressed(isPressed ? (showsBubble ? colors.pressedLetter : colors.pressedKey) : nil)
        guard showsBubble else { return }
        if isPressed, press.bar == nil {
            showBubble(for: press.key)
        } else if !isPressed {
            // Long enough to be seen, even for a very quick tap.
            bubbleHide?.invalidate()
            bubbleHide = after(0.05) { [weak self] in self?.hideBubble() }
        }
    }

    private func showBubble(for key: PlacedKey) {
        guard let character = key.key.character else { return }
        bubbleHide?.invalidate()
        let isUppercase = state.page == .letters && state.shift != .off && character.count == 1
        bubble.show(isUppercase ? character.uppercased() : character, colors: colors)
        let bottom = key.frame.minY - 2.5
        let width = max(57.5, key.frame.width + 8)
        let height = min(65.5, bottom + headroom - 1)
        bubble.frame = CGRect(
            x: min(max(key.frame.midX - width / 2, 2), bounds.width - width - 2),
            y: bottom - height, width: width, height: height
        )
        bringSubviewToFront(bubble)
        bubble.isHidden = false
    }

    private func hideBubble() {
        bubbleHide?.invalidate()
        bubble.isHidden = true
    }

    @objc private func globeTouched(_ sender: UIButton, with event: UIEvent) {
        actions.globe(sender, event)
    }
}
