import Foundation
import Testing
@testable import Kylian

@MainActor
@Suite
struct DictationCoordinatorTests {
    @Test
    func repeatedKeyDownStartsOnlyOneRecording() async {
        let fixture = Fixture()

        await fixture.coordinator.shortcutPressed()
        await fixture.coordinator.shortcutPressed()

        #expect(fixture.audio.startCount == 1)
        guard case .recording = fixture.coordinator.state else {
            Issue.record("Expected recording state")
            return
        }
    }

    @Test
    func escapeCancelsWithoutSubmission() async {
        let fixture = Fixture()
        await fixture.coordinator.shortcutPressed()

        await fixture.coordinator.cancel()

        #expect(fixture.audio.cancelCount == 1)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.coordinator.state == .cancelled)
    }

    @Test
    func backToBackShortcutEventsCannotDropEscapeCancellation() async {
        let fixture = Fixture()

        fixture.coordinator.handleShortcutEvent(.pressed)
        fixture.coordinator.handleShortcutEvent(.cancelled)
        await waitUntil {
            fixture.coordinator.state == .cancelled
        }

        #expect(fixture.audio.startCount == 0)
        #expect(fixture.audio.cancelCount == 1)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.historyChangeCount == 0)
    }

    @Test
    func shortPressIsSilentlyIgnored() async {
        let fixture = Fixture()
        fixture.clock.now = 10
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 10.19

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.audio.cancelCount == 1)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.coordinator.state == .idle)
    }

    @Test
    func backToBackShortcutEventsPreserveShortReleaseDuringStartup() async {
        let fixture = Fixture()
        fixture.audio.delaysStart = true
        fixture.clock.now = 10

        fixture.coordinator.handleShortcutEvent(.pressed)
        fixture.clock.now = 10.19
        fixture.coordinator.handleShortcutEvent(.released)
        await fixture.audio.waitUntilStartIsPending()
        fixture.audio.completeDelayedStart()
        await waitUntil {
            fixture.coordinator.state == .idle
                && fixture.audio.cancelCount == 1
        }

        #expect(fixture.audio.hasTemporaryAudio == false)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.historyChangeCount == 0)
        #expect(fixture.pill.states.contains(where: \.isFatalFailure) == false)
    }

    @Test
    func backToBackShortcutEventsPreserveCompletedReleaseDuringStartup() async {
        let fixture = Fixture()
        fixture.audio.delaysStart = true
        fixture.clock.now = 10

        fixture.coordinator.handleShortcutEvent(.pressed)
        fixture.clock.now = 10.25
        fixture.coordinator.handleShortcutEvent(.released)
        await fixture.audio.waitUntilStartIsPending()
        fixture.audio.completeDelayedStart()
        await waitUntil {
            fixture.coordinator.state == .inserted
        }

        #expect(fixture.api.dictateCount == 1)
        #expect(fixture.delivery.calls == 1)
        #expect(fixture.audio.discardedURLs == [fixture.audio.url])
        #expect(fixture.historyChangeCount == 1)
    }

    @Test
    func shortReleaseDuringDelayedStartSuccessIsSilentlyIgnored() async {
        let fixture = Fixture()
        fixture.audio.delaysStart = true
        fixture.clock.now = 10
        let pressTask = Task { @MainActor in
            await fixture.coordinator.shortcutPressed()
        }
        await fixture.audio.waitUntilStartIsPending()
        fixture.clock.now = 10.19

        await fixture.coordinator.shortcutReleased()
        fixture.audio.completeDelayedStart()
        await pressTask.value

        #expect(fixture.audio.cancelCount == 1)
        #expect(fixture.audio.hasTemporaryAudio == false)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.historyChangeCount == 0)
        #expect(fixture.coordinator.state == .idle)
    }

    @Test
    func shortReleaseDuringDelayedStartFailureIsSilentlyIgnored() async {
        let fixture = Fixture()
        fixture.audio.delaysStart = true
        fixture.clock.now = 10
        let pressTask = Task { @MainActor in
            await fixture.coordinator.shortcutPressed()
        }
        await fixture.audio.waitUntilStartIsPending()
        fixture.clock.now = 10.19

        await fixture.coordinator.shortcutReleased()
        fixture.audio.failDelayedStart()
        await pressTask.value

        #expect(fixture.audio.cancelCount == 1)
        #expect(fixture.audio.hasTemporaryAudio == false)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.historyChangeCount == 0)
        #expect(fixture.coordinator.state == .idle)
        #expect(fixture.pill.states.contains(where: \.isFatalFailure) == false)
    }

    @Test
    func escapeDuringDelayedStartDeletesLateAudioWithoutSubmission() async {
        let fixture = Fixture()
        fixture.audio.delaysStart = true
        fixture.audio.delaysNextCancel = true
        let pressTask = Task { @MainActor in
            await fixture.coordinator.shortcutPressed()
        }
        await fixture.audio.waitUntilStartIsPending()

        let cancelTask = Task { @MainActor in
            await fixture.coordinator.cancel()
        }
        await fixture.audio.waitUntilCancelIsPending()
        fixture.audio.completeDelayedStart()
        await pressTask.value
        fixture.audio.completeDelayedCancel()
        await cancelTask.value

        #expect(fixture.audio.cancelCount == 1)
        #expect(fixture.audio.hasTemporaryAudio == false)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.api.reportedStatuses.isEmpty)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.historyChangeCount == 0)
        #expect(fixture.coordinator.state == .cancelled)
        #expect(fixture.pill.states == [.cancelled])
    }

    @Test
    func completedRecordingSubmitsAndDiscardsAudioExactlyOnce() async {
        let fixture = Fixture()
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()
        await fixture.coordinator.shortcutReleased()

        #expect(fixture.api.dictateCount == 1)
        #expect(fixture.delivery.calls == 1)
        #expect(fixture.audio.discardedURLs == [fixture.audio.url])
        #expect(fixture.coordinator.state == .inserted)
        guard case .recording = fixture.pill.states.first else {
            Issue.record("Expected the pill to enter recording first")
            return
        }
        let processingIndex = fixture.pill.states.firstIndex(of: .processing(.standard))
        let insertedIndex = fixture.pill.states.firstIndex(of: .inserted)
        #expect(processingIndex != nil)
        #expect(insertedIndex != nil)
        if let processingIndex, let insertedIndex {
            #expect(processingIndex < insertedIndex)
        }
    }

    @Test
    func cleanupFailureUsesRawFallbackStateAfterInsertion() async {
        let fixture = Fixture(cleanupStatus: .failed)
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.coordinator.state == .usedRawTranscription)
        #expect(fixture.delivery.receivedText == "raw text")
    }

    @Test
    func clipboardFallbackTakesPrecedenceOverCleanupFailure() async {
        let fixture = Fixture(
            cleanupStatus: .failed,
            deliveryResult: .copiedToClipboard
        )
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.coordinator.state == .copiedToClipboard)
        #expect(fixture.api.reportedStatuses == [.copiedToClipboard])
    }

    @Test
    func deliveryReportingFailureDoesNotInvalidateInsertion() async {
        let fixture = Fixture(deliveryReportFails: true)
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.coordinator.state == .inserted)
        #expect(fixture.api.dictateCount == 1)
    }

    @Test
    func backendFailureStillDiscardsTemporaryAudio() async {
        let fixture = Fixture(dictateFails: true)
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.audio.discardedURLs == [fixture.audio.url])
        guard case .fatalFailure = fixture.coordinator.state else {
            Issue.record("Expected a fatal failure state")
            return
        }
    }

    @Test
    func microphoneStartFailureNeverSubmits() async {
        let fixture = Fixture()
        fixture.audio.startFails = true

        await fixture.coordinator.shortcutPressed()

        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        guard case .fatalFailure = fixture.coordinator.state else {
            Issue.record("Expected a fatal failure state")
            return
        }
    }

    @Test
    func microphoneFailureBeforeStopNeverSubmits() async {
        let fixture = Fixture()
        fixture.audio.stopFails = true
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.audio.cancelCount == 1)
        guard case .fatalFailure = fixture.coordinator.state else {
            Issue.record("Expected a fatal failure state")
            return
        }
    }

    @Test
    func standardDictationSendsTheProfileWithoutAnAIRewriteToggle() async {
        let fixture = Fixture(profileID: "happy", cleanupEnabled: false)
        fixture.clock.now = 1
        await fixture.coordinator.shortcutPressed()
        fixture.clock.now = 1.25

        await fixture.coordinator.shortcutReleased()

        #expect(fixture.api.lastProfile == "happy")
    }

    @Test
    func aiComposeUsesItsOwnSubmissionAndInsertsOnlyTheGeneratedResult() async {
        let fixture = Fixture(
            profileID: "formal",
            composeStatus: .applied
        )
        fixture.clock.now = 1

        await fixture.coordinator.shortcutPressed(action: .aiCompose)
        fixture.clock.now = 1.25
        await fixture.coordinator.shortcutReleased(action: .aiCompose)

        #expect(fixture.api.lastSubmission == .aiCompose)
        #expect(fixture.delivery.receivedText == "composed text")
        #expect(fixture.coordinator.state == .inserted)
        #expect(fixture.historyChangeCount == 1)
        #expect(fixture.pill.states.contains(.processing(.aiCompose)))
    }

    @Test
    func disabledAIComposeDoesNotStartRecording() async {
        let fixture = Fixture(cleanupEnabled: false)

        await fixture.coordinator.shortcutPressed(action: .aiCompose)

        #expect(fixture.audio.startCount == 0)
        #expect(fixture.api.dictateCount == 0)
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.coordinator.state == .idle)
    }

    @Test
    func composeFailureInsertsNothingAndReportsHistoryRecovery() async {
        let fixture = Fixture(
            composeStatus: .failed,
            composeErrorCode: .ollamaUnavailable
        )
        fixture.clock.now = 1

        await fixture.coordinator.shortcutPressed(action: .aiCompose)
        fixture.clock.now = 1.25
        await fixture.coordinator.shortcutReleased(action: .aiCompose)

        guard case .composeFailed(let message) = fixture.coordinator.state else {
            Issue.record("Expected a typed Compose failure state")
            return
        }
        #expect(message.contains("Nothing was inserted"))
        #expect(fixture.delivery.calls == 0)
        #expect(fixture.api.reportedStatuses.isEmpty)
        #expect(fixture.historyChangeCount == 1)
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool
    ) async {
        for _ in 0 ..< 1_000 {
            if condition() {
                return
            }
            await Task.yield()
        }
        Issue.record("Timed out waiting for coordinator operation")
    }
}

