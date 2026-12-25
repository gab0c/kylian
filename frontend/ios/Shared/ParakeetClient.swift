import Foundation

public struct HealthResponse: Codable, Sendable {
    public let status: String
    public let ready: Bool
    public let model: String
    public let sampleRate: Int
    public let device: String
    public let authRequired: Bool
    public let uptimeSeconds: Double
    public var pingMs: Double = 0
    /// Absent on servers that only transcribe.
    public var components: Components?
    /// What the phone's own model listens for. Computers don't say.
    public var languages: [String]?

    public struct Components: Codable, Sendable {
        public let ollama: String?
    }

    /// Whether this node has a language model for AI Compose.
    public var canCompose: Bool { components?.ollama == "ready" }

    /// The languages out of `spoken` that it can't transcribe.
    public func missing(of spoken: [String]) -> [String] {
        guard let known = knownLanguages else { return [] }
        return spoken.filter { !known.contains(SpokenLanguages.code($0)) }
    }

    /// Nil for a model that knows too many to list, or one Kylian knows nothing about.
    private var knownLanguages: Set<String>? {
        if let languages { return Set(languages.map(SpokenLanguages.code)) }
        // A computer only gives the model's name, but that says enough for the ones Kylian
        // installs: "parakeet-small" and whisper.cpp's "base.en" are English only.
        let name = model.lowercased()
        if name.range(of: #"parakeet-small|110m|0\.6b-v2|[.]en\b"#, options: .regularExpression) != nil { return ["en"] }
        return name.contains("parakeet") ? PhoneParakeet.languages : nil
    }

    enum CodingKeys: String, CodingKey {
        case status
        case ready
        case model
        case sampleRate = "sample_rate"
        case device
        case authRequired = "auth_required"
        case uptimeSeconds = "uptime_seconds"
        case components
        case languages
    }
}

public struct TranscriptionResponse: Codable, Sendable {
    public private(set) var text: String
    public let rawText: String
    public let durationSeconds: Double
    public let inferenceMs: Double
    public let totalMs: Double
    public let model: String
    public let mode: String
    /// The node that produced this. Set by the app, not sent by the node.
    public private(set) var nodeName: String?

    public init(
        text: String, rawText: String, durationSeconds: Double,
        inferenceMs: Double, totalMs: Double, model: String, mode: String
    ) {
        self.text = text
        self.rawText = rawText
        self.durationSeconds = durationSeconds
        self.inferenceMs = inferenceMs
        self.totalMs = totalMs
        self.model = model
        self.mode = mode
    }

    /// - Parameter options: what the node was asked for. Computers clean up as if everything was
    ///   English, where "um" is not a word, so for other languages the phone does it again.
    func from(_ node: TranscriptionNode, options: DictationOptions) -> Self {
        var copy = self
        copy.nodeName = node.displayName
        if node.kind == .computer, !SpokenLanguages.isEnglish(rawText, spoken: node.languages) {
            copy.text = TranscriptCleanup.clean(rawText, options: options, isEnglish: false)
        }
        return copy
    }

    enum CodingKeys: String, CodingKey {
        case text
        case rawText = "raw_text"
        case durationSeconds = "duration_seconds"
        case inferenceMs = "inference_ms"
        case totalMs = "total_ms"
        case model
        case mode
    }
}

public enum ParakeetError: LocalizedError, Sendable {
    case invalidURL
    case noNodes
    case noNodeAnswered([String])
    case phoneNotReady
    case onDeviceFailed(String)
    case emptyAudio
    case unauthorized
    case serverUnreachable(String)
    case httpError(Int, String)
    case decodingFailed
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid node address"
        case .noNodes:
            return "Add a node in Kylian to start dictating"
        case .noNodeAnswered(let names):
            return names.count == 1
                ? "Can't reach \(names[0]). Check Tailscale."
                : "None of your nodes answered. Check Tailscale."
        case .phoneNotReady:
            return "This iPhone isn't ready. Open Kylian to set it up."
        case .onDeviceFailed(let detail):
            return "This iPhone couldn't transcribe that (\(detail))"
        case .emptyAudio:
            return "No speech detected"
        case .unauthorized:
            return "Invalid API token"
        case .serverUnreachable(let detail):
            return "Can't reach the node (\(detail)). Check Tailscale."
        case .httpError(let code, let detail):
            return "Server error (\(code)): \(detail)"
        case .decodingFailed:
            return "Unexpected response from the node"
        case .cancelled:
            return "Cancelled"
        }
    }
}

