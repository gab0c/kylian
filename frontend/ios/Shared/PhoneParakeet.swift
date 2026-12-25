import Foundation
import os
import Parakeet

/// Keeps Parakeet loaded in this process, and decides whether it is safe to use.
///
/// The app downloads it once for both, but the keyboard and the app each load their own.
///
/// Measured in the keyboard of an iPhone 17 on iOS 27.2: the first load takes 11 s, because iOS
/// compiles the model, and later ones 0.1 s. It peaks at 66 MB, and five seconds of speech take
/// 0.08 s. The model itself is another 610 MB, which iOS doesn't count toward the 185 MB that a
/// keyboard may use. It does count them for an app.
public actor PhoneParakeet {
    public static let shared = PhoneParakeet()

    public static let languages = Parakeet.languages
    public static let downloadBytes = Parakeet.downloadBytes

    /// What a load needs at its peak, and a dictation after it.
    private static let neededMemory = 80_000_000
    /// How often iOS may stop the keyboard during a load before Kylian gives up on it.
    private static let maxFailures = 2

    /// Only iPhones with 8 GB of memory let a keyboard use enough of it.
    public static let isSupported = ProcessInfo.processInfo.physicalMemory > 7_000_000_000

    // MARK: - The download

    private static let folder: URL = {
        let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appending(path: "Library/Application Support")
        return (shared ?? .applicationSupportDirectory).appending(path: "Models", directoryHint: .isDirectory)
    }()

    public static var isDownloaded: Bool { Parakeet.isDownloaded(in: folder) }

    /// Call this from the app only. A download that stopped carries on where it was.
    public static func download(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try await Parakeet.download(to: folder, onProgress: onProgress)
        forgetFailures()
    }

    public static func removeDownload() async {
        await shared.unload()
        try? FileManager.default.removeItem(at: Parakeet.directory(in: folder))
        await shared.clearCompiledCopy()
        forgetFailures()
    }

    // MARK: - What happened before

    /// What the app and the keyboard each remember about loading it.
    private struct Record: Codable {
        /// What it was last loaded with. iOS compiles it again after an update of either.
        var loadedWith: String?
        /// Times it was started and never finished, which means that iOS stopped the process.
        var failures = 0
    }

    public enum KeyboardState: Sendable {
        case notUsedYet
        case ready
        /// It asked for more memory than iOS allows, so the keyboard stopped trying.
        case gaveUp
    }

    /// For the app, which can't look inside the keyboard.
    public static var keyboardState: KeyboardState {
        let record = record(of: AppGroup.keyboardBundleIdentifier)
        if record.failures >= maxFailures { return .gaveUp }
        return record.loadedWith == version ? .ready : .notUsedYet
    }

    public static func forgetFailures() {
        for bundle in [AppGroup.keyboardBundleIdentifier, Bundle.main.bundleIdentifier ?? ""] {
            var record = record(of: bundle)
            record.failures = 0
            save(record, of: bundle)
        }
    }

    private static var version: String {
        let folder = Parakeet.directory(in: folder).path(percentEncoded: false)
        let created = (try? FileManager.default.attributesOfItem(atPath: folder))?[.creationDate] as? Date
        return "\(ProcessInfo.processInfo.operatingSystemVersionString) \(created?.timeIntervalSince1970 ?? 0)"
    }

    private static func key(_ bundle: String) -> String { "pf.parakeet.\(bundle)" }

    private static func record(of bundle: String) -> Record {
        let data = UserDefaults(suiteName: AppGroup.identifier)?.data(forKey: key(bundle))
        return data.flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
    }

    private static func save(_ record: Record, of bundle: String) {
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        defaults?.set(try? JSONEncoder().encode(record), forKey: key(bundle))
        // Without this, iOS could stop the process before it is written.
        defaults?.synchronize()
    }

    private let bundle = Bundle.main.bundleIdentifier ?? ""

    private var record: Record {
        get { Self.record(of: bundle) }
        set { Self.save(newValue, of: bundle) }
    }

    // MARK: - Loading

    private var model: Parakeet?
    private var loading: Task<Parakeet, Error>?
    private var isHidden = false

    public var isLoaded: Bool { model != nil }

    private var canLoad: Bool {
        Self.isSupported && record.failures < Self.maxFailures && Self.isDownloaded
    }

    /// Whether a dictation can count on it. The user talks for longer than a normal load takes,
    /// but not than the first one, when iOS compiles the model.
    public var isUsable: Bool {
        model != nil || (canLoad && record.loadedWith == Self.version)
    }

    /// Whether the slow first load is still ahead or going on.
    public var needsFirstLoad: Bool { model == nil && canLoad && record.loadedWith != Self.version }

    /// Loads it ahead of a dictation. Returns once it is loaded, or can't be.
    public func prepare() async {
        guard Self.isDownloaded else {
            if record.loadedWith != nil { clearCompiledCopy() }
            return
        }
        guard canLoad else { return }
        _ = try? await load().value
    }

    /// The model takes memory from other apps, so it only stays while the user can see Kylian.
    public func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        if model != nil {
            if hidden { unload() }
        } else if loading != nil {
            // iOS may stop a hidden keyboard whenever it wants, which says nothing about the model.
            record.failures = max(0, record.failures + (hidden ? -1 : 1))
        }
    }

    /// The next dictation loads it again.
    public func unload() {
        guard model != nil else { return }
        model = nil
        loading = nil
    }

    private func load() -> Task<Parakeet, Error> {
        if let loading { return loading }
        let task = Task {
            do {
                let model = try await loadNow()
                if isHidden { loading = nil } else { self.model = model }
                return model
            } catch {
                loading = nil
                throw error
            }
        }
        loading = task
        return task
    }

    private func loadNow() async throws -> Parakeet {
        // The simulator has no limit, and says 0.
        let available = os_proc_available_memory()
        guard available == 0 || available > Self.neededMemory else { throw ParakeetError.phoneNotReady }
        let version = Self.version
        noteStart()
        let model = try await Parakeet.load(from: Self.folder)
        record = Record(loadedWith: version)
        return model
    }

    /// Notes that something risky started. If iOS stops the process, the note is still there.
    private func noteStart() {
        if !isHidden { record.failures += 1 }
    }

    /// Core ML keeps what it compiled in this process's own caches.
    private func clearCompiledCopy() {
        let caches = URL.cachesDirectory
        for folder in [caches, caches.appending(path: bundle)] {
            try? FileManager.default.removeItem(at: folder.appending(path: "com.apple.e5rt.e5bundlecache"))
        }
        record.loadedWith = nil
    }

    // MARK: - Transcribing

    func transcribe(_ pcm: Data, listeningFor words: [String]) async throws -> String {
        let model = try await load().value
        noteStart()
        defer { record.failures = 0 }
        return try await model.transcribe(pcm, listeningFor: words)
    }

    static func openStream(languages: [String], options: DictationOptions) -> any NodeStream {
        ParakeetStream(languages: languages, options: options)
    }
}

