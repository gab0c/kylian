import AVFoundation
import CoreMedia
import Foundation
import os
import Speech

/// Transcribes on the phone with the speech model that is part of iOS 26 and later.
///
/// iOS runs that model in its own process, so it fits inside a keyboard extension, which
/// is only allowed a few dozen megabytes. Audio never leaves the phone.
public enum OnDeviceSpeech {
    public static var isSupported: Bool {
        guard #available(iOS 26, *) else { return false }
        return SpeechTranscriber.isAvailable
    }

    /// Every language the phone can transcribe, as locale identifiers.
    public static func languages() async -> [String] {
        guard #available(iOS 26, *) else { return [] }
        return await SpeechTranscriber.supportedLocales.map(\.identifier)
    }

    /// The language a dictation would use, or nil when the phone has no model for it.
    public static func resolvedLanguage(_ language: String?) async -> Locale? {
        guard #available(iOS 26, *) else { return nil }
        return await locale(for: language)
    }

    public static func status(language: String?) async -> NodeStatus {
        guard #available(iOS 26, *), SpeechTranscriber.isAvailable else {
            return .unreachable("This iPhone can't transcribe on its own")
        }
        guard let locale = await locale(for: language) else {
            return .unreachable("No speech model for your iPhone's language")
        }
        if await isInstalled(locale) {
            return .ready(HealthResponse(
                status: "ok", ready: true, model: locale.identifier, sampleRate: 16_000,
                device: "iPhone", authRequired: false, uptimeSeconds: 0
            ))
        }
        switch await AssetInventory.status(forModules: [transcriber(for: locale)]) {
        case .installed, .downloading: return .loading
        case .supported: return .needsDownload
        case .unsupported: return .unreachable("No speech model for this language")
        @unknown default: return .unreachable("Speech model unavailable")
        }
    }

    /// Downloads the model from Apple when it is missing. Call this from the app only.
    public static func download(language: String?, onProgress: @escaping @Sendable (Progress) -> Void) async throws {
        guard #available(iOS 26, *), let locale = await locale(for: language) else {
            throw ParakeetError.onDeviceFailed("unsupported language")
        }
        // iOS limits how many languages an app may hold on to, and Kylian uses one.
        for old in await AssetInventory.reservedLocales where !isSame(old, locale) {
            await AssetInventory.release(reservedLocale: old)
        }
        try await AssetInventory.reserve(locale: locale)
        let modules = [transcriber(for: locale)]
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else { return }
        onProgress(request.progress)
        try await request.downloadAndInstall()
    }

    /// Tells iOS that Kylian still needs a model that is already there, because it may remove
    /// ones nobody asked for. Call this from the app only.
    public static func keepModel(language: String?) async {
        guard #available(iOS 26, *), let locale = await locale(for: language), await isInstalled(locale),
              await !AssetInventory.reservedLocales.contains(where: { isSame($0, locale) }) else { return }
        try? await download(language: language) { _ in }
    }

    /// Loads the model ahead of a dictation, so a short one isn't spent waiting for it.
    public static func prewarm(language: String?) async {
        guard #available(iOS 26, *), let locale = await locale(for: language) else { return }
        guard await isInstalled(locale) else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber(for: locale)], options: analyzerOptions)
        try? await analyzer.prepareToAnalyze(in: OnDeviceStream.format)
        await analyzer.cancelAndFinishNow()
    }

    static func openStream(language: String?, options: DictationOptions) async throws -> any NodeStream {
        guard #available(iOS 26, *), let locale = await locale(for: language) else {
            throw ParakeetError.onDeviceFailed("unsupported language")
        }
        guard await isInstalled(locale) else { throw ParakeetError.phoneNotReady }
        return try await OnDeviceStream(transcriber: transcriber(for: locale), locale: locale, options: options)
    }

    @available(iOS 26, *)
    fileprivate static let analyzerOptions = SpeechAnalyzer.Options(
        priority: .userInitiated,
        modelRetention: .lingering
    )

    @available(iOS 26, *)
    private static func transcriber(for locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
    }

    /// `AssetInventory` only counts what this bundle asked for itself, so inside the keyboard
    /// it can miss a model that the app downloaded. `installedLocales` covers the whole phone.
    @available(iOS 26, *)
    private static func isInstalled(_ locale: Locale) async -> Bool {
        if await SpeechTranscriber.installedLocales.contains(where: { isSame($0, locale) }) { return true }
        return await AssetInventory.status(forModules: [transcriber(for: locale)]) == .installed
    }

    private static func isSame(_ first: Locale, _ second: Locale) -> Bool {
        first.identifier(.bcp47) == second.identifier(.bcp47)
    }

    @available(iOS 26, *)
    private static func locale(for language: String?) async -> Locale? {
        // Only the phone's first language. Settling for another one would write nonsense,
        // when a computer in the list could have understood it.
        guard let wanted = (language ?? Locale.preferredLanguages.first).map(Locale.init(identifier:)),
              let match = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else { return nil }
        if match.region == wanted.region { return match }
        // Without a model for the region, iOS picks a different one every time. Take the one
        // the language is best known for, such as the United States for English.
        let usual = Locale.Language(languageCode: wanted.language.languageCode, script: wanted.language.script)
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: usual.maximalIdentifier)) ?? match
    }
}

