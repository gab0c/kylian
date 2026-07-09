import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()
    @State private var isShowingImporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            Divider()

            controls

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            responseView
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 620)
        .fileImporter(
            isPresented: $isShowingImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    viewModel.selectAudioURL(url)
                }
            case .failure(let error):
                viewModel.errorMessage = error.localizedDescription
            }
        }
        .task {
            await viewModel.refreshHealth()
            await viewModel.refreshProfiles()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Local Dictation Tester")
                .font(.title2.weight(.semibold))

            Spacer()

            if let health = viewModel.health {
                HealthBadge(health: health)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("Backend URL", text: $viewModel.serverURLText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    Task {
                        await viewModel.refreshHealth()
                    }
                } label: {
                    Label("Health", systemImage: "heart.text.square")
                }
                .disabled(viewModel.isWorking)
            }

            HStack(spacing: 10) {
                Picker("Profile", selection: $viewModel.selectedProfile) {
                    ForEach(viewModel.profiles) { profile in
                        Text(profile.id).tag(profile.id)
                    }
                }
                .frame(width: 220)

                TextField("Language", text: $viewModel.language)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)

                Toggle("Rewrite", isOn: $viewModel.rewrite)

                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        await viewModel.toggleRecording()
                    }
                } label: {
                    Label(
                        viewModel.isRecording ? "Stop" : "Record",
                        systemImage: viewModel.isRecording ? "stop.fill" : "record.circle"
                    )
                }
                .buttonStyle(.bordered)
                .tint(viewModel.isRecording ? .red : nil)
                .disabled(viewModel.isWorking)

                Button {
                    isShowingImporter = true
                } label: {
                    Label("Choose Audio", systemImage: "waveform")
                }
                .disabled(viewModel.isWorking || viewModel.isRecording)

                Text(audioSelectionText)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button {
                    Task {
                        await viewModel.submitDictation()
                    }
                } label: {
                    Label("Dictate", systemImage: "paperplane")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canSubmit)
            }
        }
    }

    private var audioSelectionText: String {
        if viewModel.isRecording {
            "Recording..."
        } else if viewModel.recordingURL != nil {
            "Recorded audio ready"
        } else {
            viewModel.selectedAudioURL?.lastPathComponent ?? "No file selected"
        }
    }

    @ViewBuilder
    private var responseView: some View {
        if viewModel.isWorking {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let response = viewModel.dictateResponse {
            DictateResultView(response: response)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Raw")
                    .font(.headline)
                TextEditor(text: .constant(""))
                    .font(.body.monospaced())
                    .border(.quaternary)

                Text("Final")
                    .font(.headline)
                TextEditor(text: .constant(""))
                    .font(.body)
                    .border(.quaternary)
            }
        }
    }
}

private struct HealthBadge: View {
    let health: HealthResponse

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(health.status == "ok" ? .green : .yellow)
                .frame(width: 9, height: 9)

            Text(health.status)
                .font(.callout.weight(.medium))

            Text(componentSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var componentSummary: String {
        [
            "ffmpeg \(health.components.ffmpeg)",
            "whisper \(health.components.whisper)",
            "model \(health.components.model)",
            "ollama \(health.components.ollama)",
            "history \(health.components.history)"
        ].joined(separator: " | ")
    }
}

private struct DictateResultView: View {
    let response: DictateResponse

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(response.id.uuidString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Spacer()

                Text("\(response.profile) / \(response.language)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("\(response.timings.totalMs) ms")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Raw")
                .font(.headline)
            TextEditor(text: .constant(response.rawText))
                .font(.body.monospaced())
                .border(.quaternary)

            Text("Final")
                .font(.headline)
            TextEditor(text: .constant(response.finalText))
                .font(.body)
                .border(.quaternary)
        }
    }
}
