import Foundation

/// Hands each dictation to the phone's own model or to a computer, whichever the node is.
public struct NodeRouter: NodeTransport {
    public static let shared = NodeRouter()

    public func status(of node: TranscriptionNode) async -> NodeStatus {
        switch node.kind {
        case .computer: return await ParakeetClient.shared.status(of: node)
        case .thisDevice: return await OnDeviceSpeech.status(language: node.language)
        }
    }

    public func openStream(to node: TranscriptionNode, options: DictationOptions) async throws -> any NodeStream {
        switch node.kind {
        case .computer: return try await ParakeetClient.shared.openStream(to: node, options: options)
        case .thisDevice: return try await OnDeviceSpeech.openStream(language: node.language, options: options)
        }
    }

    public func transcribe(
        pcm: Data, on node: TranscriptionNode, options: DictationOptions
    ) async throws -> TranscriptionResponse {
        guard node.kind == .thisDevice else {
            return try await ParakeetClient.shared.transcribe(pcm: pcm, on: node, options: options)
        }
        let stream = try await OnDeviceSpeech.openStream(language: node.language, options: options)
        return try await withTaskCancellationHandler {
            try await stream.send(pcm)
            return try await stream.finish()
        } onCancel: {
            stream.cancel()
        }
    }
}
