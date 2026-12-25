import CoreML
import FluidAudio
import Foundation

/// Parakeet Ultra: NVIDIA's speech model as trained further by Moondream. It runs inside the
/// process that loads it, on the Neural Engine, and hears which language is spoken by itself.
public actor Parakeet {
    public static let sampleRate = 16_000
    public static let downloadBytes: Int64 = 632_200_000

    /// Every language it was trained on.
    public static let languages: Set<String> = [
        "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it",
        "lt", "lv", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk",
    ]

    private let manager: AsrManager

    private init(_ manager: AsrManager) {
        self.manager = manager
    }

    // MARK: - Files

    /// The folder of its own that it gets inside `folder`.
    public static func directory(in folder: URL) -> URL {
        folder.appendingPathComponent(Repo.parakeetUltra.folderName, isDirectory: true)
    }

    public static func isDownloaded(in folder: URL) -> Bool {
        AsrModels.modelsExist(at: directory(in: folder), version: .ultra)
    }

    /// Downloads whatever is missing. A download that stopped carries on where it was.
    public static func download(to folder: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try await ModelHub.download(.parakeetUltra, to: folder) { onProgress($0.fractionCompleted) }
        guard isDownloaded(in: folder) else { throw CocoaError(.fileReadCorruptFile) }
    }

    // MARK: - Transcribing

    /// Never uses the network. The first time takes a while, because iOS compiles the model.
    public static func load(from folder: URL) async throws -> Parakeet {
        let models = try await withCheckedThrowingContinuation { continuation in
            // Core ML blocks the thread it loads on.
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try AsrModels.loadLocal(from: directory(in: folder), version: .ultra) })
            }
        }
        // One stretch of audio at a time, because a keyboard has little memory.
        let manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: 1))
        try await manager.loadModels(models)
        return Parakeet(manager)
    }

    /// - Parameters:
    ///   - pcm: 16-bit mono samples at `sampleRate`.
    ///   - words: names and jargon to listen for.
    public func transcribe(_ pcm: Data, listeningFor words: [String] = []) async throws -> String {
        // Speech that starts or ends right at the edge gets misheard, so give it some silence.
        let edge = [Float](repeating: 0, count: Self.sampleRate * 3 / 10)
        var samples = edge + pcm.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_768 }
        } + edge
        // It refuses anything shorter.
        let shortest = ASRConstants.minimumRequiredSamples(forSampleRate: Self.sampleRate)
        if samples.count < shortest {
            samples += [Float](repeating: 0, count: shortest - samples.count)
        }
        // With so little to go on, it would hear these words in anything.
        let isLongEnough = pcm.count / 2 >= Self.sampleRate * 2
        let words = isLongEnough ? words : []
        await manager.setCustomVocabulary(words.map { CustomVocabularyTerm(text: $0) })
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(samples, decoderState: &state).text
    }
}
