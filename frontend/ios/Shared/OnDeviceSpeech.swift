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
        // "mul" is a mix of Indian languages, not one that a user could say they speak.
        return await SpeechTranscriber.supportedLocales.map(\.identifier).filter { SpokenLanguages.code($0) != "mul" }
    }

    /// - Parameter languages: what the user speaks. It is ready once it has a model for one of them.
    public static func status(languages: [String]) async -> NodeStatus {
        guard #available(iOS 26, *), SpeechTranscriber.isAvailable else {
            return .unreachable("This iPhone can't transcribe on its own")
        }
        let locales = await locales(for: languages)
        guard let first = locales.first else {
            return .unreachable("No speech model for your language")
        }
        let installed = await installed(locales)
        if !installed.isEmpty {
            return .ready(HealthResponse(
                status: "ok", ready: true, model: SpeechModel.apple.title, sampleRate: 16_000,
                device: "iPhone", authRequired: false, uptimeSeconds: 0, languages: installed.map(\.identifier)
            ))
        }
        switch await AssetInventory.status(forModules: [transcriber(for: first)]) {
        case .installed, .downloading: return .loading
        case .supported: return .needsDownload
        case .unsupported: return .unreachable("No speech model for this language")
        @unknown default: return .unreachable("Speech model unavailable")
        }
    }

    /// Downloads the models that are missing from Apple. Call this from the app only.
    public static func download(languages: [String], onProgress: @escaping @Sendable (Progress) -> Void) async throws {
        guard #available(iOS 26, *) else { throw ParakeetError.onDeviceFailed("unsupported language") }
        let locales = await locales(for: languages)
        guard !locales.isEmpty else { throw ParakeetError.onDeviceFailed("unsupported language") }
        // iOS limits how many languages an app may hold on to.
        for old in await AssetInventory.reservedLocales where !locales.contains(where: { isSame($0, old) }) {
            await AssetInventory.release(reservedLocale: old)
        }
        for locale in locales { try await AssetInventory.reserve(locale: locale) }
        let modules = locales.map { transcriber(for: $0) }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else { return }
        onProgress(request.progress)
        try await request.downloadAndInstall()
    }

    /// Tells iOS that Kylian still needs the models that are already there, because it may
    /// remove ones nobody asked for. Call this from the app only.
    public static func keepModels(languages: [String]) async {
        guard #available(iOS 26, *) else { return }
        let installed = await installed(await locales(for: languages))
        let reserved = await AssetInventory.reservedLocales
        guard !installed.allSatisfy({ locale in reserved.contains { isSame($0, locale) } }) else { return }
        try? await download(languages: installed.map(\.identifier)) { _ in }
    }

    /// Loads the models ahead of a dictation, so a short one isn't spent waiting for them.
    public static func prewarm(languages: [String]) async {
        guard #available(iOS 26, *) else { return }
        let modules = await installed(await locales(for: languages)).map { transcriber(for: $0) }
        guard !modules.isEmpty else { return }
        let analyzer = SpeechAnalyzer(modules: modules, options: analyzerOptions)
        try? await analyzer.prepareToAnalyze(in: OnDeviceStream.format)
        await analyzer.cancelAndFinishNow()
    }

    static func openStream(languages: [String], options: DictationOptions) async throws -> any NodeStream {
        guard #available(iOS 26, *) else { throw ParakeetError.phoneNotReady }
        let installed = await installed(await locales(for: languages))
        guard !installed.isEmpty else { throw ParakeetError.phoneNotReady }
        return try await OnDeviceStream(
            transcribers: installed.map { ($0, transcriber(for: $0)) }, options: options
        )
    }

    @available(iOS 26, *)
    fileprivate static let analyzerOptions = SpeechAnalyzer.Options(
        priority: .userInitiated,
        modelRetention: .lingering
    )

    @available(iOS 26, *)
    private static func transcriber(for locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.transcriptionConfidence]
        )
    }

    @available(iOS 26, *)
    private static func installed(_ locales: [Locale]) async -> [Locale] {
        var installed: [Locale] = []
        for locale in locales where await isInstalled(locale) { installed.append(locale) }
        return installed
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

    /// Each language is a model of its own that has to hear everything, so there is a limit.
    private static let maxLanguages = 3

    /// The models for what the user speaks. Never one for another language: it would write
    /// nonsense, when a computer in the list could have understood it.
    @available(iOS 26, *)
    private static func locales(for languages: [String]) async -> [Locale] {
        var locales: [Locale] = []
        for language in languages.isEmpty ? Array(SpokenLanguages.ofPhone.prefix(1)) : languages {
            guard locales.count < maxLanguages else { break }
            if let locale = await locale(for: Locale(identifier: language)) { locales.append(locale) }
        }
        return locales
    }

    @available(iOS 26, *)
    private static func locale(for wanted: Locale) async -> Locale? {
        guard let match = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else { return nil }
        if match.region == wanted.region { return match }
        // Without a model for the region, iOS picks a different one every time. Take the one
        // the language is best known for, such as the United States for English.
        let usual = Locale.Language(languageCode: wanted.language.languageCode, script: wanted.language.script)
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: usual.maximalIdentifier)) ?? match
    }
}

