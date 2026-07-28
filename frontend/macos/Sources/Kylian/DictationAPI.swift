import Foundation

/// The typed dictation modes a client can submit. AI Compose deliberately
/// carries no profile or cleanup toggle: the whole raw transcript is the
/// request, and the active Standard Dictation profile never affects it.
enum DictationSubmission: Equatable {
    case standard(profileID: String)
    case aiCompose
}

@MainActor
protocol DictationAPIClient {
    func health() async throws -> HealthResponse
    func profiles() async throws -> ProfilesResponse
    func history(limit: UInt32, offset: UInt32) async throws -> HistoryListResponse
    func historyDetail(id: UUID) async throws -> HistoryDetail
    func deleteHistory(id: UUID) async throws
    func dictate(
        audioURL: URL,
        submission: DictationSubmission,
        language: String
    ) async throws -> DictateResponse
    func updateDelivery(id: UUID, status: DeliveryStatus) async throws -> DeliveryUpdateResponse
    func regenerateHistory(id: UUID, editedText: String?, profile: String?) async throws -> HistoryDetail
}

@MainActor
struct DictationAPI: DictationAPIClient {
    var baseURL: URL
    var modelSelection: (any AIModelSelectionProviding)?

    init(
        baseURL: URL,
        modelSelection: (any AIModelSelectionProviding)? = nil
    ) {
        self.baseURL = baseURL
        self.modelSelection = modelSelection
    }

    func health() async throws -> HealthResponse {
        let (data, response) = try await URLSession.shared.data(from: endpoint("/health"))
        try validate(response: response, data: data)
        return try JSONDecoder().decode(HealthResponse.self, from: data)
    }

    func profiles() async throws -> ProfilesResponse {
        let (data, response) = try await URLSession.shared.data(from: endpoint("/v1/profiles"))
        try validate(response: response, data: data)
        return try JSONDecoder().decode(ProfilesResponse.self, from: data)
    }

