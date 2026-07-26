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
