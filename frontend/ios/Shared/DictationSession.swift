import Foundation

public struct DictationOptions: Sendable {
    public var mode: TranscriptionMode
    public var dictionary: [DictionaryEntry]
    public var context: String?
    public var smartSpacing: Bool

    public init(mode: TranscriptionMode, dictionary: [DictionaryEntry], context: String?, smartSpacing: Bool) {
        self.mode = mode
        self.dictionary = dictionary
        self.context = context
        self.smartSpacing = smartSpacing
    }
}

/// An open stream to one node. `cancel` must make a pending `send` or `finish` throw.
public protocol NodeStream: Sendable {
    func send(_ pcm: Data) async throws
    func finish() async throws -> TranscriptionResponse
    func cancel()
}

public protocol NodeTransport: Sendable {
    func openStream(to node: TranscriptionNode, options: DictationOptions) async throws -> any NodeStream
    func transcribe(pcm: Data, on node: TranscriptionNode, options: DictationOptions) async throws -> TranscriptionResponse
}

/// One dictation. Streams audio to the best node while the user talks, and keeps all of
/// it until there is a transcript, so another node can take over at any point.
public actor DictationSession {
    private let nodes: [TranscriptionNode]
    private let options: DictationOptions
    private let useStreaming: Bool
    private let directory: NodeDirectory
    private let transport: any NodeTransport
    private let checkInterval: Duration

    private var pcm = Data()
    private var sentBytes = 0
    private var stream: (node: TranscriptionNode, connection: any NodeStream)?
    private var streamFailures: Set<UUID> = []
    private var connecting: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var isFinishing = false
    private var isCancelled = false

    private static let maxMessageBytes = 64 * 1024
    private static let minimumBytes = 640

    public init(
        nodes: [TranscriptionNode],
        options: DictationOptions,
        useStreaming: Bool = true,
        directory: NodeDirectory = .shared,
        transport: any NodeTransport = NodeRouter.shared,
        checkInterval: Duration = .seconds(1.5)
    ) {
        self.nodes = nodes
        self.options = options
        self.useStreaming = useStreaming
        self.directory = directory
        self.transport = transport
        self.checkInterval = checkInterval
    }

    public func open() {
        guard useStreaming, connecting == nil, !isFinishing, !isCancelled else { return }
        connecting = Task { await connect() }
    }

    public func appendPCMChunk(_ chunk: Data) {
        guard !isFinishing, !isCancelled, !chunk.isEmpty else { return }
        pcm.append(chunk)
        sendPending()
    }

    public func finish() async throws -> TranscriptionResponse {
        isFinishing = true
        watching?.cancel()
        guard pcm.count >= Self.minimumBytes else {
            cancel()
            throw ParakeetError.emptyAudio
        }
        guard !nodes.isEmpty else { throw ParakeetError.noNodes }

        await connecting?.value
        if let stream {
            do {
                let response = try await whileUp(stream.node, cancel: { stream.connection.cancel() }) {
                    await self.sending?.value
                    return try await stream.connection.finish()
                }
                stream.connection.cancel()
                return response.from(stream.node, options: options)
            } catch {
                // The audio is still here, so upload it below.
                stream.connection.cancel()
                self.stream = nil
                return try await upload(tryingLast: stream.node)
            }
        }
        return try await upload()
    }

    public func cancel() {
        isCancelled = true
        connecting?.cancel()
        sending?.cancel()
        watching?.cancel()
        stream?.connection.cancel()
        stream = nil
        pcm.removeAll()
    }

    // MARK: - Streaming

    private func connect() async {
        while !isCancelled {
            let candidates = nodes.filter { !streamFailures.contains($0.id) }
            guard let node = await directory.best(of: candidates) else { return }
            guard !isCancelled else { return }
            do {
                let connection = try await transport.openStream(to: node, options: options)
                guard !isCancelled else { return connection.cancel() }
                stream = (node, connection)
                sentBytes = 0
                sendPending()
                watch(node, connection)
                return
            } catch {
                streamFailures.insert(node.id)
            }
        }
    }

    /// A computer that falls asleep leaves its connection open, so ask while the user talks.
    private func watch(_ node: TranscriptionNode, _ connection: any NodeStream) {
        guard !isFinishing else { return }
        watching = Task {
            while true {
                try? await Task.sleep(for: checkInterval)
                guard !Task.isCancelled else { return }
                let isUp = await directory.isStillUp(node)
                guard !Task.isCancelled else { return }
                if !isUp { return streamDropped(node, connection) }
            }
        }
    }

    /// Sends whatever the node has not had yet, one message at a time and in order.
    private func sendPending() {
        guard sending == nil, let stream else { return }
        sending = Task {
            var failed = false
            while !isCancelled, self.stream?.node.id == stream.node.id, sentBytes < pcm.count {
                let end = min(sentBytes + Self.maxMessageBytes, pcm.count)
                let message = pcm.subdata(in: sentBytes..<end)
                sentBytes = end
                do {
                    try await stream.connection.send(message)
                } catch {
                    failed = true
                    break
                }
            }
            sending = nil
            if failed { streamDropped(stream.node, stream.connection) }
            // Another node may have connected while this one was still busy.
            if self.stream?.node.id != stream.node.id { sendPending() }
        }
    }

    private func streamDropped(_ node: TranscriptionNode, _ connection: any NodeStream) {
        connection.cancel()
        streamFailures.insert(node.id)
        guard stream?.node.id == node.id else { return }
        // While finishing, `finish` sees the failure itself and uploads instead.
        guard !isFinishing, !isCancelled else { return }
        watching?.cancel()
        stream = nil
        connecting = Task { await connect() }
    }

    // MARK: - Upload

    /// - Parameter failed: a node that just failed to finish. It may still say it is ready, so
    ///   the others go first. It stays in the list, because it may be the only one.
    private func upload(tryingLast failed: TranscriptionNode? = nil) async throws -> TranscriptionResponse {
        var candidates = nodes.filter { $0.id != failed?.id } + nodes.filter { $0.id == failed?.id }
        var lastError: Error?
        while !isCancelled {
            var next = await directory.best(of: candidates)
            if next == nil {
                // Giving up loses the dictation, so make sure first.
                next = await directory.best(of: candidates, ignoringRecentChecks: true)
            }
            guard let node = next else { break }
            do {
                let request = Task { [transport, pcm, options] in
                    try await transport.transcribe(pcm: pcm, on: node, options: options)
                }
                let response = try await whileUp(node, cancel: { request.cancel() }) {
                    try await request.value
                }
                return response.from(node, options: options)
            } catch {
                lastError = error
                candidates.removeAll { $0.id == node.id }
            }
        }
        if isCancelled { throw ParakeetError.cancelled }
        if let lastError { throw lastError }
        let computers = nodes.filter { $0.kind == .computer }
        throw computers.isEmpty ? ParakeetError.phoneNotReady : .noNodeAnswered(computers.map(\.displayName))
    }

    /// Runs `work`, and cancels it if the node stops answering. A slow node is left alone:
    /// an old laptop may need a while for a long recording.
    private func whileUp<T: Sendable>(
        _ node: TranscriptionNode,
        cancel: @escaping @Sendable () -> Void,
        work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let watchdog = Task { [directory, checkInterval] in
            while true {
                try await Task.sleep(for: checkInterval)
                if await !directory.isStillUp(node) {
                    try Task.checkCancellation()
                    cancel()
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        return try await work()
    }
}