/// One dictation on Parakeet. It transcribes long recordings a minute at a time while the user
/// is still talking, which saves memory and leaves little to do at the end.
private final class ParakeetStream: NodeStream {
    private static let bytesPerSecond = Parakeet.sampleRate * 2
    private static let maxPieceSeconds = 60

    private struct State {
        var pcm = Data()
        var bytes = 0
        /// The text of everything up to the last piece.
        var text: Task<String, Error>?
    }

    private let languages: [String]
    private let options: DictationOptions
    private let words: [String]
    /// Delivers the transcript once, so that `cancel` and the deadline work whatever the model does.
    private let outcome: AsyncThrowingStream<String, Error>
    private let outcomeInput: AsyncThrowingStream<String, Error>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(languages: [String], options: DictationOptions) {
        self.languages = languages
        self.options = options
        words = options.dictionary.suffix(100).compactMap(\.wordToListenFor)
        (outcome, outcomeInput) = AsyncThrowingStream<String, Error>.makeStream()
        Task { await PhoneParakeet.shared.prepare() }
    }

    func send(_ pcm: Data) async throws {
        state.withLock {
            $0.pcm.append(pcm)
            $0.bytes += pcm.count
            while $0.pcm.count > Self.maxPieceSeconds * Self.bytesPerSecond {
                let end = Self.quietestPoint(in: $0.pcm)
                transcribe($0.pcm.prefix(end), &$0)
                $0.pcm = Data($0.pcm.dropFirst(end))
            }
        }
    }

