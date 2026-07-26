import Combine
import Foundation

@MainActor
protocol DictationSettingsProviding: AnyObject {
    var activeProfileID: String { get }
    var cleanupEnabled: Bool { get }
}

protocol MonotonicTimeProviding {
    var now: TimeInterval { get }
}

struct SystemMonotonicTime: MonotonicTimeProviding {
    var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}

@MainActor
final class DictationCoordinator: ObservableObject {
    @Published private(set) var state: DictationState = .idle
    var onHistoryChanged: (() -> Void)?

    private enum ReleaseDecision {
        case ignore
        case submit
    }

    private struct SessionSettings {
        let profileID: String
        let cleanupEnabled: Bool
    }

    private let audio: any AudioCapturing
    private let api: any DictationAPIClient
    private let targetCapture: any ActiveTargetCapturing
    private let textDelivery: any TextDelivering
    private let settings: any DictationSettingsProviding
    private let pill: any PillPresenting
    private let clock: any MonotonicTimeProviding
    private let shortPressThreshold: TimeInterval
    private let automaticallyDismissesTerminalStates: Bool

    private var sessionID: UUID?
    private var sessionStartedAt: TimeInterval?
    private var sessionSettings: SessionSettings?
    private var target: CapturedTextTarget?
    private var recordingURL: URL?
    private var releaseDecision: ReleaseDecision?
    private var cancellationRequested = false
    private var keyIsHeld = false
    private var submissionStarted = false
    private var levels = Array(repeating: 0.0, count: 18)
    private var meterTask: Task<Void, Never>?
    private var dismissalTask: Task<Void, Never>?

    init(
        audio: any AudioCapturing,
        api: any DictationAPIClient,
        targetCapture: any ActiveTargetCapturing,
        textDelivery: any TextDelivering,
        settings: any DictationSettingsProviding,
        pill: any PillPresenting,
        clock: any MonotonicTimeProviding = SystemMonotonicTime(),
        shortPressThreshold: TimeInterval = 0.2,
        automaticallyDismissesTerminalStates: Bool = true
    ) {
        self.audio = audio
        self.api = api
        self.targetCapture = targetCapture
        self.textDelivery = textDelivery
        self.settings = settings
        self.pill = pill
        self.clock = clock
        self.shortPressThreshold = shortPressThreshold
        self.automaticallyDismissesTerminalStates = automaticallyDismissesTerminalStates
    }

    func handleShortcutEvent(_ event: GlobalShortcutEvent) {
        switch event {
        case .pressed:
            _ = beginShortcutPress()
        case .released:
            _ = beginShortcutRelease()
        case .cancelled:
            _ = beginCancellation()
        }
    }

    func shortcutPressed() async {
        guard let task = beginShortcutPress() else {
            return
        }
        await task.value
    }

    func shortcutReleased() async {
        guard let task = beginShortcutRelease() else {
            return
        }
        await task.value
    }

    func cancel() async {
        guard let task = beginCancellation() else {
            return
        }
        await task.value
    }

    private func beginShortcutPress() -> Task<Void, Never>? {
        guard sessionID == nil, state == .idle, !keyIsHeld else {
            return nil
        }

        dismissalTask?.cancel()
        let id = UUID()
        sessionID = id
        sessionStartedAt = clock.now
        sessionSettings = SessionSettings(
            profileID: settings.activeProfileID,
            cleanupEnabled: settings.cleanupEnabled
        )
        target = targetCapture.captureTarget()
        releaseDecision = nil
        cancellationRequested = false
        submissionStarted = false
        keyIsHeld = true
        levels = Array(repeating: 0.0, count: 18)

        return Task { [weak self] in
            await self?.completeShortcutPress(sessionID: id)
        }
    }

    private func completeShortcutPress(sessionID id: UUID) async {
        guard sessionID == id, !cancellationRequested else {
            return
        }

        do {
            let url = try await audio.start()
            guard sessionID == id else {
                await audio.cancel()
                return
            }
            guard !cancellationRequested else {
                // beginCancellation() already owns the in-flight cleanup.
                // Calling cancel concurrently can race single-continuation
                // audio recorders while they are stopping.
                return
            }

            recordingURL = url
            if let releaseDecision {
                await apply(releaseDecision, sessionID: id)
            } else if keyIsHeld {
                transition(
                    to: .recording(
                        RecordingFeedback(elapsed: elapsedTime, levels: levels)
                    )
                )
                startMetering(sessionID: id)
            } else {
                await cancelSession(showCancelled: false)
            }
        } catch is CancellationError {
            guard sessionID == id, !cancellationRequested else {
                return
            }
            await cancelSession(showCancelled: false)
        } catch {
            guard sessionID == id, !cancellationRequested else {
                return
            }
            await audio.cancel()
            guard sessionID == id, !cancellationRequested else {
                return
            }
            if releaseDecision == .ignore {
                clearSession()
                transition(to: .idle)
                return
            }
            clearSession()
            showTerminal(.fatalFailure(DictationClientError.failureMessage(for: error)), duration: 3)
        }
    }

