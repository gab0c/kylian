import Foundation

struct DictationAPI {
    var baseURL: URL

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
        profile: String,
        language: String,
        rewrite: Bool
    ) async throws -> DictateResponse {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint("/v1/dictate"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.appendMultipartField(name: "profile", value: profile, boundary: boundary)
        if !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body.appendMultipartField(name: "language", value: language, boundary: boundary)
        }
        body.appendMultipartField(name: "rewrite", value: rewrite ? "true" : "false", boundary: boundary)
        body.appendMultipartField(
            name: "client_metadata",
            value: #"{"name":"swiftui-test-client","platform":"macos"}"#,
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

    private func endpoint(_ path: String) -> URL {
        baseURL.appending(path: path)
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
    case httpStatus(Int)
    case api(statusCode: Int, code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            "Enter a valid backend URL."
        case .invalidResponse:
            "The backend returned an invalid response."
        case .httpStatus(let statusCode):
            "Request failed with HTTP \(statusCode)."
        case .api(let statusCode, let code, let message):
            "\(message) (\(code), HTTP \(statusCode))"
        }
    }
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
