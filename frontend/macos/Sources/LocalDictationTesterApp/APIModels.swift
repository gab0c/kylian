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

struct Timings: Decodable {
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
