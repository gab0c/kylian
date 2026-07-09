import AVFoundation
import Foundation

@MainActor
final class AudioRecorder: NSObject, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?

    var isRecording: Bool {
        recorder?.isRecording == true
    }

    func start() async throws -> URL {
        guard !isRecording else {
            throw RecordingError.alreadyRecording
        }

        guard await requestMicrophoneAccess() else {
            throw RecordingError.microphoneDenied
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: "local-dictation-recording-\(UUID().uuidString)")
            .appendingPathExtension("wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let recorder = try AVAudioRecorder(url: outputURL, settings: settings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        recorder.prepareToRecord()

        guard recorder.record() else {
            throw RecordingError.startFailed
        }

        self.recorder = recorder
        return outputURL
    }

    func stop() throws -> URL {
        guard let recorder else {
            throw RecordingError.notRecording
        }

        let outputURL = recorder.url
        recorder.stop()
        self.recorder = nil
        return outputURL
    }

    private func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

enum RecordingError: LocalizedError {
    case alreadyRecording
    case notRecording
    case microphoneDenied
    case startFailed

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            "Recording is already in progress."
        case .notRecording:
            "No recording is in progress."
        case .microphoneDenied:
            "Microphone access is disabled. Enable it in System Settings, then restart the app."
        case .startFailed:
            "The microphone recorder could not start."
        }
    }
}
