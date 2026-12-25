import Foundation

/// A speech model that runs on the phone itself.
public enum SpeechModel: String, Codable, CaseIterable, Sendable {
    /// Part of iOS 26 and later.
    case apple
    case parakeet

    public static var `default`: Self { OnDeviceSpeech.isSupported ? .apple : .parakeet }

    public var title: String {
        switch self {
        case .apple: "Apple"
        case .parakeet: "Parakeet Ultra"
        }
    }
}

/// Something that can transcribe. Position in the user's list is its priority.
public struct TranscriptionNode: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case computer
        case thisDevice
    }

    public var id: UUID
    public var kind: Kind
    public var name: String
    public var address: String
    public var token: String
    public var isEnabled: Bool
    /// What this device transcribes with. Computers decide that themselves.
    public var model: SpeechModel
    /// What the user speaks. Not saved here: `SharedStore` fills it in for a dictation.
    public var languages: [String] = []

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, address, token, isEnabled, model
    }

    public init(
        id: UUID = UUID(),
        kind: Kind = .computer,
        name: String = "",
        address: String = "",
        token: String = "",
        isEnabled: Bool = true,
        model: SpeechModel = .default
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.address = address
        self.token = token
        self.isEnabled = isEnabled
        self.model = model
    }

    /// Lists saved before the phone could transcribe have no kind, and later ones no model.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .computer
        name = try values.decode(String.self, forKey: .name)
        address = try values.decode(String.self, forKey: .address)
        token = try values.decode(String.self, forKey: .token)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        model = try values.decodeIfPresent(SpeechModel.self, forKey: .model) ?? .default
    }

    /// Fixed ID, so the app and keyboard agree on it before either has saved it.
    public static let thisDevice = TranscriptionNode(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        kind: .thisDevice
    )

    public var baseURL: URL? {
        guard kind == .computer else { return nil }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Whether a dictation may use it.
    public var isUsable: Bool {
        isEnabled && (kind == .thisDevice || baseURL != nil)
    }

    /// The given name, or the computer's name from its address.
    public var displayName: String {
        if kind == .thisDevice { return "This iPhone" }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        guard let host = baseURL?.host else { return "Unnamed node" }
        return host.split(separator: ".").first.map(String.init) ?? host
    }
}

public enum NodeStatus: Sendable {
    case ready(HealthResponse)
    case loading
    /// This device only: its speech model has not been downloaded yet.
    case needsDownload
    case unreachable(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// Knows which nodes are up, and picks the best one.
public actor NodeDirectory {
    public static let shared = NodeDirectory { await NodeRouter.shared.status(of: $0) }

    private struct Entry {
        let status: NodeStatus
        let checkedAt: Date
    }

    private enum Event: Sendable {
        case checked(Int, NodeStatus)
        case graceEnded
    }

    private let probe: @Sendable (TranscriptionNode) async -> NodeStatus
    private let maxAge: TimeInterval
    private let grace: Duration
    /// Keyed by the whole node, so editing its address or token forgets its status.
    private var entries: [TranscriptionNode: Entry] = [:]

    /// - Parameters:
    ///   - maxAge: how long a check is trusted, in seconds.
    ///   - grace: how long a preferred node may still answer after a lesser one has.
    public init(
        maxAge: TimeInterval = 30,
        grace: Duration = .seconds(1.5),
        probe: @escaping @Sendable (TranscriptionNode) async -> NodeStatus
    ) {
        self.maxAge = maxAge
        self.grace = grace
        self.probe = probe
    }

    /// The first node in the list that is ready, or nil when none is. One that doesn't know
    /// all of the user's languages writes nonsense half of the time, so it comes after the rest.
    public func best(of nodes: [TranscriptionNode], ignoringRecentChecks: Bool = false) async -> TranscriptionNode? {
        guard !nodes.isEmpty else { return nil }
        if !ignoringRecentChecks {
            let known = nodes.map(recentStatus)
            let firstUnknown = known.firstIndex { $0 == nil } ?? known.endIndex
            let best = Self.best(of: nodes, known)
            if firstUnknown == known.endIndex { return best.map { nodes[$0.index] } }
            if let best, best.index < firstUnknown, best.missing == 0 { return nodes[best.index] }
        }

        return await withTaskGroup(of: Event.self) { group in
            for (index, node) in nodes.enumerated() {
                group.addTask { [probe] in .checked(index, await probe(node)) }
            }
            defer { group.cancelAll() }

            var statuses = [NodeStatus?](repeating: nil, count: nodes.count)
            var graceStarted = false
            var graceEnded = false
            while let event = await group.next() {
                switch event {
                case .checked(let index, let status):
                    statuses[index] = status
                    record(status, for: nodes[index])
                case .graceEnded:
                    graceEnded = true
                }

                let hasAll = statuses.allSatisfy { $0 != nil }
                if let best = Self.best(of: nodes, statuses) {
                    let isSettled = best.missing == 0 && statuses[..<best.index].allSatisfy { $0 != nil }
                    if hasAll || graceEnded || isSettled { return nodes[best.index] }
                    if !graceStarted {
                        graceStarted = true
                        group.addTask { [grace] in
                            try? await Task.sleep(for: grace)
                            return .graceEnded
                        }
                    }
                } else if hasAll {
                    return nil
                }
            }
            return nil
        }
    }

    /// The ready node that misses the fewest of the user's languages, and the first of those.
    static func best(
        of nodes: [TranscriptionNode], _ statuses: [NodeStatus?]
    ) -> (index: Int, missing: Int)? {
        zip(nodes, statuses).enumerated().compactMap { index, pair -> (index: Int, missing: Int)? in
            guard case .ready(let health)? = pair.1 else { return nil }
            return (index, health.missing(of: pair.0.languages).count)
        }
        .min { ($0.missing, $0.index) < ($1.missing, $1.index) }
    }

    /// Checks every node now.
    public func refresh(_ nodes: [TranscriptionNode]) async -> [UUID: NodeStatus] {
        await withTaskGroup(of: (TranscriptionNode, NodeStatus).self) { group in
            for node in nodes {
                group.addTask { [probe] in (node, await probe(node)) }
            }
            var statuses: [UUID: NodeStatus] = [:]
            for await (node, status) in group {
                record(status, for: node)
                statuses[node.id] = status
            }
            return statuses
        }
    }

    /// Checks one node now, for a dictation that is waiting on it.
    public func isStillUp(_ node: TranscriptionNode) async -> Bool {
        let status = await probe(node)
        record(status, for: node)
        return status.isReady
    }

    private func recentStatus(_ node: TranscriptionNode) -> NodeStatus? {
        guard let entry = entries[node], Date().timeIntervalSince(entry.checkedAt) < maxAge else { return nil }
        return entry.status
    }

    private func record(_ status: NodeStatus, for node: TranscriptionNode) {
        // A check that was called off says nothing about the node.
        guard !Task.isCancelled else { return }
        entries[node] = Entry(status: status, checkedAt: Date())
    }
}
