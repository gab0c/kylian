import SwiftUI

struct SettingsView: View {
    @Bindable private var store = SharedStore.shared
    @State private var editedNode: TranscriptionNode?
    @State private var isAddingNode = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.nodes) { node in
                        Button { editedNode = node } label: {
                            NodeRow(node: node)
                        }
                        .foregroundStyle(.primary)
                        .deleteDisabled(node.kind == .thisDevice)
                    }
                    .onMove { store.nodes.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { store.nodes.remove(atOffsets: $0) }

                    Button("Add a computer") { isAddingNode = true }
                } header: {
                    HStack {
                        Text("Where to Transcribe")
                        Spacer()
                        if store.nodes.count > 1 {
                            EditButton().font(.subheadline)
                        }
                    }
                } footer: {
                    Text("Kylian uses the first one that is ready, and moves down the list if it stops. Computers work anywhere while Tailscale is connected.")
                }

                Section("Transcription Style") {
                    Picker("Default Mode", selection: $store.mode) {
                        ForEach(TranscriptionMode.allCases) { mode in
                            VStack(alignment: .leading) {
                                Text(mode.title)
                            }
                            .tag(mode)
                        }
                    }
                    Text(store.mode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("Live WebSocket Streaming", isOn: $store.useStreamingWebSocket)
                    Toggle("Smart Context Spacing & Casing", isOn: $store.smartSpacing)
                    Toggle("Auto-insert Trailing Space", isOn: $store.autoTrailingSpace)
                }

                Section {
                    Toggle("Prewarm In-Keyboard Mic", isOn: $store.prewarmWebView)
                    Toggle("Haptic Feedback", isOn: $store.enableHaptics)
                } header: {
                    Text("Keyboard")
                } footer: {
                    Text("Prewarming keeps the invisible WebKit mic bridge ready when the keyboard opens so recording starts faster without ever leaving your app.")
                }

                Section("Diagnostics") {
                    LabeledContent("App Group") {
                        Text(store.isAppGroupActive ? "Active" : "Fallback")
                            .foregroundStyle(store.isAppGroupActive ? .green : .orange)
                    }
                    LabeledContent("Suite ID") {
                        Text(AppGroup.identifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if !store.lastDiagnostic.isEmpty {
                        LabeledContent("Last Mic Timing") {
                            Text(store.lastDiagnostic)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .task { await NodeMonitor.shared.refresh() }
            .sheet(item: $editedNode) { node in
                switch node.kind {
                case .computer: NodeEditor(node: node)
                case .thisDevice: ThisDeviceEditor(node: node)
                }
            }
            .sheet(isPresented: $isAddingNode) { NodeEditor(node: nil) }
        }
    }
}
