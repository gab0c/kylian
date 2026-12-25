import SwiftUI

/// The state of every node, for the screens that show it.
@MainActor
@Observable
final class NodeMonitor {
    static let shared = NodeMonitor()

    private(set) var statuses: [UUID: NodeStatus] = [:]
    private(set) var isChecking = false

    private var needsAnotherCheck = false

    func refresh() async {
        // A change made during a check still has to be looked at.
        guard !isChecking else { return needsAnotherCheck = true }
        isChecking = true
        defer { isChecking = false }
        repeat {
            needsAnotherCheck = false
            statuses = await NodeDirectory.shared.refresh(SharedStore.shared.usableNodes)
        } while needsAnotherCheck
    }

    /// The node a dictation started now would use.
    var active: TranscriptionNode? {
        let nodes = SharedStore.shared.usableNodes
        return NodeDirectory.best(of: nodes, nodes.map { statuses[$0.id] }).map { nodes[$0.index] }
    }
}

struct NodeRow: View {
    let node: TranscriptionNode
    private var monitor = NodeMonitor.shared

    init(node: TranscriptionNode) {
        self.node = node
    }

    private var status: NodeStatus? { node.isEnabled ? monitor.statuses[node.id] : nil }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(node.displayName)
                    .font(.headline)
                    .foregroundStyle(node.isEnabled ? .primary : .secondary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            if monitor.active?.id == node.id {
                Text("In use")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.14), in: Capsule())
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch status {
        case .ready: return .green
        case .loading, .needsDownload: return .orange
        case .unreachable: return Color("AccentColor")
        case nil: return Color.secondary.opacity(0.4)
        }
    }

    private var detail: String {
        guard node.isEnabled else { return "Turned off" }
        if node.kind == .thisDevice { return deviceDetail }
        guard node.baseURL != nil else { return "Needs an address" }
        switch status {
        case .ready(let health):
            let model = health.model.split(separator: "/").last.map(String.init) ?? health.model
            return "\(model) · \(Int(health.pingMs.rounded())) ms" + gap(in: health)
        case .loading, .needsDownload: return "Loading its model…"
        case .unreachable: return "Not answering"
        case nil: return "Checking…"
        }
    }

    /// Says so when it would write nonsense for a language the user speaks.
    private func gap(in health: HealthResponse) -> String {
        let missing = health.missing(of: SharedStore.shared.languages)
        return missing.isEmpty ? "" : " · doesn't know \(SpokenLanguages.names(missing))"
    }

    private var deviceDetail: String {
        switch status {
        case .ready(let health): return "\(health.model) · works offline" + gap(in: health)
        case .loading: return "Downloading its speech model…"
        case .needsDownload: return "Tap to download its speech model"
        case .unreachable(let reason): return reason
        case nil: return "Checking…"
        }
    }
}

/// The settings of whatever kind of node was tapped.
struct NodeSheet: View {
    let node: TranscriptionNode

    var body: some View {
        switch node.kind {
        case .computer: NodeEditor(node: node)
        case .thisDevice: ThisDeviceEditor(node: node)
        }
    }
}

struct NodeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var node: TranscriptionNode
    @State private var result: NodeStatus?
    @State private var isTesting = false

    private let isNew: Bool
    private var store = SharedStore.shared

    init(node: TranscriptionNode?) {
        _node = State(initialValue: node ?? TranscriptionNode())
        isNew = node == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://homelab.your-tailnet.ts.net", text: $node.address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Address")
                    TextField("Name (optional)", text: $node.name)
                } header: {
                    Text("Computer")
                } footer: {
                    Text("The address that “tailscale serve status” shows on that computer.")
                }

                Section {
                    Toggle("Use this node", isOn: $node.isEnabled)
                    SecureField("Token (optional)", text: $node.token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Button(isTesting ? "Testing…" : "Test connection") {
                        Task { await test() }
                    }
                    .disabled(isTesting || node.baseURL == nil)
                } footer: {
                    switch result {
                    case .ready(let health): Text("Connected. Running \(health.model).")
                    case .loading, .needsDownload: Text("Connected, but still loading its model.")
                    case .unreachable(let reason): Text(reason)
                    case nil: EmptyView()
                    }
                }

                if !isNew {
                    Button("Remove node", role: .destructive) {
                        store.nodes.removeAll { $0.id == node.id }
                        dismiss()
                    }
                }
            }
            .navigationTitle(isNew ? "Add Node" : node.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(node.baseURL == nil)
                }
            }
            .onChange(of: node) { result = nil }
        }
    }

    private func test() async {
        isTesting = true
        result = await ParakeetClient.shared.status(of: node)
        isTesting = false
    }

    private func save() {
        node.address = node.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = store.nodes.firstIndex(where: { $0.id == node.id }) {
            store.nodes[index] = node
        } else {
            store.nodes.append(node)
        }
        dismiss()
        Task { await NodeMonitor.shared.refresh() }
    }
}