@MainActor
private final class Fixture {
    let audio = FakeAudioCapture()
    let api: FakeDictationAPI
    let delivery: FakeTextDelivery
    let clock = FakeMonotonicTime()
    let pill = FakePillPresenter()
    let settings: FakeDictationSettings
    let coordinator: DictationCoordinator
    private(set) var historyChangeCount = 0

    init(
        cleanupStatus: CleanupStatus = .applied,
        deliveryResult: TextDeliveryResult = .inserted,
        deliveryReportFails: Bool = false,
        dictateFails: Bool = false,
        profileID: String = "default",
        cleanupEnabled: Bool = true,
        composeStatus: ComposeStatus? = nil,
        composeErrorCode: ComposeErrorCode? = nil
    ) {
        api = FakeDictationAPI(
            cleanupStatus: cleanupStatus,
            deliveryReportFails: deliveryReportFails,
            dictateFails: dictateFails,
            composeStatus: composeStatus,
            composeErrorCode: composeErrorCode
        )
        delivery = FakeTextDelivery(result: deliveryResult)
        settings = FakeDictationSettings(
            activeProfileID: profileID,
            cleanupEnabled: cleanupEnabled
        )
        coordinator = DictationCoordinator(
            audio: audio,
            api: api,
            targetCapture: FakeTargetCapture(),
            textDelivery: delivery,
            settings: settings,
            pill: pill,
            clock: clock,
            automaticallyDismissesTerminalStates: false
        )
        coordinator.onHistoryChanged = { [weak self] in
            self?.historyChangeCount += 1
        }
    }
}