    private func beginShortcutRelease() -> Task<Void, Never>? {
        guard keyIsHeld, let id = sessionID, sessionStartedAt != nil else {
            return nil
        }

        keyIsHeld = false
        let decision: ReleaseDecision = elapsedTime < shortPressThreshold ? .ignore : .submit
        guard recordingURL != nil else {
            releaseDecision = decision
            return nil
        }

        return Task { [weak self] in
            await self?.apply(decision, sessionID: id)
        }
    }

    private func beginCancellation() -> Task<Void, Never>? {
        guard sessionID != nil, !cancellationRequested else {
            return nil
        }
        cancellationRequested = true
        return Task { [weak self] in
            await self?.cancelSession(showCancelled: true)
        }
    }

    private func apply(_ decision: ReleaseDecision, sessionID: UUID) async {
        guard self.sessionID == sessionID else {
            return
        }

        switch decision {
        case .ignore:
            await cancelSession(showCancelled: false)
        case .submit:
            await finishRecordingAndSubmit(sessionID: sessionID)
        }
    }

    private func finishRecordingAndSubmit(sessionID: UUID) async {
        guard self.sessionID == sessionID,
              !submissionStarted,
              let target,
              let sessionSettings else {
            return
        }

        submissionStarted = true
        stopMetering()

        let audioURL: URL
        do {
            audioURL = try await audio.stop()
        } catch {
            await audio.cancel()
            clearSession()
            showTerminal(.fatalFailure(DictationClientError.failureMessage(for: error)), duration: 3)
            return
        }

        recordingURL = nil
        transition(to: .processing)
        var audioWasDiscarded = false
        defer {
            if !audioWasDiscarded {
                audio.discard(audioURL)
            }
            clearSession()
        }

        do {
            let response = try await api.dictate(
                audioURL: audioURL,
                profile: sessionSettings.profileID,
                language: "en",
                rewrite: sessionSettings.cleanupEnabled
            )
            audio.discard(audioURL)
            audioWasDiscarded = true
            let delivery = await textDelivery.deliver(response.finalText, to: target)

            // Delivery reporting is recovery metadata. It must never invalidate
            // text that was already inserted or placed on the clipboard.
            _ = try? await api.updateDelivery(id: response.id, status: delivery.deliveryStatus)
            onHistoryChanged?()

            switch delivery {
            case .copiedToClipboard:
                showTerminal(.copiedToClipboard, duration: 2)
            case .inserted where response.cleanupStatus == .failed:
                showTerminal(.usedRawTranscription, duration: 2)
            case .inserted:
                showTerminal(.inserted, duration: 1.2)
            }
        } catch {
            showTerminal(.fatalFailure(DictationClientError.failureMessage(for: error)), duration: 3)
        }
    }

    private func cancelSession(showCancelled: Bool) async {
        stopMetering()
        keyIsHeld = false
        await audio.cancel()
        clearSession()

        if showCancelled {
            showTerminal(.cancelled, duration: 0.6)
        } else {
            transition(to: .idle)
        }
    }

    private func clearSession() {
        stopMetering()
        sessionID = nil
        sessionStartedAt = nil
        sessionSettings = nil
        target = nil
        recordingURL = nil
        releaseDecision = nil
        cancellationRequested = false
        keyIsHeld = false
        submissionStarted = false
    }

    private func startMetering(sessionID: UUID) {
        stopMetering()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return
                }
                guard let self, self.sessionID == sessionID, self.keyIsHeld else {
                    return
                }

                self.levels.append(self.audio.level)
                if self.levels.count > 18 {
                    self.levels.removeFirst(self.levels.count - 18)
                }
                self.transition(
                    to: .recording(
                        RecordingFeedback(elapsed: self.elapsedTime, levels: self.levels)
                    )
                )
            }
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
    }

    private var elapsedTime: TimeInterval {
        guard let sessionStartedAt else {
            return 0
        }
        return max(clock.now - sessionStartedAt, 0)
    }

    private func transition(to state: DictationState) {
        self.state = state
        pill.present(state)
    }

    private func showTerminal(_ state: DictationState, duration: TimeInterval) {
        transition(to: state)
        guard automaticallyDismissesTerminalStates else {
            return
        }

        dismissalTask?.cancel()
        dismissalTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(duration))
            } catch {
                return
            }
            guard let self, self.state == state else {
                return
            }
            self.transition(to: .idle)
        }
    }
}