/// One dictation on Apple's model. For someone who speaks several languages it listens for all
/// of them at once, and keeps the one that was most sure of what it heard.
@available(iOS 26, *)
private final class OnDeviceStream: NodeStream {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private struct State {
        var samples = 0
        var failure: Error?
    }

    private struct Heard {
        var locale: Locale
        var text = ""
        /// From 0 to 1, averaged over the characters.
        var confidence = 0.0
    }

    private let options: DictationOptions
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    /// Delivers the transcript once. Kept apart from the analyzer so that `cancel` and the
    /// deadline work even if the analyzer never answers.
    private let outcome: AsyncThrowingStream<Heard, Error>
    private let outcomeInput: AsyncThrowingStream<Heard, Error>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(transcribers: [(locale: Locale, transcriber: SpeechTranscriber)], options: DictationOptions) async throws {
        self.options = options
        analyzer = SpeechAnalyzer(modules: transcribers.map(\.transcriber), options: OnDeviceSpeech.analyzerOptions)
        let (audio, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input
        (outcome, outcomeInput) = AsyncThrowingStream<Heard, Error>.makeStream()

        try await analyzer.start(inputSequence: audio)
        let listening = transcribers.map { locale, transcriber in
            Task { try await Self.listen(to: transcriber, in: locale) }
        }
        Task { [state, outcomeInput] in
            do {
                var best: Heard?
                for task in listening {
                    let heard = try await task.value
                    // Equally sure, so the language the user put first wins.
                    if heard.confidence > best?.confidence ?? -1 { best = heard }
                }
                if let best { outcomeInput.yield(best) }
                outcomeInput.finish()
            } catch {
                state.withLock { $0.failure = error }
                outcomeInput.finish(throwing: ParakeetError.onDeviceFailed(error.localizedDescription))
            }
        }
    }

    private static func listen(to transcriber: SpeechTranscriber, in locale: Locale) async throws -> Heard {
        // A later result replaces the provisional ones it overlaps, because those are not
        // always sent again as final. Final ones stay whatever happens.
        var parts: [(range: CMTimeRange, isFinal: Bool, text: AttributedString)] = []
        for try await result in transcriber.results {
            parts.removeAll { !$0.isFinal && $0.range.intersection(result.range).duration > .zero }
            parts.append((result.range, result.isFinal, result.text))
        }
        parts.sort { $0.range.start < $1.range.start }

        var heard = Heard(locale: locale)
        var rated = 0.0
        for text in parts.map(\.text) {
            heard.text += String(text.characters)
            for run in text.runs {
                guard let confidence = run.transcriptionConfidence else { continue }
                let length = Double(text[run.range].characters.count)
                heard.confidence += confidence * length
                rated += length
            }
        }
        if rated > 0 { heard.confidence /= rated }
        return heard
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

        for try await heard in outcome {
            let rawText = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isEnglish = heard.locale.language.languageCode == .english
            let elapsed = started.duration(to: .now) / .milliseconds(1)
            return TranscriptionResponse(
                text: TranscriptCleanup.clean(rawText, options: options, isEnglish: isEnglish),
                rawText: rawText,
                durationSeconds: seconds,
                inferenceMs: elapsed,
                totalMs: elapsed,
                model: SpeechModel.apple.title,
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