@MainActor
private final class FakeAudioCapture: AudioCapturing {
    let url = URL(fileURLWithPath: "/tmp/kylian-test.wav")
    var level = 0.5
    var startFails = false
    var stopFails = false
    var delaysStart = false
    var delaysNextCancel = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var cancelCount = 0
    private(set) var discardedURLs: [URL] = []
    private(set) var hasTemporaryAudio = false
    private var delayedStartContinuation: CheckedContinuation<URL, any Error>?
    private var pendingStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var delayedCancelContinuation: CheckedContinuation<Void, Never>?
    private var pendingCancelWaiters: [CheckedContinuation<Void, Never>] = []

    func start() async throws -> URL {
        startCount += 1
        hasTemporaryAudio = true
        if delaysStart {
            return try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<URL, any Error>) in
                delayedStartContinuation = continuation
                let waiters = pendingStartWaiters
                pendingStartWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        if startFails {
            throw TestError.audioCaptureFailed
        }
        return url
    }

    func waitUntilStartIsPending() async {
        guard delayedStartContinuation == nil else {
            return
        }
        await withCheckedContinuation { continuation in
            pendingStartWaiters.append(continuation)
        }
    }

    func completeDelayedStart() {
        hasTemporaryAudio = true
        let continuation = delayedStartContinuation
        delayedStartContinuation = nil
        continuation?.resume(returning: url)
    }

