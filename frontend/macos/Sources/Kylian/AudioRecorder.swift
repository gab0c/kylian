import AVFoundation
import Foundation

@MainActor
protocol AudioCapturing: AnyObject {
    var level: Double { get }

    func start() async throws -> URL
    func stop() async throws -> URL
    func cancel() async
    func discard(_ url: URL)
}

@MainActor
final class AudioRecorder: AudioCapturing {
    private static let readinessPollInterval = Duration.milliseconds(50)
    private static let readinessTimeout: TimeInterval = 1.2
    private static let retryDelay = Duration.milliseconds(250)
    private static let maximumStartAttempts = 2
    private static let minimumCapturedDuration: TimeInterval = 0.03

    private let inputDevices: any AudioInputDeviceResolving
    private var capture: AudioCaptureSession?
    private var outputURL: URL?

    var isRecording: Bool {
        capture?.isRecording == true
    }

    var level: Double {
        capture?.level ?? 0
    }

    init(inputDevices: any AudioInputDeviceResolving) {
        self.inputDevices = inputDevices
    }

    func start() async throws -> URL {
        guard !isRecording, capture == nil else {
            throw RecordingError.alreadyRecording
        }

        guard await requestMicrophoneAccess() else {
            throw RecordingError.microphoneDenied
        }
        try Task.checkCancellation()

        var lastError: Error?
        for attempt in 0..<Self.maximumStartAttempts {
            let outputURL = temporaryRecordingURL()
            let capture = AudioCaptureSession()
            self.capture = capture
            self.outputURL = outputURL

            do {
                let deviceUID = try inputDevices.resolveInputDeviceUID()
                try await capture.start(deviceUID: deviceUID, outputURL: outputURL)
                if try await waitUntilCapturing(capture) {
                    return outputURL
                }
                lastError = RecordingError.inputUnavailable
            } catch {
                lastError = error
                if error is CancellationError {
                    await capture.cancel()
                    self.capture = nil
                    self.outputURL = nil
                    discard(outputURL)
                    throw error
                }
            }

            await capture.cancel()
            self.capture = nil
            self.outputURL = nil
            discard(outputURL)
            if attempt + 1 < Self.maximumStartAttempts {
                // Bluetooth microphones can briefly disappear while macOS
                // switches them into their input profile.
                try await Task.sleep(for: Self.retryDelay)
            }
        }

        if let lastError = lastError as? AudioInputDeviceError {
            throw lastError
        }
        throw RecordingError.inputUnavailable
    }

    deinit {
        if let capture {
            capture.cancelAndDiscardSoon(fallbackURL: outputURL)
        } else if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
    }

    func stop() async throws -> URL {
        guard let capture, let pendingOutputURL = outputURL else {
            throw RecordingError.notRecording
        }

        let outputURL: URL
        do {
            outputURL = try await capture.stop()
        } catch {
            self.capture = nil
            self.outputURL = nil
            discard(pendingOutputURL)
            throw error
        }
        self.capture = nil
        self.outputURL = nil

        guard recordingContainsFrames(at: outputURL) else {
            discard(outputURL)
            throw RecordingError.inputUnavailable
        }
        return outputURL
    }

    func cancel() async {
        guard let capture else {
            return
        }

        let outputURL = outputURL ?? capture.outputURL
        await capture.cancel()
        self.capture = nil
        self.outputURL = nil
        if let outputURL {
            discard(outputURL)
        }
    }

