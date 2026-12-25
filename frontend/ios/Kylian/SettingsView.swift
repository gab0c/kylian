import SwiftUI

struct SettingsView: View {
    @Bindable private var store = SharedStore.shared
    @State private var editedNode: TranscriptionNode?
    @State private var isAddingNode = false
    @State private var composeState: ComposeState?

    private enum ComposeState {
        case ready(String)
        case unavailable(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.nodes) { node in
                        Button { editedNode = node } label: {
                            NodeRow(node: node)
                        }
                        .foregroundStyle(.primary)
                        .deleteDisabled(node.kind == .thisDevice && (OnDeviceSpeech.isSupported || PhoneParakeet.isSupported))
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
                    Text("Kylian uses the first one that is ready and knows your languages, and moves down the list if it stops. Computers work anywhere while Tailscale is connected.")
                }

                Section("Speech") {
                    NavigationLink { LanguagesView() } label: {
                        LabeledContent("Languages You Speak", value: SpokenLanguages.names(store.languages))
                    }
                    if let phone = store.nodes.first(where: { $0.kind == .thisDevice }) {
                        Button { editedNode = phone } label: {
                            LabeledContent("Speech Model on iPhone", value: phone.model.title)
                        }
                        .foregroundStyle(.primary)
                    }
                }

                Section("Profile") {
                    Picker("Active Profile", selection: $store.mode) {
                        ForEach(TranscriptionMode.allCases) { Text($0.title).tag($0) }
                    }
                    Text(store.mode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("Live WebSocket Streaming", isOn: $store.useStreamingWebSocket)
                    Toggle("Smart Context Spacing & Casing", isOn: $store.smartSpacing)
                    Toggle("Auto-insert Trailing Space", isOn: $store.autoTrailingSpace)
                }

                Section {
                    LabeledContent("AI Compose") {
                        switch composeState {
                        case .ready(let name): Text(name)
                        case .unavailable: Text("Not available")
                        case nil: ProgressView()
                        }
                    }
                } footer: {
                    if case .unavailable(let reason) = composeState {
                        Text("\(reason). Until then, the keyboard types your words as you said them.")
                    } else {
                        Text("Tap the sparkles in the keyboard and say what you want written, such as “tell Sam I'm running late”.")
                    }
                }

                Section {
                    Picker("Hold Dictate", selection: $store.holdDictate) {
                        ForEach(HoldAction.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Hold AI Compose", selection: $store.holdCompose) {
                        ForEach(HoldAction.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Keyboard Buttons")
                } footer: {
                    Text("What the two round buttons do when you hold them. For Apple's emoji keyboard instead of Kylian's, keep only Kylian and Emoji in Settings → General → Keyboard → Keyboards.")
                }

                Section {
                    Toggle("Auto-Correction", isOn: $store.autoCorrect)
                    Toggle("Prewarm In-Keyboard Mic", isOn: $store.prewarmWebView)
                    Toggle("Haptic Feedback", isOn: $store.enableHaptics)
                } header: {
                    Text("Keyboard")
                } footer: {
                    Text("Press delete right after a correction to get your own word back. Prewarming keeps the microphone ready, so recording starts faster.")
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
            .task(id: store.nodes) { await checkCompose() }
            .sheet(item: $editedNode) { NodeSheet(node: $0) }
            .sheet(isPresented: $isAddingNode) { NodeEditor(node: nil) }
        }
    }

    private func checkCompose() async {
        let checked = await Composer().check(store.usableNodes)
        guard !Task.isCancelled else { return }
        if let first = checked.first(where: { $0.status == .ready }) {
            composeState = .ready(first.node.displayName)
        } else {
            composeState = .unavailable(Composer.reason(checked))
        }
    }
}
