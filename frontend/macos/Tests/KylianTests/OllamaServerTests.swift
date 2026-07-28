import Foundation
import Testing
@testable import Kylian

@MainActor
@Suite("Ollama server controller")
struct OllamaServerTests {
    @Test
    func alreadyRunningServerIsDetectedWithoutLaunchingAnotherProcess() async {
        let launcher = FakeOllamaLauncher()
        let probe = FakeOllamaProbe(responses: [true])
        let controller = OllamaServerController(
            launcher: launcher,
            probe: probe,
            pollInterval: .milliseconds(0),
            maximumPollAttempts: 2
        )

        await controller.start()

        #expect(controller.state == .running)
        #expect(launcher.launchCount == 0)
    }

    @Test
    func startLaunchesOllamaAndWaitsForTheLocalServer() async {
        let launcher = FakeOllamaLauncher()
        let probe = FakeOllamaProbe(responses: [false, true])
        let modelListing = FakeOllamaModelListing(models: [OllamaModel(name: "llama3.2:3b")])
        let controller = OllamaServerController(
            launcher: launcher,
            probe: probe,
            modelListing: modelListing,
            pollInterval: .milliseconds(0),
            maximumPollAttempts: 2
        )

        await controller.start()

        #expect(controller.state == .running)
        #expect(launcher.launchCount == 1)
        #expect(launcher.lastExecutableURL == launcher.executable)
        #expect(controller.models == [OllamaModel(name: "llama3.2:3b")])
    }

    @Test
    func missingOllamaIsActionable() async {
        let launcher = FakeOllamaLauncher(executable: nil)
        let controller = OllamaServerController(
            launcher: launcher,
            probe: FakeOllamaProbe(responses: [false]),
            pollInterval: .milliseconds(0),
            maximumPollAttempts: 1
        )

        await controller.start()

        #expect(controller.state == .unavailable)
        #expect(controller.errorMessage?.contains("Install Ollama") == true)
        #expect(launcher.launchCount == 0)
    }

    @Test
    func failedLaunchSurfacesARecoverableError() async {
        let launcher = FakeOllamaLauncher(launchError: FakeOllamaError.refused)
        let controller = OllamaServerController(
            launcher: launcher,
            probe: FakeOllamaProbe(responses: [false]),
            pollInterval: .milliseconds(0),
            maximumPollAttempts: 1
        )

        await controller.start()

        #expect(controller.state == .failed)
        #expect(controller.errorMessage?.contains("could not start Ollama") == true)
    }
}

@MainActor
private final class FakeOllamaLauncher: OllamaProcessLaunching {
    let executable: URL?
    let launchError: Error?
    private(set) var launchCount = 0
    private(set) var lastExecutableURL: URL?

    init(
        executable: URL? = URL(fileURLWithPath: "/opt/homebrew/bin/ollama"),
        launchError: Error? = nil
    ) {
        self.executable = executable
        self.launchError = launchError
    }

    func executableURL() -> URL? {
        executable
    }

    func launch(executableURL: URL) throws -> any OllamaProcessHandle {
        launchCount += 1
        lastExecutableURL = executableURL
        if let launchError {
            throw launchError
        }
        return FakeOllamaProcess()
    }
}

@MainActor
private final class FakeOllamaProcess: OllamaProcessHandle {
    var isRunning = true
}

@MainActor
private final class FakeOllamaProbe: OllamaServerProbing {
    private var responses: [Bool]

    init(responses: [Bool]) {
        self.responses = responses
    }

    func isReachable() async -> Bool {
        guard responses.count > 1 else {
            return responses.first ?? false
        }
        return responses.removeFirst()
    }
}

@MainActor
private final class FakeOllamaModelListing: OllamaModelListing {
    let models: [OllamaModel]

    init(models: [OllamaModel]) {
        self.models = models
    }

    func listModels() async throws -> [OllamaModel] {
        models
    }
}

private enum FakeOllamaError: LocalizedError {
    case refused

    var errorDescription: String? {
        "The test launcher refused to start Ollama."
    }
}