    func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func temporaryRecordingURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "kylian-recording-\(UUID().uuidString)")
            .appendingPathExtension("wav")
    }

    private func waitUntilCapturing(
        _ capture: AudioCaptureSession
    ) async throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + Self.readinessTimeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            guard self.capture === capture else {
                throw CancellationError()
            }

            if capture.isRecording,
               capture.recordedDuration >= Self.minimumCapturedDuration {
                return true
            }
            if !capture.isRunning {
                return false
            }
            try await Task.sleep(for: Self.readinessPollInterval)
        }
        return false
    }

    private func recordingContainsFrames(at url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else {
            return false
        }
        return file.length > 0 && file.processingFormat.sampleRate > 0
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

private final class AudioCaptureSession:
    NSObject,
    AVCaptureFileOutputRecordingDelegate,
    @unchecked Sendable
{
    private let queue = DispatchQueue(label: "app.kylian.audio-capture")
    private var session: AVCaptureSession?
    private var fileOutput: AVCaptureAudioFileOutput?
    private var stopContinuation: CheckedContinuation<URL, any Error>?
    private var shouldDiscardWhenFinished = false
    private var expectedOutputURL: URL?

    var outputURL: URL? {
        queue.sync { expectedOutputURL }
    }

    var isRunning: Bool {
        queue.sync { session?.isRunning == true }
    }

    var isRecording: Bool {
        queue.sync { fileOutput?.isRecording == true }
    }

    var recordedDuration: TimeInterval {
        queue.sync {
            guard let duration = fileOutput?.recordedDuration,
                  duration.isNumeric else {
                return 0
            }
            return duration.seconds
        }
    }

    var level: Double {
        queue.sync {
            guard let decibels = fileOutput?
                .connection(with: .audio)?
                .audioChannels
                .map(\.averagePowerLevel)
                .max(),
                decibels.isFinite else {
                return 0
            }
            return min(max(pow(10, Double(decibels) / 20), 0), 1)
        }
    }

    func start(deviceUID: String, outputURL: URL) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                guard self.session == nil else {
                    continuation.resume(throwing: RecordingError.alreadyRecording)
                    return
                }

                do {
                    guard let device = AVCaptureDevice(uniqueID: deviceUID) else {
                        throw AudioInputDeviceError.selectedDeviceUnavailable
                    }

                    let input = try AVCaptureDeviceInput(device: device)
                    let fileOutput = AVCaptureAudioFileOutput()
                    fileOutput.audioSettings = [
                        AVFormatIDKey: Int(kAudioFormatLinearPCM),
                        AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false,
                        AVLinearPCMIsBigEndianKey: false
                    ]
                    let session = AVCaptureSession()
                    guard session.canAddInput(input), session.canAddOutput(fileOutput) else {
                        throw RecordingError.inputUnavailable
                    }
                    session.addInput(input)
                    session.addOutput(fileOutput)

                    self.session = session
                    self.fileOutput = fileOutput
                    self.expectedOutputURL = outputURL

                    session.startRunning()
                    guard session.isRunning else {
                        throw RecordingError.startFailed
                    }
                    fileOutput.startRecording(
                        to: outputURL,
                        outputFileType: .wav,
                        recordingDelegate: self
                    )
                    continuation.resume()
                } catch {
                    self.finishCapture()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let fileOutput = self.fileOutput,
                      self.expectedOutputURL != nil,
                      self.stopContinuation == nil else {
                    continuation.resume(throwing: RecordingError.notRecording)
                    return
                }
                self.stopContinuation = continuation
                fileOutput.stopRecording()
            }
        }
    }

    func cancel() async {
        let url = expectedOutputURL
        do {
            _ = try await stop()
        } catch {
            await withCheckedContinuation { continuation in
                queue.async {
                    self.finishCapture()
                    continuation.resume()
                }
            }
        }
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func cancelAndDiscardSoon(fallbackURL: URL?) {
        queue.async {
            self.shouldDiscardWhenFinished = true
            if self.expectedOutputURL == nil {
                self.expectedOutputURL = fallbackURL
            }
            if self.fileOutput?.isRecording == true {
                self.fileOutput?.stopRecording()
            } else {
                self.finishCapture()
            }
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        // Readiness is polled from the file output so startup can remain
        // cancellable while AVCaptureSession switches hardware routes.
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: (any Error)?
    ) {
        queue.async {
            if let stopContinuation = self.stopContinuation {
                self.stopContinuation = nil
                if let error, !Self.recordingFinishedSuccessfully(error) {
                    stopContinuation.resume(throwing: error)
                } else {
                    stopContinuation.resume(returning: outputFileURL)
                }
            }

            self.finishCapture()
        }
    }

    private func finishCapture() {
        if session?.isRunning == true {
            session?.stopRunning()
        }
        session = nil
        fileOutput = nil

        if shouldDiscardWhenFinished, let expectedOutputURL {
            try? FileManager.default.removeItem(at: expectedOutputURL)
        }
        expectedOutputURL = nil
        shouldDiscardWhenFinished = false
    }

    private static func recordingFinishedSuccessfully(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
            == true
    }
}

enum RecordingError: LocalizedError {
    case alreadyRecording
    case notRecording
    case microphoneDenied
    case startFailed
    case inputUnavailable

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
        case .inputUnavailable:
            "The selected microphone did not provide audio. Choose another input device in Kylian Settings or reconnect it, then try again."
        }
    }
}