    func history(limit: UInt32 = 25, offset: UInt32 = 0) async throws -> HistoryListResponse {
        var components = URLComponents(url: endpoint("/v1/history"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ]
        guard let url = components?.url else {
            throw DictationClientError.invalidBaseURL
        }

        let (data, response) = try await URLSession.shared.data(from: url)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(HistoryListResponse.self, from: data)
    }

    func historyDetail(id: UUID) async throws -> HistoryDetail {
        let (data, response) = try await URLSession.shared.data(from: endpoint("/v1/history/\(id.uuidString)"))
        try validate(response: response, data: data)
        return try JSONDecoder().decode(HistoryDetail.self, from: data)
    }

    func deleteHistory(id: UUID) async throws {
        var request = URLRequest(url: endpoint("/v1/history/\(id.uuidString)"))
        request.httpMethod = "DELETE"

        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
    }

    func dictate(
        audioURL: URL,
        submission: DictationSubmission,
        language: String
    ) async throws -> DictateResponse {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint("/v1/dictate"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        switch submission {
        case .standard(let profileID):
            body.appendMultipartField(name: "mode", value: "standard", boundary: boundary)
            body.appendMultipartField(name: "profile", value: profileID, boundary: boundary)
            body.appendMultipartField(name: "rewrite", value: "true", boundary: boundary)
        case .aiCompose:
            body.appendMultipartField(name: "mode", value: "ai_compose", boundary: boundary)
            if let model = selectedModel {
                body.appendMultipartField(name: "model", value: model, boundary: boundary)
            }
        }
        if !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body.appendMultipartField(name: "language", value: language, boundary: boundary)
        }
        body.appendMultipartField(
            name: "client_metadata",
            value: #"{"name":"kylian","platform":"macos"}"#,
            boundary: boundary
        )

        let audioData = try Data(contentsOf: audioURL)
        body.appendMultipartFile(
            name: "audio",
            filename: audioURL.lastPathComponent,
            contentType: contentType(for: audioURL),
            data: audioData,
            boundary: boundary
        )
        body.appendString("--\(boundary)--\r\n")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(DictateResponse.self, from: data)
    }

    func regenerateHistory(id: UUID, editedText: String?, profile: String?) async throws -> HistoryDetail {
        var request = URLRequest(url: endpoint("/v1/history/\(id.uuidString)/regenerate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            RegenerateRequest(
                editedText: editedText,
                profile: profile,
                // Standard regeneration is entirely local. The Ollama model
                // belongs only to AI Compose regeneration, which has no profile.
                model: profile == nil ? selectedModel : nil
            )
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(HistoryDetail.self, from: data)
    }

    func updateDelivery(id: UUID, status: DeliveryStatus) async throws -> DeliveryUpdateResponse {
        guard status == .inserted || status == .copiedToClipboard else {
            throw DictationClientError.invalidDeliveryStatus
        }

        var request = URLRequest(url: endpoint("/v1/history/\(id.uuidString)/delivery"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(DeliveryUpdateRequest(status: status))

        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(DeliveryUpdateResponse.self, from: data)
    }

    private func endpoint(_ path: String) -> URL {
        baseURL.appending(path: path)
    }

    private var selectedModel: String? {
        let model = modelSelection?.selectedAIModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        return model?.isEmpty == false ? model : nil
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw DictationClientError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            if let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data) {
                throw DictationClientError.api(
                    statusCode: httpResponse.statusCode,
                    code: envelope.error.code,
                    message: envelope.error.message
                )
            }
            throw DictationClientError.httpStatus(httpResponse.statusCode)
        }
    }
}

enum DictationClientError: LocalizedError {
    case invalidBaseURL
    case invalidResponse
    case invalidDeliveryStatus
    case httpStatus(Int)
    case api(statusCode: Int, code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            "Enter a valid backend URL."
        case .invalidResponse:
            "The backend returned a response Kylian couldn't read. Try again."
        case .invalidDeliveryStatus:
            "Only completed delivery outcomes can be reported."
        case .httpStatus(let statusCode):
            "The backend returned an unexpected response (HTTP \(statusCode)). Try again."
        case .api(_, let code, let message):
            Self.apiGuidance[code] ?? message
        }
    }

    /// Calm, actionable messages keyed by the backend's stable error codes.
    /// Unknown codes fall back to the backend's own message, without the
    /// machine-readable code or HTTP status.
    private static let apiGuidance: [String: String] = [
        "no_speech_detected":
            "No speech was detected. Check Sound > Input or reconnect the selected microphone, then try again.",
        "missing_audio":
            "The recording never reached the backend. Try again.",
        "unsupported_audio_format":
            "The backend didn't understand the recording. Try again.",
        "invalid_audio":
            "The recording couldn't be read. Try again.",
        "upload_too_large":
            "That recording was too large. Try a shorter dictation.",
        "audio_too_long":
            "That dictation was too long. Try a shorter one.",
        "audio_processing_timeout":
            "Preparing the audio took too long. Try again.",
        "audio_processing_failed":
            "The backend couldn't prepare the audio. Try again.",
        "ffmpeg_binary_missing":
            "The backend can't find FFmpeg. Re-run the backend setup, then restart it.",
        "transcription_binary_missing":
            "The backend can't find whisper.cpp. Run scripts/bootstrap-whisper-cpp.sh, then restart it.",
        "model_file_missing":
            "The transcription model is missing. Run scripts/bootstrap-whisper-cpp.sh, then restart the backend.",
        "transcription_timeout":
            "Transcription took too long. Try a shorter dictation.",
        "transcription_failed":
            "Transcription failed. Check the backend log, then try again.",
        "invalid_language":
            "The backend rejected the recording's language. Try again.",
        "invalid_profile":
            "The active profile no longer exists. Choose a profile in Kylian, then try again.",
        "ai_engine_disabled":
            "Local AI features are off. Enable them in Settings, then try again.",
        "rewrite_model_unavailable":
            "The selected AI model is unavailable. Choose an installed model in Settings > Local Engine, then try again.",
        "history_failed":
            "The backend couldn't save this dictation. Check its log, then try again.",
        "internal_error":
            "Something went wrong in the backend. Check its log, then try again."
    ]

    /// The user-facing message for any failure surfaced by the dictation
    /// workflow, including connectivity failures that never carry an API code.
    static func failureMessage(for error: Error) -> String {
        if let clientError = error as? DictationClientError,
           let description = clientError.errorDescription {
            return description
        }
        if let urlError = error as? URLError, urlError.isBackendConnectivityFailure {
            return "Kylian couldn't reach the backend. Start it with scripts/dev.sh, then try again."
        }
        return error.localizedDescription
    }

    /// Concise AI Compose failure messages keyed by the typed compose error
    /// code. Every message makes clear that no result was inserted and that
    /// the spoken request survived in history for regeneration.
    static func composeFailureMessage(for code: ComposeErrorCode?) -> String {
        switch code {
        case .ollamaUnavailable:
            "The local AI engine isn't running. Nothing was inserted; your request is saved in History."
        case .composeModelUnavailable:
            "The selected AI model is unavailable. Choose an installed model in Settings > Local Engine. Nothing was inserted; your request is saved in History."
        case .composeTimeout:
            "AI Compose took too long. Nothing was inserted; your request is saved in History."
        case .composeFailed, nil:
            "AI Compose couldn't create a result. Nothing was inserted; your request is saved in History."
        }
    }
}

private struct RegenerateRequest: Encodable {
    let editedText: String?
    let profile: String?
    let model: String?

    enum CodingKeys: String, CodingKey {
        case editedText = "edited_text"
        case profile
        case model
    }
}

private extension URLError {
    var isBackendConnectivityFailure: Bool {
        [
            .cannotConnectToHost,
            .cannotFindHost,
            .networkConnectionLost,
            .notConnectedToInternet
        ].contains(code)
    }
}

private struct DeliveryUpdateRequest: Encodable {
    let status: DeliveryStatus
}

private extension Data {
    mutating func appendMultipartField(name: String, value: String, boundary: String) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        appendString("\(value)\r\n")
    }

    mutating func appendMultipartFile(
        name: String,
        filename: String,
        contentType: String,
        data: Data,
        boundary: String
    ) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        appendString("Content-Type: \(contentType)\r\n\r\n")
        append(data)
        appendString("\r\n")
    }

    mutating func appendString(_ value: String) {
        append(Data(value.utf8))
    }
}

private func contentType(for fileURL: URL) -> String {
    switch fileURL.pathExtension.lowercased() {
    case "wav":
        "audio/wav"
    case "webm":
        "audio/webm"
    case "m4a", "mp4":
        "audio/mp4"
    case "flac":
        "audio/flac"
    case "mp3", "mpeg":
        "audio/mpeg"
    default:
        "application/octet-stream"
    }
}
