import Foundation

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
    /// The language this device listens for, or nil for the one the phone is set to.
    /// Computers detect it themselves.
    public var language: String?

    public init(
        id: UUID = UUID(),
        kind: Kind = .computer,
        name: String = "",
        address: String = "",
        token: String = "",
        isEnabled: Bool = true,
        language: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.address = address
        self.token = token
        self.isEnabled = isEnabled
        self.language = language
    }

    /// Lists saved before the phone could transcribe have no kind.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .computer
        name = try values.decode(String.self, forKey: .name)
        address = try values.decode(String.self, forKey: .address)
        token = try values.decode(String.self, forKey: .token)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        language = try values.decodeIfPresent(String.self, forKey: .language)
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

    /// The first node in the list that is ready, or nil when none is.
    public func best(of nodes: [TranscriptionNode], ignoringRecentChecks: Bool = false) async -> TranscriptionNode? {
        guard !nodes.isEmpty else { return nil }
        if !ignoringRecentChecks {
            let known = nodes.map(recentStatus)
            let firstUnknown = known.firstIndex { $0 == nil } ?? known.endIndex
            if let ready = known[..<firstUnknown].firstIndex(where: { $0?.isReady == true }) {
                return nodes[ready]
            }
            if firstUnknown == known.endIndex { return nil }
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

                if let ready = statuses.firstIndex(where: { $0?.isReady == true }) {
                    if graceEnded || statuses[..<ready].allSatisfy({ $0 != nil }) {
                        return nodes[ready]
                    }
                    if !graceStarted {
                        graceStarted = true
                        group.addTask { [grace] in
                            try? await Task.sleep(for: grace)
                            return .graceEnded
                        }
                    }
                } else if statuses.allSatisfy({ $0 != nil }) {
                    return nil
                }
            }
            return nil
        }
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
