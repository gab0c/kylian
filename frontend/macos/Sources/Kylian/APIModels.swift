import Foundation

enum DictationMode: String, Codable, Hashable {
    case standard
}

enum CleanupStatus: String, Codable, Hashable {
    case pending
    case applied
    case skipped
    case failed
    case unknown
}

enum RewriteErrorCode: String, Codable, Hashable {
    case ollamaUnavailable = "ollama_unavailable"
    case rewriteModelUnavailable = "rewrite_model_unavailable"
    case rewriteTimeout = "rewrite_timeout"
    case rewriteFailed = "rewrite_failed"
}

enum DeliveryStatus: String, Codable, Hashable {
    case pending
    case inserted
    case copiedToClipboard = "copied_to_clipboard"
}

struct HealthResponse: Decodable, Hashable {
    let status: String
    let components: HealthComponents
}

struct HealthComponents: Decodable, Hashable {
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
    let name: String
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
    let mode: DictationMode
    let profile: String
    let language: String
    let textPreview: String
    let cleanupStatus: CleanupStatus
    let rewriteErrorCode: RewriteErrorCode?
    let deliveryStatus: DeliveryStatus
    let timings: Timings
    let clientMetadata: ClientMetadata?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case mode
        case profile
        case language
        case textPreview = "text_preview"
        case cleanupStatus = "cleanup_status"
        case rewriteErrorCode = "rewrite_error_code"
        case deliveryStatus = "delivery_status"
        case timings
        case clientMetadata = "client_metadata"
    }
}

struct HistoryDetail: Decodable, Identifiable, Hashable {
    let id: UUID
    let createdAt: String
    let mode: DictationMode
    let profile: String
    let language: String
    let rawText: String
    let finalText: String
    let cleanupStatus: CleanupStatus
    let rewriteErrorCode: RewriteErrorCode?
    let deliveryStatus: DeliveryStatus
    let timings: Timings
    let clientMetadata: ClientMetadata?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case mode
        case profile
        case language
        case rawText = "raw_text"
        case finalText = "final_text"
        case cleanupStatus = "cleanup_status"
        case rewriteErrorCode = "rewrite_error_code"
        case deliveryStatus = "delivery_status"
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
    let mode: DictationMode
    let profile: String
    let language: String
    let cleanupStatus: CleanupStatus
    let rewriteErrorCode: RewriteErrorCode?
    let deliveryStatus: DeliveryStatus
    let timings: Timings

    enum CodingKeys: String, CodingKey {
        case id
        case rawText = "raw_text"
        case finalText = "final_text"
        case mode
        case profile
        case language
        case cleanupStatus = "cleanup_status"
        case rewriteErrorCode = "rewrite_error_code"
        case deliveryStatus = "delivery_status"
        case timings
    }
}

struct DeliveryUpdateResponse: Decodable, Hashable {
    let id: UUID
    let deliveryStatus: DeliveryStatus

    enum CodingKeys: String, CodingKey {
        case id
        case deliveryStatus = "delivery_status"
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
