import SwiftUI

/// Downloads the phone's speech models, for the screens that offer them.
@MainActor
@Observable
final class SpeechModelDownload {
    static let shared = SpeechModelDownload()

    /// What is being downloaded, if anything.
    private(set) var model: SpeechModel?
    /// From 0 to 1, once it is known.
    private(set) var fraction: Double?
    private(set) var failed: SpeechModel?

    private var work: Task<Void, Never>?

    var isRunning: Bool { model != nil }
    var errorMessage: String? {
        failed == nil ? nil : "The download didn't finish. Check your connection and storage, then try again."
    }

    func start(_ model: SpeechModel, languages: [String] = SharedStore.shared.languages) {
        guard self.model == nil else { return }
        self.model = model
        failed = nil
        // iOS pauses a download once the phone locks, and this one can take minutes.
        UIApplication.shared.isIdleTimerDisabled = true
        work = Task {
            do {
                switch model {
                case .apple:
                    try await OnDeviceSpeech.download(languages: languages) { progress in
                        Task { @MainActor in self.follow(progress) }
                    }
                case .parakeet:
                    try await PhoneParakeet.download { fraction in
                        Task { @MainActor in if self.model == .parakeet { self.fraction = fraction } }
                    }
                }
            } catch {
                if !Task.isCancelled { failed = model }
            }
            self.model = nil
            fraction = nil
            work = nil
            UIApplication.shared.isIdleTimerDisabled = false
            await NodeMonitor.shared.refresh()
        }
    }

    func cancel() { work?.cancel() }

    /// Picks up a download that iOS stopped while the app was in the background.
    func resumeIfInterrupted() {
        if failed == .parakeet { start(.parakeet) }
    }

    private func follow(_ progress: Progress) {
        Task {
            while model == .apple, !progress.isFinished {
                fraction = progress.fractionCompleted
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }
}

/// Settings for transcribing on the phone itself.
struct ThisDeviceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var node: TranscriptionNode
    /// Whether Apple's model for each of the user's languages is on the phone.
    @State private var appleModels: [String: NodeStatus] = [:]
    @State private var hasParakeet = PhoneParakeet.isDownloaded
    @State private var isConfirmingRemoval = false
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
                    Text("Your voice never leaves the phone, and it works without a connection.")
                }

                Section {
                    row(for: .apple)
                    row(for: .parakeet)
                } header: {
                    Text("Speech Model")
                } footer: {
                    if let message = download.errorMessage {
                        Text(message).foregroundStyle(.red)
                    } else {
                        Text(advice)
                    }
                }

                if hasParakeet {
                    Section {
                        parakeetState
                        Button("Delete Parakeet Ultra", role: .destructive) { isConfirmingRemoval = true }
                    } footer: {
                        Text(parakeetExplanation)
                    }
                }

                Section {
                    if OnDeviceSpeech.isSupported {
                        ForEach(store.languages, id: \.self) { language in
                            LabeledContent(SpokenLanguages.name(language)) { appleState(of: language) }
                        }
                    }
                    NavigationLink("Languages You Speak") { LanguagesView() }
                } header: {
                    if OnDeviceSpeech.isSupported { Text("Apple's Languages") }
                } footer: {
                    if OnDeviceSpeech.isSupported {
                        Text(node.model == .parakeet
                            ? "Apple's model stands in while Parakeet isn't ready."
                            : "With more than one, it listens for all of them and keeps the one that fits best.")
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
            .task(id: CheckKey(languages: store.languages, download: download.model)) {
                hasParakeet = PhoneParakeet.isDownloaded
                for language in store.languages {
                    appleModels[language] = await OnDeviceSpeech.status(languages: [language])
                }
            }
            .onChange(of: node) { save() }
            .confirmationDialog(
                "Delete Parakeet Ultra?", isPresented: $isConfirmingRemoval, titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { removeParakeet() }
            } message: {
                Text(OnDeviceSpeech.isSupported
                    ? "This iPhone will use Apple's model. You can download Parakeet again later."
                    : "This iPhone can't transcribe without it. You can download it again later.")
            }
        }
    }

