import Foundation
import Testing
@testable import Kylian

@Suite("App view model backend availability")
struct AppViewModelTests {
    @Test
    @MainActor
    func successfulHealthCheckMarksTheBackendReachable() async {
        let (viewModel, _) = makeViewModel(healthResult: .success(Self.healthy))

        await viewModel.refreshHealth()

        #expect(viewModel.backendAvailability == .reachable)
        #expect(viewModel.health == Self.healthy)
        #expect(viewModel.errorMessage == nil)
    }

    @Test
    @MainActor
    func failedHealthCheckMarksTheBackendUnreachableWithFriendlyMessage() async {
        let (viewModel, _) = makeViewModel(
            healthResult: .failure(URLError(.cannotConnectToHost))
        )

        await viewModel.refreshHealth()

        #expect(viewModel.backendAvailability == .unreachable)
        #expect(
            viewModel.errorMessage
                == "Kylian couldn't reach the backend. Start it with scripts/dev.sh, then try again."
        )
    }

    @Test
    @MainActor
    func availabilityRecoversWhenTheBackendComesBack() async {
        let (viewModel, api) = makeViewModel(
            healthResult: .failure(URLError(.cannotConnectToHost))
        )

        await viewModel.refreshHealth()
        #expect(viewModel.backendAvailability == .unreachable)

        api.healthResult = .success(Self.healthy)
        await viewModel.refreshHealth()

        #expect(viewModel.backendAvailability == .reachable)
        #expect(viewModel.errorMessage == nil)
    }

    @Test
    @MainActor
    func backendOutageLeavesProfilesEmptyAndUnavailable() async {
        let (viewModel, _) = makeViewModel(
            healthResult: .failure(URLError(.cannotConnectToHost))
        )

        await viewModel.refreshAll()

        #expect(viewModel.backendAvailability == .unreachable)
        #expect(viewModel.profiles.isEmpty)
        #expect(viewModel.errorMessage != nil)
    }

    @Test
    @MainActor
    func apiFailuresSurfaceCalmGuidanceInsteadOfTechnicalDetails() async {
        let (viewModel, _) = makeViewModel(
            healthResult: .failure(
                DictationClientError.api(
                    statusCode: 500,
                    code: "internal_error",
                    message: "Internal error"
                )
            )
        )

        await viewModel.refreshHealth()

        #expect(
            viewModel.errorMessage
                == "Something went wrong in the backend. Check its log, then try again."
        )
    }

    @Test
    @MainActor
    func historyLoadsSummariesThenFetchesSelectedDetail() async throws {
        let id = UUID(uuidString: "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3")!
        let summary = try makeSummary(id: id, preview: "clean result")
        let detail = try makeDetail(id: id, rawText: "raw transcript")
        let api = FakeDictationAPIClient()
        api.historyResult = .success(
            HistoryListResponse(items: [summary], limit: 25, offset: 0, total: 1)
        )
        api.historyDetailResults[id] = .success(detail)
        let preferences = KylianPreferencesController(
            store: InMemoryPreferencesStore(),
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )
        let viewModel = AppViewModel(api: api, preferences: preferences)

        await viewModel.refreshHistory()
        await viewModel.loadHistoryDetail(id: id)

        #expect(viewModel.historyItems == [summary])
        #expect(viewModel.selectedHistory == detail)
        #expect(api.historyDetailCallCount == 1)
    }

    @Test
    @MainActor
    func regenerationUsesEditedTextAndKeepsTheNewVersionSelected() async throws {
        let originalID = UUID(uuidString: "7f7b675b-79a6-47a8-a5ce-3c6a4a8a9ed3")!
        let regeneratedID = UUID(uuidString: "a0b1c2d3-e4f5-4678-9012-3456789abcde")!
        let original = try makeDetail(id: originalID, rawText: "original request")
        let regenerated = try makeDetail(id: regeneratedID, rawText: "edited request")
        let summary = try makeSummary(id: regeneratedID, preview: "new result")
        let api = FakeDictationAPIClient()
        api.historyResult = .success(
            HistoryListResponse(items: [summary], limit: 25, offset: 0, total: 1)
        )
        api.historyDetailResults[originalID] = .success(original)
        api.regenerateResults = [.success(regenerated)]
        let preferences = KylianPreferencesController(
            store: InMemoryPreferencesStore(),
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )
        let viewModel = AppViewModel(api: api, preferences: preferences)
        await viewModel.loadHistoryDetail(id: originalID)

        let didRegenerate = await viewModel.regenerateHistory(
            id: originalID,
            editedText: "edited request",
            profile: "summary_notes"
        )

        #expect(didRegenerate)
        #expect(viewModel.selectedHistory == regenerated)
        #expect(api.regenerateCalls.count == 1)
        #expect(api.regenerateCalls[0].id == originalID)
        #expect(api.regenerateCalls[0].editedText == "edited request")
        #expect(api.regenerateCalls[0].profile == "summary_notes")
    }

    private func makeSummary(id: UUID, preview: String) throws -> HistorySummary {
        try JSONDecoder().decode(
            HistorySummary.self,
            from: Data(
                """
                {
                  "id": "\(id.uuidString)",
                  "created_at": "2026-07-25T12:00:00Z",
                  "mode": "standard",
                  "profile": "default",
                  "language": "en",
                  "text_preview": "\(preview)",
                  "cleanup_status": "applied",
                  "rewrite_error_code": null,
                  "compose_status": null,
                  "compose_error_code": null,
                  "delivery_status": "pending",
                  "timings": {"transcription_ms": 1, "rewrite_ms": 2, "total_ms": 3},
                  "client_metadata": null,
                  "revision_group_id": "\(id.uuidString)",
                  "version": 1,
                  "version_count": 1
                }
                """.utf8
            )
        )
    }

    private func makeDetail(id: UUID, rawText: String) throws -> HistoryDetail {
        try JSONDecoder().decode(
            HistoryDetail.self,
            from: Data(
                """
                {
                  "id": "\(id.uuidString)",
                  "created_at": "2026-07-25T12:00:00Z",
                  "mode": "standard",
                  "profile": "default",
                  "language": "en",
                  "raw_text": "\(rawText)",
                  "final_text": "result",
                  "cleanup_status": "applied",
                  "rewrite_error_code": null,
                  "compose_status": null,
                  "compose_error_code": null,
                  "delivery_status": "pending",
                  "timings": {"transcription_ms": 1, "rewrite_ms": 2, "total_ms": 3},
                  "client_metadata": null,
                  "revision_group_id": "\(id.uuidString)",
                  "parent_job_id": null,
                  "version": 1,
                  "versions": [{"id": "\(id.uuidString)", "version": 1, "created_at": "2026-07-25T12:00:00Z"}]
                }
                """.utf8
            )
        )
    }

    private static let healthy = HealthResponse(
        status: "ok",
        components: HealthComponents(
            ffmpeg: "ok",
            whisper: "ok",
            model: "ok",
            ollama: "ok",
            history: "ok"
        )
    )

    @MainActor
    private func makeViewModel(
        healthResult: Result<HealthResponse, Error>
    ) -> (AppViewModel, FakeDictationAPIClient) {
        let api = FakeDictationAPIClient()
        api.healthResult = healthResult
        let preferences = KylianPreferencesController(
            store: InMemoryPreferencesStore(),
            shortcutRegistrar: FakeGlobalShortcutRegistrar()
        )
        return (AppViewModel(api: api, preferences: preferences), api)
    }
}
