import Combine
import Foundation

enum OllamaServerState: Equatable, Sendable {
    case unknown
    case unavailable
    case stopped
    case starting
    case running
    case failed

    var title: String {
        switch self {
        case .unknown:
            "Checking…"
        case .unavailable:
            "Ollama not installed"
        case .stopped:
            "Stopped"
        case .starting:
            "Starting…"
        case .running:
            "Ready"
        case .failed:
            "Needs attention"
        }
    }

    var systemImage: String {
        switch self {
        case .unknown, .starting:
            "hourglass"
        case .unavailable:
            "questionmark.circle"
        case .stopped:
            "power"
        case .running:
            "checkmark.circle"
        case .failed:
            "exclamationmark.triangle"
        }
    }
}

struct OllamaModel: Decodable, Hashable, Identifiable, Sendable {
    let name: String
    let size: UInt64?

    var id: String { name }

    init(name: String, size: UInt64? = nil) {
        self.name = name
        self.size = size
    }
}

@MainActor
protocol OllamaProcessLaunching: AnyObject {
    func executableURL() -> URL?
    func launch(executableURL: URL) throws -> any OllamaProcessHandle
}

@MainActor
protocol OllamaProcessHandle: AnyObject {
    var isRunning: Bool { get }
}

@MainActor
protocol OllamaServerProbing: AnyObject {
    func isReachable() async -> Bool
}

@MainActor
protocol OllamaModelListing: AnyObject {
    func listModels() async throws -> [OllamaModel]
}

@MainActor
final class OllamaServerController: ObservableObject {
    @Published private(set) var state: OllamaServerState = .unknown
    @Published private(set) var errorMessage: String?
    @Published private(set) var models: [OllamaModel] = []
    @Published private(set) var modelsErrorMessage: String?

    private let launcher: any OllamaProcessLaunching
    private let probe: any OllamaServerProbing
    private let modelListing: any OllamaModelListing
    private let pollInterval: Duration
    private let maximumPollAttempts: Int
    private var ownedProcess: (any OllamaProcessHandle)?

    init(
        launcher: any OllamaProcessLaunching = SystemOllamaProcessLauncher(),
        probe: any OllamaServerProbing = LoopbackOllamaServerProbe(),
        modelListing: any OllamaModelListing = LoopbackOllamaModelListing(),
        pollInterval: Duration = .milliseconds(250),
        maximumPollAttempts: Int = 40
    ) {
        self.launcher = launcher
        self.probe = probe
        self.modelListing = modelListing
        self.pollInterval = pollInterval
        self.maximumPollAttempts = maximumPollAttempts
    }

    var canStart: Bool {
        state == .stopped || state == .failed
    }

    func refresh() async {
        if await probe.isReachable() {
            state = .running
            errorMessage = nil
            await refreshModels()
            return
        }

        if let ownedProcess, ownedProcess.isRunning {
            state = .starting
            models = []
            modelsErrorMessage = nil
            return
        }

        guard launcher.executableURL() != nil else {
            state = .unavailable
            errorMessage = "Install Ollama to use local AI features such as AI Compose."
            models = []
            modelsErrorMessage = nil
            return
        }

        state = ownedProcess == nil ? .stopped : .failed
        models = []
        modelsErrorMessage = nil
        if ownedProcess != nil {
            errorMessage = "The Ollama server stopped before it became ready. Try again."
        }
    }

    func start() async {
        if await probe.isReachable() {
            state = .running
            errorMessage = nil
            await refreshModels()
            return
        }

        if let ownedProcess, ownedProcess.isRunning {
            state = .starting
            models = []
            modelsErrorMessage = nil
            await waitForReady()
            return
        }

        guard let executableURL = launcher.executableURL() else {
            state = .unavailable
            errorMessage = "Install Ollama to use local AI features such as AI Compose."
            models = []
            modelsErrorMessage = nil
            return
        }

        state = .starting
        errorMessage = nil

        do {
            ownedProcess = try launcher.launch(executableURL: executableURL)
            await waitForReady()
        } catch {
            state = .failed
            errorMessage = "Kylian could not start Ollama. \(error.localizedDescription)"
        }
    }

    func refreshModels() async {
        guard state == .running else {
            models = []
            modelsErrorMessage = nil
            return
        }

        do {
            models = try await modelListing.listModels()
            modelsErrorMessage = nil
        } catch {
            models = []
            modelsErrorMessage = "Kylian couldn't load the installed Ollama models."
        }
    }

    private func waitForReady() async {
        for attempt in 0 ..< maximumPollAttempts {
            if await probe.isReachable() {
                state = .running
                errorMessage = nil
                await refreshModels()
                return
            }

            if let ownedProcess, !ownedProcess.isRunning {
                state = .failed
                errorMessage = "The Ollama server stopped before it became ready. Try again."
                return
            }

            guard attempt + 1 < maximumPollAttempts else {
                break
            }

            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                return
            }
        }

        state = .failed
        errorMessage = "Ollama did not become ready. Check Ollama and try again."
    }
}

@MainActor
final class SystemOllamaProcessLauncher: OllamaProcessLaunching {
    private static let knownExecutablePaths = [
        "/opt/homebrew/bin/ollama",
        "/usr/local/bin/ollama",
        "/Applications/Ollama.app/Contents/Resources/ollama",
        "/Applications/Ollama.app/Contents/Resources/ollama app"
    ]

    func executableURL() -> URL? {
        var candidates = Self.knownExecutablePaths
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path
                .split(separator: ":")
                .map { "\($0)/ollama" }
        }

        return candidates
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func launch(executableURL: URL) throws -> any OllamaProcessHandle {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["serve"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
}

extension Process: OllamaProcessHandle {}

@MainActor
final class LoopbackOllamaServerProbe: OllamaServerProbing {
    private let endpoint: URL

    init(endpoint: URL = URL(string: "http://127.0.0.1:11434/api/tags")!) {
        self.endpoint = endpoint
    }

    func isReachable() async -> Bool {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 0.75

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse else {
                return false
            }
            return (200 ..< 300).contains(response.statusCode)
        } catch {
            return false
        }
    }
}

@MainActor
final class LoopbackOllamaModelListing: OllamaModelListing {
    private let endpoint: URL

    init(endpoint: URL = URL(string: "http://127.0.0.1:11434/api/tags")!) {
        self.endpoint = endpoint
    }

    func listModels() async throws -> [OllamaModel] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 0.75
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200 ..< 300).contains(response.statusCode) else {
            throw OllamaModelListingError.unavailable
        }
        return try JSONDecoder().decode(OllamaTagsResponse.self, from: data).models
    }
}

private struct OllamaTagsResponse: Decodable {
    let models: [OllamaModel]
}

private enum OllamaModelListingError: Error {
    case unavailable
}