    private struct CheckKey: Equatable {
        let languages: [String]
        let download: SpeechModel?
    }

    // MARK: - Choosing

    private func row(for model: SpeechModel) -> some View {
        let isSupported = model == .apple ? OnDeviceSpeech.isSupported : PhoneParakeet.isSupported
        return Button {
            node.model = model
            if model == .parakeet, !hasParakeet { download.start(.parakeet) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title)
                        .foregroundStyle(isSupported ? .primary : .secondary)
                    Text(isSupported ? summary(of: model) : requirement(of: model))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if download.model == model { progress }
                }
                Spacer()
                if model == .parakeet, isSupported, !hasParakeet {
                    if download.model != model {
                        Text("Download").foregroundStyle(Color("AccentColor"))
                    }
                } else if node.model == model, isSupported {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color("AccentColor"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isSupported)
        .accessibilityAddTraits(node.model == model ? .isSelected : [])
    }

    private func summary(of model: SpeechModel) -> String {
        switch model {
        case .apple: "Built into iOS. Best for one language at a time."
        case .parakeet:
            hasParakeet
                ? "25 languages, even mixed in one sentence."
                : "25 languages, even mixed in one sentence. A \(Self.size) download."
        }
    }

    private func requirement(of model: SpeechModel) -> String {
        switch model {
        case .apple: "Needs iOS 26 and a newer iPhone."
        case .parakeet: "Needs more memory than this iPhone has: an iPhone 15 Pro, or any iPhone 16 or later."
        }
    }

    private static let size = PhoneParakeet.downloadBytes.formatted(.byteCount(style: .file))

    private var advice: String {
        let mixes = store.languages.count > 1 && PhoneParakeet.isSupported
        guard mixes, node.model == .apple else {
            return "Parakeet Ultra is made by NVIDIA and Moondream, and is free to use under CC BY 4.0."
        }
        return "You speak \(SpokenLanguages.names(store.languages)). Parakeet Ultra is the one that understands them mixed together."
    }

    private var progress: some View {
        HStack(spacing: 10) {
            ProgressView(value: download.fraction)
            Text(download.fraction ?? 0, format: .percent.precision(.fractionLength(0)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("Stop") { download.cancel() }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.top, 2)
    }

    // MARK: - Parakeet

    @ViewBuilder
    private var parakeetState: some View {
        LabeledContent("Parakeet Ultra") {
            switch PhoneParakeet.keyboardState {
            case .ready: Text("Ready")
            case .notUsedYet: Text("Downloaded")
            case .gaveUp:
                Button("Try Again") {
                    PhoneParakeet.forgetFailures()
                    save()
                }
            }
        }
    }

    private var parakeetExplanation: String {
        switch PhoneParakeet.keyboardState {
        case .ready: "It uses about \(Self.size) of storage."
        case .notUsedYet:
            "The keyboard gets it ready the first time you open it, which takes about 10 seconds."
                + (OnDeviceSpeech.isSupported ? " Until then it uses Apple's model." : "")
        case .gaveUp:
            "iOS stopped the keyboard while it was loading Parakeet"
                + (OnDeviceSpeech.isSupported ? ", so it uses Apple's model instead." : ".")
        }
    }

    private func removeParakeet() {
        node.model = .default
        hasParakeet = false
        Task {
            await PhoneParakeet.removeDownload()
            await NodeMonitor.shared.refresh()
        }
    }

    // MARK: - Apple

    @ViewBuilder
    private func appleState(of language: String) -> some View {
        if download.model == .apple {
            ProgressView(value: download.fraction).frame(width: 110)
        } else {
            switch appleModels[language] {
            case .ready: Text("Ready")
            // iOS also says it is downloading while it waits for a connection.
            case .loading, .needsDownload: Button("Download") { download.start(.apple) }
            case .unreachable: Text("Not available")
            case nil: ProgressView()
            }
        }
    }

    private func save() {
        if let index = store.nodes.firstIndex(where: { $0.id == node.id }) {
            store.nodes[index] = node
        }
        Task { await NodeMonitor.shared.refresh() }
    }
}
