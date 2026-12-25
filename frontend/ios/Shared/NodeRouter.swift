import Foundation

/// Hands each dictation to the phone's own model or to a computer, whichever the node is.
public struct NodeRouter: NodeTransport {
    public static let shared = NodeRouter()

    public func status(of node: TranscriptionNode) async -> NodeStatus {
        guard node.kind == .thisDevice else { return await ParakeetClient.shared.status(of: node) }
        guard node.model == .parakeet else { return await OnDeviceSpeech.status(languages: node.languages) }
        if await PhoneParakeet.shared.isUsable {
            return .ready(HealthResponse(
                status: "ok", ready: true, model: SpeechModel.parakeet.title, sampleRate: 16_000,
                device: "iPhone", authRequired: false, uptimeSeconds: 0, languages: Array(PhoneParakeet.languages)
            ))
        }
        // Apple's model stands in until Parakeet is ready.
        if OnDeviceSpeech.isSupported { return await OnDeviceSpeech.status(languages: node.languages) }
        guard PhoneParakeet.isSupported else { return .unreachable("This iPhone can't transcribe on its own") }
        return PhoneParakeet.isDownloaded ? .loading : .needsDownload
    }

    public func openStream(to node: TranscriptionNode, options: DictationOptions) async throws -> any NodeStream {
        guard node.kind == .thisDevice else {
            return try await ParakeetClient.shared.openStream(to: node, options: options)
        }
        if node.model == .parakeet, await PhoneParakeet.shared.isUsable {
            return PhoneParakeet.openStream(languages: node.languages, options: options)
        }
        return try await OnDeviceSpeech.openStream(languages: node.languages, options: options)
    }

    public func transcribe(
        pcm: Data, on node: TranscriptionNode, options: DictationOptions
    ) async throws -> TranscriptionResponse {
        guard node.kind == .thisDevice else {
            return try await ParakeetClient.shared.transcribe(pcm: pcm, on: node, options: options)
        }
        let stream = try await openStream(to: node, options: options)
        do {
            return try await finish(stream, with: pcm)
        } catch where node.model == .parakeet && !Task.isCancelled && OnDeviceSpeech.isSupported {
            // This is the last chance for the audio, so let the phone's other model try.
            return try await finish(OnDeviceSpeech.openStream(languages: node.languages, options: options), with: pcm)
        }
    }

    private func finish(_ stream: any NodeStream, with pcm: Data) async throws -> TranscriptionResponse {
        try await withTaskCancellationHandler {
            try await stream.send(pcm)
            return try await stream.finish()
        } onCancel: {
            stream.cancel()
        }
    }
}