public final class ParakeetClient: NodeTransport {
    public static let shared = ParakeetClient()

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 15 * 60
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    public func status(of node: TranscriptionNode) async -> NodeStatus {
        do {
            let health = try await checkHealth(of: node)
            return health.ready ? .ready(health) : .loading
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    private func request(_ path: String, on node: TranscriptionNode, timeout: TimeInterval) throws -> URLRequest {
        guard let base = node.baseURL else { throw ParakeetError.invalidURL }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.timeoutInterval = timeout
        if !node.token.isEmpty {
            req.setValue("Bearer \(node.token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func checkHealth(of node: TranscriptionNode) async throws -> HealthResponse {
        // A computer that is asleep never refuses the connection, so the timeout is what finds it.
        let req = try request("health", on: node, timeout: 3)

        let t0 = CFAbsoluteTimeGetCurrent()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw ParakeetError.serverUnreachable(error.localizedDescription)
        }
        let pingMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard let http = response as? HTTPURLResponse else {
            throw ParakeetError.decodingFailed
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ParakeetError.httpError(http.statusCode, body)
        }
        var decoded = try JSONDecoder().decode(HealthResponse.self, from: data)
        decoded.pingMs = pingMs
        return decoded
    }

    public func transcribe(
        pcm: Data,
        on node: TranscriptionNode,
        options: DictationOptions
    ) async throws -> TranscriptionResponse {
        let boundary = "Kylian-\(UUID().uuidString)"
        var req = try request("v1/transcribe", on: node, timeout: 300)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("mode", value: options.mode.rawValue)
        appendField("smart_spacing", value: options.smartSpacing ? "true" : "false")
        if let context = options.context, !context.isEmpty {
            appendField("context", value: context)
        }
        if !options.dictionary.isEmpty, let dictData = try? JSONEncoder().encode(options.dictionary),
           let dictJSON = String(data: dictData, encoding: .utf8) {
            appendField("dictionary", value: dictJSON)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(AudioWAVEncoder.encodePCM16ToWAV(pcmData: pcm, sampleRate: 16_000, channels: 1))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        req.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw ParakeetError.cancelled
        } catch {
            throw ParakeetError.serverUnreachable(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ParakeetError.decodingFailed
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ParakeetError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw ParakeetError.httpError(http.statusCode, msg)
        }

        guard let result = try? JSONDecoder().decode(TranscriptionResponse.self, from: data) else {
            throw ParakeetError.decodingFailed
        }
        return result
    }

    /// Has the node's language model write what the user asked for.
    public func compose(_ request: String, on node: TranscriptionNode) async throws -> String {
        struct Response: Decodable { let text: String }

        // A model that isn't loaded yet can take a while to start.
        var req = try self.request("v1/compose", on: node, timeout: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["text": request])
        let (data, response) = try await session.data(for: req)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ParakeetError.decodingFailed }
        guard (200...299).contains(status) else {
            throw ParakeetError.httpError(status, String(decoding: data, as: UTF8.self))
        }
        return try JSONDecoder().decode(Response.self, from: data).text
    }

    public func openStream(to node: TranscriptionNode, options: DictationOptions) async throws -> any NodeStream {
        var req = try request("v1/stream", on: node, timeout: 300)
        guard let url = req.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ParakeetError.invalidURL
        }
        components.scheme = components.scheme?.lowercased() == "http" ? "ws" : "wss"
        req.url = components.url

        let start = StreamStart(
            mode: options.mode,
            smartSpacing: options.smartSpacing,
            context: options.context,
            dictionary: options.dictionary
        )
        let message = String(decoding: try JSONEncoder().encode(start), as: UTF8.self)

        let task = session.webSocketTask(with: req)
        task.resume()
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            task.cancel(with: .goingAway, reason: nil)
        }
        defer { timeout.cancel() }
        do {
            try await task.send(.string(message))
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            throw ParakeetError.serverUnreachable(error.localizedDescription)
        }
        return WebSocketStream(task: task)
    }
}

private struct StreamStart: Encodable {
    let type = "start"
    let sampleRate = 16_000
    let mode: TranscriptionMode
    let smartSpacing: Bool
    let context: String?
    let dictionary: [DictionaryEntry]

    enum CodingKeys: String, CodingKey {
        case type
        case sampleRate = "sample_rate"
        case mode
        case smartSpacing = "smart_spacing"
        case context
        case dictionary
    }
}

private struct WebSocketStream: NodeStream {
    private struct Message: Decodable {
        let type: String
        let message: String?
    }

    let task: URLSessionWebSocketTask

    func send(_ pcm: Data) async throws {
        try await task.send(.data(pcm))
    }

    func finish() async throws -> TranscriptionResponse {
        try await task.send(.string(#"{"type":"stop"}"#))
        while true {
            guard case .string(let text) = try await task.receive() else { continue }
            let data = Data(text.utf8)
            switch try JSONDecoder().decode(Message.self, from: data) {
            case let message where message.type == "final":
                return try JSONDecoder().decode(TranscriptionResponse.self, from: data)
            case let message where message.type == "error":
                throw ParakeetError.httpError(500, message.message ?? "The node could not transcribe this")
            default:
                continue
            }
        }
    }

    func cancel() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}
