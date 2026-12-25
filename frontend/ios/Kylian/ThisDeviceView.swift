import SwiftUI

/// Downloads the phone's speech model, for the screens that offer it.
@MainActor
@Observable
final class SpeechModelDownload {
    static let shared = SpeechModelDownload()

    private(set) var progress: Progress?
    private(set) var isRunning = false
    private(set) var errorMessage: String?

    func start(language: String?) async {
        guard !isRunning else { return }
        isRunning = true
        errorMessage = nil
        defer {
            isRunning = false
            progress = nil
        }
        do {
            try await OnDeviceSpeech.download(language: language) { progress in
                Task { @MainActor in self.progress = progress }
            }
        } catch {
            errorMessage = "The download didn't finish. Check your connection and try again."
        }
        await NodeMonitor.shared.refresh()
    }
}

/// Settings for transcribing on the phone itself.
struct ThisDeviceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var node: TranscriptionNode
    @State private var languages: [String] = []
    @State private var phoneLanguage = ""
    @State private var status: NodeStatus?
    private var download = SpeechModelDownload.shared
    private var store = SharedStore.shared

    init(node: TranscriptionNode) {
        _node = State(initialValue: node)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Transcribe on this iPhone", isOn: $node.isEnabled)
                } footer: {
                    Text("Uses the speech model built into iOS. Your voice never leaves the phone, and it works without a connection.")
                }

                Section {
                    Picker("Language", selection: $node.language) {
                        Text(phoneLanguage.isEmpty ? "iPhone language" : "iPhone language (\(phoneLanguage))")
                            .tag(String?.none)
                        ForEach(languages, id: \.self) { language in
                            Text(Self.name(of: language)).tag(String?.some(language))
                        }
                    }
                    modelRow
                } footer: {
                    if let message = download.errorMessage, status?.isReady != true {
                        Text(message).foregroundStyle(.red)
                    } else {
                        Text("It listens for one language at a time. Computers in your list detect the language themselves.")
                    }
                }
            }
            .navigationTitle(node.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                languages = await OnDeviceSpeech.languages().sorted {
                    Self.name(of: $0).localizedCompare(Self.name(of: $1)) == .orderedAscending
                }
                if let locale = await OnDeviceSpeech.resolvedLanguage(nil) {
                    phoneLanguage = Self.name(of: locale.identifier)
                }
            }
            .task(id: CheckKey(language: node.language, isDownloading: download.isRunning)) {
                status = await OnDeviceSpeech.status(language: node.language)
            }
            .onChange(of: node) { save() }
        }
    }

    @ViewBuilder
    private var modelRow: some View {
        LabeledContent("Speech model") {
            if download.isRunning {
                if let progress = download.progress {
                    ProgressView(progress).labelsHidden().frame(width: 110)
                } else {
                    ProgressView()
                }
            } else {
                switch status {
                case .ready: Text("Ready")
                // iOS also says it is downloading while it waits for a connection.
                case .loading, .needsDownload:
                    Button("Download") {
                        Task { await download.start(language: node.language) }
                    }
                case .unreachable(let reason): Text(reason)
                case nil: ProgressView()
                }
            }
        }
    }

    private struct CheckKey: Equatable {
        let language: String?
        let isDownloading: Bool
    }

    static func name(of language: String) -> String {
        Locale.current.localizedString(forIdentifier: language) ?? language
    }

    private func save() {
        if let index = store.nodes.firstIndex(where: { $0.id == node.id }) {
            store.nodes[index] = node
        }
        Task { await NodeMonitor.shared.refresh() }
    }
}