    func failDelayedStart() {
        let continuation = delayedStartContinuation
        delayedStartContinuation = nil
        continuation?.resume(throwing: TestError.audioCaptureFailed)
    }

    func stop() async throws -> URL {
        stopCount += 1
        if stopFails {
            throw TestError.audioCaptureFailed
        }
        return url
    }

    func cancel() async {
        cancelCount += 1
        if delaysNextCancel {
            delaysNextCancel = false
            await withCheckedContinuation { continuation in
                delayedCancelContinuation = continuation
                let waiters = pendingCancelWaiters
                pendingCancelWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        hasTemporaryAudio = false
    }

    func waitUntilCancelIsPending() async {
        guard delayedCancelContinuation == nil else {
            return
        }
        await withCheckedContinuation { continuation in
            pendingCancelWaiters.append(continuation)
        }
    }

    func completeDelayedCancel() {
        let continuation = delayedCancelContinuation
        delayedCancelContinuation = nil
        continuation?.resume()
    }

    func discard(_ url: URL) {
        discardedURLs.append(url)
        if url == self.url {
            hasTemporaryAudio = false
        }
    }
}

@MainActor
private final class FakeDictationAPI: DictationAPIClient {
    let cleanupStatus: CleanupStatus
    let composeStatus: ComposeStatus?
    let composeErrorCode: ComposeErrorCode?
    let deliveryReportFails: Bool
    let dictateFails: Bool
    private(set) var dictateCount = 0
    private(set) var lastSubmission: DictationSubmission?
    private(set) var reportedStatuses: [DeliveryStatus] = []

    var lastProfile: String? {
        guard case .standard(let profileID) = lastSubmission else {
            return nil
        }
        return profileID
    }

    init(
        cleanupStatus: CleanupStatus,
        deliveryReportFails: Bool,
        dictateFails: Bool,
        composeStatus: ComposeStatus? = nil,
        composeErrorCode: ComposeErrorCode? = nil
    ) {
        self.cleanupStatus = cleanupStatus
        self.deliveryReportFails = deliveryReportFails
        self.dictateFails = dictateFails
        self.composeStatus = composeStatus
        self.composeErrorCode = composeErrorCode
    }

    func health() async throws -> HealthResponse {
        throw TestError.notImplemented
    }

    func profiles() async throws -> ProfilesResponse {
        throw TestError.notImplemented
    }

    func history(limit: UInt32, offset: UInt32) async throws -> HistoryListResponse {
        throw TestError.notImplemented
    }

    func historyDetail(id: UUID) async throws -> HistoryDetail {
        throw TestError.notImplemented
    }

    func deleteHistory(id: UUID) async throws {
        throw TestError.notImplemented
    }

    func dictate(
        audioURL: URL,
        submission: DictationSubmission,
        language: String
    ) async throws -> DictateResponse {
        dictateCount += 1
        lastSubmission = submission
        if dictateFails {
            throw TestError.dictationFailed
        }
        switch submission {
        case .standard(let profileID):
            return DictateResponse(
                id: UUID(),
                rawText: "raw text",
                finalText: cleanupStatus == .failed ? "raw text" : "final text",
                mode: .standard,
                profile: profileID,
                language: language,
                cleanupStatus: cleanupStatus,
                rewriteErrorCode: cleanupStatus == .failed ? .ollamaUnavailable : nil,
                composeStatus: nil,
                composeErrorCode: nil,
                deliveryStatus: .pending,
                timings: Timings(transcriptionMs: 1, rewriteMs: 1, totalMs: 2)
            )
        case .aiCompose:
            return DictateResponse(
                id: UUID(),
                rawText: "raw request",
                finalText: composeStatus == .failed ? "" : "composed text",
                mode: .aiCompose,
                profile: "",
                language: language,
                cleanupStatus: .skipped,
                rewriteErrorCode: nil,
                composeStatus: composeStatus,
                composeErrorCode: composeErrorCode,
                deliveryStatus: .pending,
                timings: Timings(transcriptionMs: 1, rewriteMs: 1, totalMs: 2)
            )
        }
    }

    func updateDelivery(
        id: UUID,
        status: DeliveryStatus
    ) async throws -> DeliveryUpdateResponse {
        reportedStatuses.append(status)
        if deliveryReportFails {
            throw TestError.deliveryReportFailed
        }
        return DeliveryUpdateResponse(id: id, deliveryStatus: status)
    }

    func regenerateHistory(id: UUID, editedText: String?, profile: String?) async throws -> HistoryDetail {
        throw TestError.notImplemented
    }
}

@MainActor
private final class FakeTargetCapture: ActiveTargetCapturing {
    func captureTarget() -> CapturedTextTarget {
        CapturedTextTarget()
    }
}

@MainActor
private final class FakeTextDelivery: TextDelivering {
    let result: TextDeliveryResult
    private(set) var calls = 0
    private(set) var receivedText: String?

    init(result: TextDeliveryResult) {
        self.result = result
    }

    func deliver(_ text: String, to target: CapturedTextTarget) async -> TextDeliveryResult {
        calls += 1
        receivedText = text
        return result
    }
}

@MainActor
private final class FakeDictationSettings: DictationSettingsProviding {
    var activeProfileID: String
    var cleanupEnabled: Bool

    init(activeProfileID: String, cleanupEnabled: Bool) {
        self.activeProfileID = activeProfileID
        self.cleanupEnabled = cleanupEnabled
    }
}

@MainActor
private final class FakePillPresenter: PillPresenting {
    private(set) var states: [DictationState] = []

    func present(_ state: DictationState) {
        states.append(state)
    }
}

private final class FakeMonotonicTime: MonotonicTimeProviding {
    var now: TimeInterval = 0
}

private enum TestError: Error {
    case notImplemented
    case deliveryReportFailed
    case dictationFailed
    case audioCaptureFailed
}

private extension DictationState {
    var isFatalFailure: Bool {
        if case .fatalFailure = self {
            return true
        }
        return false
    }
}
