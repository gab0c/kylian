import Foundation
import SwiftUI

@MainActor
final class AppViewModel: ObservableObject {
    private let audioRecorder = AudioRecorder()

    @Published var serverURLText = "http://127.0.0.1:8787"
    @Published var health: HealthResponse?
    @Published var profiles: [RewriteProfile] = [
        RewriteProfile(id: "default", description: "Clean dictation, natural wording", rewrites: true),
        RewriteProfile(id: "raw", description: "No rewrite", rewrites: false)
    ]
    @Published var selectedProfile = "default"
    @Published var language = "en"
    @Published var rewrite = false
    @Published var selectedAudioURL: URL?
    @Published var dictateResponse: DictateResponse?
    @Published var historyItems: [HistorySummary] = []
    @Published var selectedHistory: HistoryDetail?
    @Published var errorMessage: String?
    @Published var isWorking = false
    @Published var isRecording = false
    @Published var recordingURL: URL?

    var canSubmit: Bool {
        selectedAudioURL != nil && !isWorking && !isRecording
    }

    func refreshHealth() async {
        await perform {
            health = try await api().health()
        }
    }

    func refreshProfiles() async {
        await perform {
            let response = try await api().profiles()
            profiles = response.profiles
            if !profiles.contains(where: { $0.id == selectedProfile }) {
                selectedProfile = response.defaultProfile
            }
        }
    }

    func refreshHistory() async {
        await perform {
            let response = try await api().history()
            historyItems = response.items
            if let selectedHistory, !historyItems.contains(where: { $0.id == selectedHistory.id }) {
                self.selectedHistory = nil
            }
        }
    }

    func loadHistoryDetail(id: UUID) async {
        await perform {
            selectedHistory = try await api().historyDetail(id: id)
        }
    }

    func toggleHistoryDetail(id: UUID) async {
        if selectedHistory?.id == id {
            selectedHistory = nil
            errorMessage = nil
            return
        }

        await loadHistoryDetail(id: id)
    }

    func deleteHistory(id: UUID) async {
        await perform {
            try await api().deleteHistory(id: id)
            historyItems.removeAll { $0.id == id }
            if selectedHistory?.id == id {
                selectedHistory = nil
            }
        }
    }

    func selectAudioURL(_ url: URL) {
        selectedAudioURL = url
        recordingURL = nil
        dictateResponse = nil
        errorMessage = nil
    }

    func toggleRecording() async {
        if isRecording {
            stopRecording()
        } else {
            await startRecording()
        }
    }

    func startRecording() async {
        errorMessage = nil
        dictateResponse = nil

        do {
            let url = try await audioRecorder.start()
            selectedAudioURL = url
            recordingURL = url
            isRecording = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopRecording() {
        do {
            let url = try audioRecorder.stop()
            selectedAudioURL = url
            recordingURL = url
            isRecording = false
        } catch {
            errorMessage = error.localizedDescription
            isRecording = false
        }
    }

    func submitDictation() async {
        guard let selectedAudioURL else {
            errorMessage = "Choose an audio file first."
            return
        }

        await perform {
            let shouldStopAccessing = recordingURL == nil && selectedAudioURL.startAccessingSecurityScopedResource()
            defer {
                if shouldStopAccessing {
                    selectedAudioURL.stopAccessingSecurityScopedResource()
                }
            }

            dictateResponse = try await api().dictate(
                audioURL: selectedAudioURL,
                profile: selectedProfile,
                language: language,
                rewrite: rewrite
            )
            let response = try await api().history()
            historyItems = response.items
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        isWorking = true
        errorMessage = nil
        defer {
            isWorking = false
        }

        do {
            try await operation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func api() throws -> DictationAPI {
        guard let url = URL(string: serverURLText), let scheme = url.scheme, !scheme.isEmpty else {
            throw DictationClientError.invalidBaseURL
        }
        return DictationAPI(baseURL: url)
    }
}
