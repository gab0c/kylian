import UIKit

/// Opens Apple's emoji keyboard, which has the user's real recents, search and stickers.
///
/// A keyboard can't name the one it wants. It can ask for the next one, which is never Emoji
/// while the user also has one with letters, or for the globe key's menu, which follows a
/// finger. So this asks for the menu with a made-up finger that lifts on Emoji. If iOS changes
/// the menu, this could open the wrong keyboard, so it only runs where that was tested, and
/// Kylian's own panel is there for the rest.
@MainActor
enum AppleEmojiKeyboard {
    /// - Returns: false when it can't be opened from here. When it does open, the task this runs in
    ///   should be cancelled as the keyboard goes away.
    static func open(from keyboard: UIInputViewController, isPortrait: Bool) async -> Bool {
        let languages = UITextInputMode.activeInputModes.compactMap(\.primaryLanguage).filter { $0 != "dictation" }
        guard languages.contains("emoji") else { return false }
        if languages.count == 2 {
            keyboard.advanceToNextInputMode()
            return true
        }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == GlobeMenu.measuredOn, isPortrait,
              UIDevice.current.userInterfaceIdiom == .phone,
              listsEmoji(for: keyboard.textDocumentProxy.keyboardType ?? .default),
              let distance = GlobeMenu.distanceToEmoji(in: languages) else { return false }
        await becomeLastUsed(keyboard)
        await pickEmoji(from: keyboard, distance: distance)
        try? await Task.sleep(for: .seconds(1))
        return Task.isCancelled
    }

    /// Other fields leave Emoji out of the menu, which would put another keyboard in its place.
    private static func listsEmoji(for type: UIKeyboardType) -> Bool {
        [.default, .emailAddress, .URL, .webSearch, .twitter].contains(type)
    }

    /// Apple's ABC key goes to the last used keyboard. A keyboard only counts as used after two
    /// seconds or once it types, so without this a quick second visit wouldn't come back here.
    private static func becomeLastUsed(_ keyboard: UIInputViewController) async {
        // Typing nothing would still replace a selection.
        guard (keyboard.textDocumentProxy.selectedText ?? "").isEmpty else { return }
        keyboard.textDocumentProxy.insertText("")
        await letIOSCatchUp()
    }

    private static func pickEmoji(from keyboard: UIInputViewController, distance: CGFloat) async {
        guard let view = keyboard.view else { return }
        // The menu opens above this. Far below the screen, so that it isn't seen.
        let key = UIView(frame: CGRect(x: 68, y: view.bounds.height + 860, width: 20, height: 20))
        key.isUserInteractionEnabled = false
        view.addSubview(key)
        defer { key.removeFromSuperview() }

        let finger = Finger(in: view, at: CGPoint(x: key.frame.midX, y: key.frame.midY))
        let event = FingerEvent(finger)
        keyboard.handleInputModeList(from: key, with: event)
        finger.move(to: CGPoint(x: key.frame.midX, y: key.frame.minY - distance))
        keyboard.handleInputModeList(from: key, with: event)
        await letIOSCatchUp()
        finger.lift()
        keyboard.handleInputModeList(from: key, with: event)
    }

    /// iOS only sees the last of what happens at once.
    private static func letIOSCatchUp() async {
        try? await Task.sleep(for: .milliseconds(20))
    }
}

private final class Finger: UITouch {
    private weak var surface: UIView?
    private var point: CGPoint
    private var currentPhase = UITouch.Phase.began
    private let start = ProcessInfo.processInfo.systemUptime

    init(in surface: UIView, at point: CGPoint) {
        self.surface = surface
        self.point = point
        super.init()
    }

    func move(to point: CGPoint) {
        self.point = point
        currentPhase = .moved
    }

    func lift() { currentPhase = .ended }

    override var phase: UITouch.Phase { currentPhase }
    override var timestamp: TimeInterval { start }
    override func location(in view: UIView?) -> CGPoint { surface?.convert(point, to: view) ?? point }
}

private final class FingerEvent: UIEvent {
    private let finger: Finger

    init(_ finger: Finger) {
        self.finger = finger
        super.init()
    }

    override var allTouches: Set<UITouch>? { [finger] }
    override func touches(for view: UIView) -> Set<UITouch>? { [finger] }
}