/// One dictation on the phone's own model.
@available(iOS 26, *)
private final class OnDeviceStream: NodeStream {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private struct State {
        var samples = 0
        var failure: Error?
    }

    private let locale: Locale
    private let options: DictationOptions
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    /// Delivers the transcript once. Kept apart from the analyzer so that `cancel` and the
    /// deadline work even if the analyzer never answers.
    private let outcome: AsyncThrowingStream<String, Error>
    private let outcomeInput: AsyncThrowingStream<String, Error>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(transcriber: SpeechTranscriber, locale: Locale, options: DictationOptions) async throws {
        self.locale = locale
        self.options = options
        analyzer = SpeechAnalyzer(modules: [transcriber], options: OnDeviceSpeech.analyzerOptions)
        let (audio, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input
        (outcome, outcomeInput) = AsyncThrowingStream<String, Error>.makeStream()

        try await analyzer.start(inputSequence: audio)
        Task { [state, outcomeInput] in
            do {
                // A later result replaces the provisional ones it overlaps, because those are
                // not always sent again as final. Final ones stay whatever happens.
                var parts: [(range: CMTimeRange, isFinal: Bool, text: String)] = []
                for try await result in transcriber.results {
                    parts.removeAll { !$0.isFinal && $0.range.intersection(result.range).duration > .zero }
                    parts.append((result.range, result.isFinal, String(result.text.characters)))
                }
                parts.sort { $0.range.start < $1.range.start }
                outcomeInput.yield(parts.map(\.text).joined())
                outcomeInput.finish()
            } catch {
                state.withLock { $0.failure = error }
                outcomeInput.finish(throwing: ParakeetError.onDeviceFailed(error.localizedDescription))
            }
        }
    }

    /// The analyzer drops the start of a buffer longer than about two minutes, without an error.
    private static let maxBufferBytes = 64 * 1024

    func send(_ pcm: Data) async throws {
        for start in stride(from: 0, to: pcm.count, by: Self.maxBufferBytes) {
            try sendBuffer(pcm.subdata(in: start..<min(start + Self.maxBufferBytes, pcm.count)))
        }
    }

    private func sendBuffer(_ pcm: Data) throws {
        if let failure = state.withLock({ $0.failure }) { throw failure }
        let count = pcm.count / 2
        guard count > 0 else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.int16ChannelData?[0] else {
            throw ParakeetError.onDeviceFailed("no audio buffer")
        }
        pcm.withUnsafeBytes { bytes in
            UnsafeMutableRawPointer(samples).copyMemory(from: bytes.baseAddress!, byteCount: count * 2)
        }
        buffer.frameLength = AVAudioFrameCount(count)
        input.yield(AnalyzerInput(buffer: buffer))
        state.withLock { $0.samples += count }
    }

    func finish() async throws -> TranscriptionResponse {
        let started = ContinuousClock.now
        let seconds = Double(state.withLock { $0.samples }) / Self.format.sampleRate
        input.finish()
        let finalizing = Task { [analyzer, outcomeInput] in
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                outcomeInput.finish(throwing: ParakeetError.onDeviceFailed(error.localizedDescription))
            }
        }
        // It normally needs well under a second. Past this, let another node have the audio.
        let deadline = Task { [outcomeInput] in
            try await Task.sleep(for: .seconds(5 + seconds / 10))
            outcomeInput.finish(throwing: ParakeetError.onDeviceFailed("took too long"))
        }
        defer {
            deadline.cancel()
            finalizing.cancel()
        }

        for try await raw in outcome {
            let rawText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let isEnglish = locale.language.languageCode == .english
            let elapsed = started.duration(to: .now) / .milliseconds(1)
            return TranscriptionResponse(
                text: TranscriptCleanup.clean(rawText, options: options, isEnglish: isEnglish),
                rawText: rawText,
                durationSeconds: seconds,
                inferenceMs: elapsed,
                totalMs: elapsed,
                model: locale.identifier,
                mode: options.mode.rawValue
            )
        }
        throw ParakeetError.cancelled
    }

    func cancel() {
        input.finish()
        outcomeInput.finish(throwing: ParakeetError.cancelled)
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}
