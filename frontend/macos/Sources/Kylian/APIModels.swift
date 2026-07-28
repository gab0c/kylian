import Foundation

enum DictationMode: String, Codable, Hashable {
    case standard
    case aiCompose = "ai_compose"
}

enum CleanupStatus: String, Codable, Hashable {
    case pending
    case applied
    case skipped
    case failed
    case unknown
}

enum ComposeStatus: String, Codable, Hashable {
    case pending
    case applied
    case failed
}

enum ComposeErrorCode: String, Codable, Hashable {
    case ollamaUnavailable = "ollama_unavailable"
    case composeModelUnavailable = "compose_model_unavailable"
    case composeTimeout = "compose_timeout"
    case composeFailed = "compose_failed"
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
    let composeStatus: ComposeStatus?
    let composeErrorCode: ComposeErrorCode?
    let deliveryStatus: DeliveryStatus
    let timings: Timings
    let clientMetadata: ClientMetadata?
    let revisionGroupId: UUID
    let version: UInt32
    let versionCount: UInt32

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case mode
        case profile
        case language
        case textPreview = "text_preview"
        case cleanupStatus = "cleanup_status"
        case rewriteErrorCode = "rewrite_error_code"
        case composeStatus = "compose_status"
        case composeErrorCode = "compose_error_code"
        case deliveryStatus = "delivery_status"
        case timings
        case clientMetadata = "client_metadata"
        case revisionGroupId = "revision_group_id"
        case version
        case versionCount = "version_count"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        mode = try container.decode(DictationMode.self, forKey: .mode)
        profile = try container.decode(String.self, forKey: .profile)
        language = try container.decode(String.self, forKey: .language)
        textPreview = try container.decode(String.self, forKey: .textPreview)
        cleanupStatus = try container.decode(CleanupStatus.self, forKey: .cleanupStatus)
        rewriteErrorCode = try container.decodeIfPresent(RewriteErrorCode.self, forKey: .rewriteErrorCode)
        composeStatus = try container.decodeIfPresent(ComposeStatus.self, forKey: .composeStatus)
        composeErrorCode = try container.decodeIfPresent(ComposeErrorCode.self, forKey: .composeErrorCode)
        deliveryStatus = try container.decode(DeliveryStatus.self, forKey: .deliveryStatus)
        timings = try container.decode(Timings.self, forKey: .timings)
        clientMetadata = try container.decodeIfPresent(ClientMetadata.self, forKey: .clientMetadata)
        revisionGroupId = try container.decodeIfPresent(UUID.self, forKey: .revisionGroupId) ?? id
        version = try container.decodeIfPresent(UInt32.self, forKey: .version) ?? 1
        versionCount = try container.decodeIfPresent(UInt32.self, forKey: .versionCount) ?? 1
    }
}

struct HistoryVersionSummary: Decodable, Identifiable, Hashable {
    let id: UUID
    let version: UInt32
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case version
        case createdAt = "created_at"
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
    let composeStatus: ComposeStatus?
    let composeErrorCode: ComposeErrorCode?
    let deliveryStatus: DeliveryStatus
    let timings: Timings
    let clientMetadata: ClientMetadata?
    let revisionGroupId: UUID
    let parentJobId: UUID?
    let version: UInt32
    let versions: [HistoryVersionSummary]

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
        case composeStatus = "compose_status"
        case composeErrorCode = "compose_error_code"
        case deliveryStatus = "delivery_status"
        case timings
        case clientMetadata = "client_metadata"
        case revisionGroupId = "revision_group_id"
        case parentJobId = "parent_job_id"
        case version
        case versions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        mode = try container.decode(DictationMode.self, forKey: .mode)
        profile = try container.decode(String.self, forKey: .profile)
        language = try container.decode(String.self, forKey: .language)
        rawText = try container.decode(String.self, forKey: .rawText)
        finalText = try container.decode(String.self, forKey: .finalText)
        cleanupStatus = try container.decode(CleanupStatus.self, forKey: .cleanupStatus)
        rewriteErrorCode = try container.decodeIfPresent(RewriteErrorCode.self, forKey: .rewriteErrorCode)
        composeStatus = try container.decodeIfPresent(ComposeStatus.self, forKey: .composeStatus)
        composeErrorCode = try container.decodeIfPresent(ComposeErrorCode.self, forKey: .composeErrorCode)
        deliveryStatus = try container.decode(DeliveryStatus.self, forKey: .deliveryStatus)
        timings = try container.decode(Timings.self, forKey: .timings)
        clientMetadata = try container.decodeIfPresent(ClientMetadata.self, forKey: .clientMetadata)
        revisionGroupId = try container.decodeIfPresent(UUID.self, forKey: .revisionGroupId) ?? id
        parentJobId = try container.decodeIfPresent(UUID.self, forKey: .parentJobId)
        version = try container.decodeIfPresent(UInt32.self, forKey: .version) ?? 1
        versions = try container.decodeIfPresent([HistoryVersionSummary].self, forKey: .versions) ?? []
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
    let composeStatus: ComposeStatus?
    let composeErrorCode: ComposeErrorCode?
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
        case composeStatus = "compose_status"
        case composeErrorCode = "compose_error_code"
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
