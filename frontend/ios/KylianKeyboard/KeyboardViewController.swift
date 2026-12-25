import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardViewModel()
    private var height: NSLayoutConstraint?

    override func loadView() {
        view = ClickingInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        connectModel()

        let host = UIHostingController(rootView: KeyboardRootView(model: model) { [weak self] button, event in
            self?.handleInputModeList(from: button, with: event)
        })
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.safeAreaRegions = []
        addChild(host)
        view.addSubview(host.view)
        let height = view.heightAnchor.constraint(equalToConstant: model.height)
        height.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        host.didMove(toParent: self)
        self.height = height

        // The hidden web view that records has to be inside the keyboard's own view.
        model.hasFullAccess = hasFullAccess
        model.attachRecorder(to: view)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.readField() }
        // iOS calls this one on a background queue.
        requestSupplementaryLexicon { @Sendable [weak self] lexicon in
            Task { @MainActor in
                self?.model.learn(lexicon.entries.map { ($0.userInput, $0.documentText) })
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.showsGlobe = needsInputModeSwitchKey
        readField()
        model.handleAppear(hasFullAccess: hasFullAccess)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.attachRecorder(to: view)
        // Otherwise iOS holds back touches near the edges, waiting for its own swipes, and
        // the outer keys feel slow.
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.handleDisappear()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let screen = view.window?.windowScene?.screen.bounds ?? .zero
        let metrics: KeyLayout.Metrics = screen.width > screen.height ? .landscape : .portrait
        if model.metrics != metrics { model.metrics = metrics }
        if height?.constant != model.height { height?.constant = model.height }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        readField()
        model.typist.textChanged()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        model.typist.textChanged()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        model.handleMemoryWarning()
    }

    /// Follows what the text field asks for: its keys, its return key and its colours.
    private func readField() {
        let proxy = textDocumentProxy
        let isDark = switch proxy.keyboardAppearance ?? .default {
        case .dark: true
        case .light: false
        default: traitCollection.userInterfaceStyle == .dark
        }
        model.update(
            field: KeyboardField(proxy.keyboardType ?? .default),
            startsWithNumbers: proxy.keyboardType == .numbersAndPunctuation,
            returnKey: ReturnKeyStyle(proxy.returnKeyType ?? .default),
            isReturnEnabled: proxy.enablesReturnKeyAutomatically != true || proxy.hasText,
            isDark: isDark
        )
    }

    /// A keyboard can't open another one by name, only "the next one", and iOS then prefers one
    /// with letters. So Apple's emoji keyboard is next only when it is the only other one.
    private var isAppleEmojiNext: Bool {
        let languages = UITextInputMode.activeInputModes.compactMap(\.primaryLanguage).filter { $0 != "dictation" }
        return languages.count == 2 && languages.contains("emoji")
    }

    private func connectModel() {
        model.typist.target = self
        model.onAdvanceKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        model.onOpenAppleEmoji = { [weak self] in
            guard let self, isAppleEmojiNext else { return false }
            advanceToNextInputMode()
            return true
        }
        model.onMoveCursor = { [weak self] in self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: $0) }
        model.onKeyDown = { UIDevice.current.playInputClick() }
    }
}

extension KeyboardViewController: TypingTarget {
    var textBeforeCursor: String { textDocumentProxy.documentContextBeforeInput ?? "" }
    var textAfterCursor: String { textDocumentProxy.documentContextAfterInput ?? "" }
    func insertText(_ text: String) { textDocumentProxy.insertText(text) }
    func deleteBackward() { textDocumentProxy.deleteBackward() }

    var typingTraits: TypingTraits {
        let proxy = textDocumentProxy
        let isAddress = [.emailAddress, .URL].contains(proxy.keyboardType)
        return TypingTraits(
            capitalization: proxy.autocapitalizationType ?? .sentences,
            corrects: SharedStore.shared.autoCorrect && proxy.autocorrectionType != .no
                && proxy.spellCheckingType != .no && !isAddress && proxy.isSecureTextEntry != true,
            smartQuotes: proxy.smartQuotesType != .no && !isAddress,
            smartDashes: proxy.smartDashesType != .no && !isAddress
        )
    }
}

extension KeyboardField {
    init(_ type: UIKeyboardType) {
        self = switch type {
        case .emailAddress: .email
        case .URL: .url
        case .webSearch: .webSearch
        case .twitter: .social
        case .numberPad, .phonePad, .asciiCapableNumberPad: .numberPad
        case .decimalPad: .decimalPad
        default: .text
        }
    }
}

/// Lets iOS play its key click, which follows the user's sound settings.
private final class ClickingInputView: UIInputView, UIInputViewAudioFeedback {
    override init(frame: CGRect, inputViewStyle: UIInputView.Style) {
        super.init(frame: frame, inputViewStyle: inputViewStyle)
        allowsSelfSizing = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var enableInputClicksWhenVisible: Bool { true }
}
