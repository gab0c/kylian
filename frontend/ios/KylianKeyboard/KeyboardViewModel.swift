import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class KeyboardViewModel {
    /// What happens to the words once they are recognised.
    enum Purpose: Equatable {
        case dictate
        case compose
    }

    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case transcribing
        case composing
        /// Something the user should know, that needs nothing from them.
        case notice(String)
        case error(message: String, recovery: Recovery)
    }

    enum Recovery: Equatable {
        case tryAgain
        case openMicSetup
        case openSettings
        case openFallbackDictation

        /// The screen of the Kylian app that fixes it.
        var appScreen: String? {
            switch self {
            case .tryAgain: nil
            case .openMicSetup: "setup-mic"
            case .openSettings: "settings"
            case .openFallbackDictation: "dictate"
            }
        }
    }

    enum ServerStatus: Equatable {
        case unknown
        case connected
        case unreachable
    }

    private(set) var phase: Phase = .idle
    private(set) var purpose: Purpose = .dictate
    private(set) var serverStatus: ServerStatus = .unknown
    private(set) var bands = [Float](repeating: 0, count: SpeechSpectrum.bandCount)
    private(set) var elapsedSeconds = 0
    private(set) var canUndo = false
    private(set) var mode: TranscriptionMode = SharedStore.shared.mode
    private(set) var holdDictate = SharedStore.shared.holdDictate
    private(set) var holdCompose = SharedStore.shared.holdCompose
    private(set) var showsEmoji = false
    var hasFullAccess = false

    // What the text field asked for.
    private(set) var field: KeyboardField = .text
    private(set) var returnKey = ReturnKeyStyle(.default)
    private(set) var isReturnEnabled = true
    private(set) var isDark = false
    var showsGlobe = false
    var metrics: KeyLayout.Metrics = .portrait

    let typist = Typist()

    @ObservationIgnored var onAdvanceKeyboard: () -> Void = {}
    /// Switches to Apple's emoji keyboard. False when iOS would open another keyboard instead.
    @ObservationIgnored var onOpenAppleEmoji: () -> Bool = { false }
    @ObservationIgnored var onMoveCursor: (Int) -> Void = { _ in }
    @ObservationIgnored var onKeyDown: () -> Void = {}

    private let recorder = WebViewAudioRecorder()
    private let composer = Composer()
    private var spectrum = SpeechSpectrum()
    private var session: DictationSession?
    private var composeCheck: Task<[(node: TranscriptionNode, status: ComposeStatus)], Never>?
    private var work: Task<Void, Never>?
    private var elapsedTimer: Timer?
    private var messageReset: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var lastHealthCheckAt: Date?
    private var recordingStartedAt: Date?
    private var lastInsertion = ""
    private var emojiCatalog: EmojiCatalog?

    init() {
        configureRecorder()
        typist.onRejectedCorrection = { SharedStore.shared.ignoredCorrections.append($0.lowercased()) }
    }

    /// Everything but the profile makes room while the pill has something to show.
    var isPillExpanded: Bool { phase != .idle }

    var height: CGFloat { KeyboardToolbar.height + metrics.height }

    var surface: KeySurfaceView.State {
        KeySurfaceView.State(
            page: typist.page, shift: typist.shift, field: field, returnKey: returnKey,
            isReturnEnabled: isReturnEnabled, showsGlobe: showsGlobe, isDark: isDark, metrics: metrics
        )
    }

    // MARK: - The keyboard comes and goes

    func attachRecorder(to view: UIView) {
        SharedStore.shared.reload()
        recorder.attach(to: view, prewarm: hasFullAccess && SharedStore.shared.prewarmWebView)
    }

    func handleAppear(hasFullAccess: Bool) {
        self.hasFullAccess = hasFullAccess
        let store = SharedStore.shared
        store.reload()
        mode = store.mode
        holdDictate = store.holdDictate
        holdCompose = store.holdCompose
        showsEmoji = false
        prepareCorrector()

        if hasFullAccess, store.prewarmWebView { recorder.prewarm() }
        // Text dictated in the app, when recording in the keyboard didn't work.
        if let text = store.consumePendingHandoffText() { insert(text) }
        if hasFullAccess { refreshHealthIfNeeded() }
    }

    func handleDisappear() {
        cancel(silently: true)
    }

    func handleMemoryWarning() {
        if phase == .idle { recorder.teardown() }
        if !showsEmoji { emojiCatalog = nil }
    }

    func update(
        field: KeyboardField, startsWithNumbers: Bool, returnKey: ReturnKeyStyle, isReturnEnabled: Bool, isDark: Bool
    ) {
        if self.field != field || self.returnKey != returnKey {
            self.field = field
            self.returnKey = returnKey
            typist.startOver(on: startsWithNumbers ? .numbers : .letters)
        }
        if self.isReturnEnabled != isReturnEnabled { self.isReturnEnabled = isReturnEnabled }
        if self.isDark != isDark { self.isDark = isDark }
    }

    // MARK: - Typing

    var keyActions: KeySurfaceView.Actions {
        func typing(_ action: @escaping (Typist) -> Void) -> () -> Void {
            { [weak self] in
                guard let self else { return }
                action(typist)
                forgetInsertion()
            }
        }
        return KeySurfaceView.Actions(
            character: { [weak self] character in
                self?.typist.type(character)
                self?.forgetInsertion()
            },
            space: typing { $0.space() },
            newline: typing { $0.newline() },
            delete: typing { $0.delete() },
            deleteWord: typing { $0.deleteWord() },
            shiftDown: { [weak self] in self?.typist.shiftDown() },
            shiftUp: { [weak self] in self?.typist.shiftUp() },
            page: { [weak self] in self?.typist.show($0) },
            emoji: { [weak self] in self?.openEmoji() },
            moveCursor: { [weak self] in
                self?.onMoveCursor($0)
                self?.forgetInsertion()
            },
            feedback: { [weak self] in self?.keyDown() },
            tick: { HapticFeedback.keyTap() }
        )
    }

    private func keyDown() {
        onKeyDown()
        HapticFeedback.keyTap()
    }

    private func prepareCorrector() {
        let store = SharedStore.shared
        var corrector = typist.corrector ?? WordCorrector(speller: SystemSpeller())
        corrector.knownWords.formUnion(store.ignoredCorrections)
        for entry in store.dictionary {
            corrector.knownWords.formUnion(entry.replacement.lowercased().split(separator: " ").map(String.init))
        }
        typist.corrector = corrector
        typist.isEnglish = Locale.preferredLanguages.first?.hasPrefix("en") ?? true
    }

    /// The user's contacts and text replacements, from iOS.
    func learn(_ lexicon: [(input: String, text: String)]) {
        for (input, text) in lexicon {
            if input.lowercased() == text.lowercased() {
                typist.corrector?.knownWords.formUnion(text.lowercased().split(separator: " ").map(String.init))
            } else {
                typist.corrector?.replacements[input.lowercased()] = text
            }
        }
    }

    // MARK: - Emoji

    private func openEmoji() {
        if !onOpenAppleEmoji() { showsEmoji = true }
    }

    func makeEmojiPanel() -> EmojiPanelView {
        let catalog = emojiCatalog ?? .bundled()
        emojiCatalog = catalog
        let store = SharedStore.shared
        let history = store.emojiHistory.flatMap { try? JSONDecoder().decode(EmojiHistory.self, from: $0) }
        let panel = EmojiPanelView(catalog: catalog, history: history ?? EmojiHistory()) {
            store.emojiHistory = try? JSONEncoder().encode($0)
        }
        panel.actions = EmojiPanelView.Actions(
            insert: { [weak self] in
                self?.typist.insertVerbatim($0)
                self?.forgetInsertion()
            },
            delete: { [weak self] in
                self?.typist.delete()
                self?.forgetInsertion()
            },
            close: { [weak self] in self?.showsEmoji = false },
            feedback: { [weak self] in self?.keyDown() }
        )
        return panel
    }

    // MARK: - Toolbar

    func select(_ mode: TranscriptionMode) {
        HapticFeedback.keyTap()
        self.mode = mode
        SharedStore.shared.mode = mode
    }

    func performHold(_ action: HoldAction) {
        guard action != .nothing else { return }
        HapticFeedback.startListening()
        switch action {
        case .emoji: showsEmoji ? showsEmoji = false : openEmoji()
        case .undo: undo()
        case .nextStyle: select(mode.next)
        case .nextKeyboard: onAdvanceKeyboard()
        case .nothing: break
        }
    }

    func dismissMessage() {
        messageReset?.cancel()
        phase = .idle
    }

    func undo() {
        guard canUndo, let target = typist.target else { return }
        HapticFeedback.keyTap()
        // iOS shows only the text near the cursor. If that isn't what was inserted, the cursor
        // moved, and deleting would take something else.
        let before = target.textBeforeCursor
        if before.isEmpty || before.hasSuffix(lastInsertion) || lastInsertion.hasSuffix(before) {
            for _ in 0..<lastInsertion.count { target.deleteBackward() }
        }
        forgetInsertion()
        typist.textChanged()
    }

    private func forgetInsertion() {
        guard canUndo else { return }
        canUndo = false
        lastInsertion = ""
    }

    private func insert(_ text: String) {
        guard let target = typist.target else { return }
        target.insertText(text)
        lastInsertion = text
        canUndo = true
        HapticFeedback.inserted()
        typist.textChanged()
    }

    // MARK: - Recording

    func start(_ purpose: Purpose) {
        guard hasFullAccess else {
            HapticFeedback.error()
            phase = .error(
                message: "Turn on Allow Full Access in Settings → Keyboards → Kylian.",
                recovery: .openSettings
            )
            return
        }
        switch phase {
        case .idle, .notice, .error: break
        case .starting, .recording, .transcribing, .composing: return
        }

        messageReset?.cancel()
        let store = SharedStore.shared
        store.reload()
        mode = store.mode
        self.purpose = purpose
        elapsedSeconds = 0
        recordingStartedAt = nil
        spectrum = SpeechSpectrum()
        bands = [Float](repeating: 0, count: SpeechSpectrum.bandCount)
        phase = .starting
        // Only says the tap was seen. The one that means "speak" comes with the first sound.
        HapticFeedback.keyTap()

        let nodes = store.usableNodes
        let session = DictationSession(
            nodes: nodes,
            options: purpose == .dictate
                ? DictationOptions(
                    mode: mode, dictionary: store.dictionary,
                    context: typist.target.map { String($0.textBeforeCursor.suffix(80)) },
                    smartSpacing: store.smartSpacing
                )
                // The request is read by a model, so it doesn't have to fit the text around it.
                : DictationOptions(mode: .formal, dictionary: store.dictionary, context: nil, smartSpacing: false),
            useStreaming: store.useStreamingWebSocket
        )
        self.session = session
        Task { await session.open() }
        if purpose == .compose {
            composeCheck = Task { [composer] in
                let checked = await composer.check(nodes)
                if checked.first(where: { $0.status == .ready })?.node.kind == .thisDevice { OnDeviceWriter.prewarm() }
                return checked
            }
        }
        recorder.startRecording()
    }

    func finish() {
        guard phase == .recording, let session else { return }
        stopElapsedTimer()
        HapticFeedback.stopListening()
        let (pcm, duration) = recorder.stopRecording()
        self.session = nil

        guard pcm.count >= 640 else {
            Task { await session.cancel() }
            show("Too short. Try speaking a little longer.")
            return
        }
        phase = .transcribing
        let purpose = purpose, mode = purpose == .compose ? TranscriptionMode.formal : mode
        let check = composeCheck
        work = Task {
            do {
                let response = try await session.finish()
                try Task.checkCancellation()
                serverStatus = .connected
                let spoken = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !spoken.isEmpty else { return show("Didn't catch any speech.") }

                var record = DictationRecord(
                    text: spoken, rawText: response.rawText,
                    durationSeconds: max(duration, response.durationSeconds),
                    inferenceMs: response.inferenceMs, mode: mode,
                    source: "Keyboard", nodeName: response.nodeName
                )
                guard purpose == .compose else {
                    SharedStore.shared.appendHistory(record)
                    phase = .idle
                    let needsSpace = SharedStore.shared.autoTrailingSpace && response.text.last?.isWhitespace != true
                    insert(needsSpace ? response.text + " " : response.text)
                    return
                }

                phase = .composing
                do {
                    let result = try await composer.compose(spoken, using: await check?.value ?? [])
                    try Task.checkCancellation()
                    record.text = result.text
                    record.rawText = spoken
                    record.nodeName = result.nodeName
                    record.isComposed = true
                    SharedStore.shared.appendHistory(record)
                    phase = .idle
                    insert(spaced(result.text))
                } catch let error as ComposeError {
                    // What they said is still worth having.
                    try Task.checkCancellation()
                    SharedStore.shared.appendHistory(record)
                    insert(spaced(spoken))
                    show("\(error.localizedDescription). Typed your words instead.", for: 5)
                }
            } catch {
                guard !Task.isCancelled else { return }
                HapticFeedback.error()
                switch error as? ParakeetError {
                case .serverUnreachable, .noNodeAnswered, .phoneNotReady: serverStatus = .unreachable
                default: break
                }
                phase = .error(
                    message: error.localizedDescription,
                    recovery: error is ParakeetError ? .openSettings : .tryAgain
                )
            }
        }
    }

    func cancel(silently: Bool = false) {
        messageReset?.cancel()
        work?.cancel()
        composeCheck?.cancel()
        stopElapsedTimer()
        recorder.cancelRecording()
        if let session { Task { await session.cancel() } }
        session = nil
        if !silently { HapticFeedback.keyTap() }
        phase = .idle
    }

    /// Composed text keeps its own capitals, so it only needs a space when it follows a word.
    private func spaced(_ text: String) -> String {
        guard let last = typist.target?.textBeforeCursor.last, !last.isWhitespace, !"([\"“‘/".contains(last) else {
            return text
        }
        return " " + text
    }

    private func show(_ message: String, for seconds: Double = 2.4) {
        phase = .notice(message)
        messageReset?.cancel()
        messageReset = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, case .notice = phase else { return }
            phase = .idle
        }
    }

    private func configureRecorder() {
        recorder.onRecordingLive = { [weak self] _ in self?.recordingIsLive() }
        recorder.onPCMChunk = { [weak self] chunk, _ in
            guard let self else { return }
            recordingIsLive()
            bands = spectrum.add(chunk)
            if let session { Task { await session.appendPCMChunk(chunk) } }
        }
        recorder.onError = { [weak self] error in
            guard let self else { return }
            stopElapsedTimer()
            composeCheck?.cancel()
            if let session { Task { await session.cancel() } }
            session = nil
            HapticFeedback.error()
            phase = switch error {
            case .permissionDenied:
                .error(message: "Allow the microphone once in the Kylian app.", recovery: .openMicSetup)
            case .startTimedOut, .micUnavailable, .webViewNotAttached:
                .error(message: error.localizedDescription, recovery: .openFallbackDictation)
            }
        }
    }

    private func recordingIsLive() {
        guard phase == .starting else { return }
        phase = .recording
        let started = Date()
        recordingStartedAt = started
        HapticFeedback.startListening()
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .recording else { return }
                let seconds = Int(Date().timeIntervalSince(started))
                if self.elapsedSeconds != seconds { self.elapsedSeconds = seconds }
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    private func refreshHealthIfNeeded() {
        if let lastHealthCheckAt, Date().timeIntervalSince(lastHealthCheckAt) < 25 { return }
        lastHealthCheckAt = Date()
        healthTask?.cancel()
        let nodes = SharedStore.shared.usableNodes
        // Checking now also means a dictation started in the next moments needs no check.
        healthTask = Task {
            let best = await NodeDirectory.shared.best(of: nodes, ignoringRecentChecks: true)
            guard !Task.isCancelled else { return }
            serverStatus = best == nil ? .unreachable : .connected
            if let best, best.kind == .thisDevice { await OnDeviceSpeech.prewarm(language: best.language) }
        }
    }
}
