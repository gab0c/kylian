import Foundation

struct HealthResponse: Decodable {
    let status: String
    let components: HealthComponents
}

struct HealthComponents: Decodable {
    let ffmpeg: String
    let whisper: String
    let model: String
    let ollama: String
    let history: String
}

struct ProfilesResponse: Decodable {
    let defaultProfile: String
    let profiles: [RewriteProfile]

    enum CodingKeys: String, CodingKey {
        case defaultProfile = "default_profile"
        case profiles
    }
}

struct RewriteProfile: Decodable, Identifiable, Hashable {
    let id: String
    let description: String
    let rewrites: Bool
}

struct HistoryListResponse: Decodable {
    let items: [HistorySummary]
    let limit: UInt32
    let offset: UInt32
    let total: UInt64
}

struct HistorySummary: Decodable, Identifiable, Hashable {
    let id: UUID
    let createdAt: String
    let profile: String
    let language: String
    let textPreview: String
    let timings: Timings
    let clientMetadata: ClientMetadata?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case profile
        case language
        case textPreview = "text_preview"
        case timings
        case clientMetadata = "client_metadata"
    }
}

struct HistoryDetail: Decodable, Identifiable, Hashable {
    let id: UUID
    let createdAt: String
    let profile: String
    let language: String
    let rawText: String
    let finalText: String
    let timings: Timings
    let clientMetadata: ClientMetadata?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case profile
        case language
        case rawText = "raw_text"
        case finalText = "final_text"
        case timings
        case clientMetadata = "client_metadata"
    }
}

struct ClientMetadata: Decodable, Hashable {
    let name: String?
    let platform: String?
}

struct DictateResponse: Decodable {
    let id: UUID
    let rawText: String
    let finalText: String
    let profile: String
    let language: String
    let timings: Timings

    enum CodingKeys: String, CodingKey {
        case id
        case rawText = "raw_text"
        case finalText = "final_text"
        case profile
        case language
        case timings
    }
}

struct Timings: Decodable, Hashable {
    let transcriptionMs: UInt64
    let rewriteMs: UInt64
    let totalMs: UInt64

    enum CodingKeys: String, CodingKey {
        case transcriptionMs = "transcription_ms"
        case rewriteMs = "rewrite_ms"
        case totalMs = "total_ms"
    }
}

struct APIErrorEnvelope: Decodable {
    let error: APIErrorBody
}

struct APIErrorBody: Decodable {
    let code: String
    let message: String
}