    private func transcribe(_ piece: Data, _ state: inout State) {
        let previous = state.text
        let piece = Data(piece)
        state.text = Task { [words] in
            let before = try await previous?.value ?? ""
            let text = try await PhoneParakeet.shared.transcribe(piece, listeningFor: words)
            return before.isEmpty ? text : "\(before) \(text)"
        }
    }

    func finish() async throws -> TranscriptionResponse {
        let started = ContinuousClock.now
        let (text, bytes) = state.withLock {
            if !$0.pcm.isEmpty { transcribe($0.pcm, &$0) }
            $0.pcm = Data()
            return ($0.text, $0.bytes)
        }
        let seconds = Double(bytes) / Double(Self.bytesPerSecond)
        let delivering = Task { [outcomeInput] in
            do {
                outcomeInput.yield(try await text?.value ?? "")
                outcomeInput.finish()
            } catch {
                outcomeInput.finish(throwing: ParakeetError.onDeviceFailed(error.localizedDescription))
            }
        }
        // It normally needs well under a second. Past this, let something else have the audio.
        let deadline = Task { [outcomeInput] in
            try await Task.sleep(for: .seconds(5 + seconds / 10))
            outcomeInput.finish(throwing: ParakeetError.onDeviceFailed("took too long"))
        }
        defer {
            deadline.cancel()
            delivering.cancel()
        }

        for try await raw in outcome {
            let rawText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let elapsed = started.duration(to: .now) / .milliseconds(1)
            return TranscriptionResponse(
                text: TranscriptCleanup.clean(
                    rawText, options: options, isEnglish: SpokenLanguages.isEnglish(rawText, spoken: languages)
                ),
                rawText: rawText,
                durationSeconds: seconds,
                inferenceMs: elapsed,
                totalMs: elapsed,
                model: SpeechModel.parakeet.title,
                mode: options.mode.rawValue
            )
        }
        throw ParakeetError.cancelled
    }

    func cancel() {
        state.withLock {
            $0.text?.cancel()
            $0.pcm = Data()
        }
        outcomeInput.finish(throwing: ParakeetError.cancelled)
    }

    /// Where to cut, in bytes: the quietest tenth of a second of the last ten seconds, which
    /// is most likely between two words.
    private static func quietestPoint(in pcm: Data) -> Int {
        let step = bytesPerSecond / 10
        let limit = maxPieceSeconds * bytesPerSecond
        return stride(from: limit - 10 * bytesPerSecond, to: limit, by: step).min { loudness($0) < loudness($1) }! + step / 2

        func loudness(_ start: Int) -> Int {
            pcm.withUnsafeBytes { bytes in
                UnsafeRawBufferPointer(rebasing: bytes[start..<start + step]).bindMemory(to: Int16.self)
                    .reduce(0) { $0 + Int($1.magnitude) }
            }
        }
    }
}

private extension DictionaryEntry {
    /// A name or a piece of jargon can be listened for. A whole snippet can't.
    var wordToListenFor: String? {
        let words = replacement.split(whereSeparator: \.isWhitespace)
        let letters = replacement.count(where: \.isLetter)
        return (1...3).contains(words.count) && letters >= 4 ? words.joined(separator: " ") : nil
    }
}
