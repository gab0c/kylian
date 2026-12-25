import Foundation
import Observation

public enum AppGroup {
    public static let identifier: String = {
        if let value = Bundle.main.object(forInfoDictionaryKey: "KYAppGroupID") as? String,
           !value.isEmpty, !value.contains("$(") {
            return value
        }
        return "group.com.example.Kylian"
    }()

    /// The node set in Local.xcconfig, or nil when it was left at the example.
    public static let defaultServerURL: String? = {
        if let value = Bundle.main.object(forInfoDictionaryKey: "KYDefaultServerURL") as? String,
           !value.isEmpty, !value.contains("$("), !value.contains("your-node") {
            return value
        }
        return nil
    }()

    public static let keyboardBundleIdentifier: String = {
        if let value = Bundle.main.object(forInfoDictionaryKey: "KYKeyboardBundleID") as? String,
           !value.isEmpty, !value.contains("$(") {
            return value
        }
        return "Kylian.Keyboard"
    }()

    public static let urlScheme = "kylian"
}

public enum TranscriptionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case formal
    case casual
    case veryCasual = "very_casual"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = Self.fromLegacyRawValue(raw)
    }

    public static func fromLegacyRawValue(_ raw: String) -> TranscriptionMode {
        switch raw.lowercased() {
        case "formal", "clean", "notes", "raw":
            return .formal
        case "casual":
            return .casual
        case "very_casual", "verycasual":
            return .veryCasual
        default:
            return .formal
        }
    }

    public var title: String {
        switch self {
        case .formal: return "Formal"
        case .casual: return "Casual"
        case .veryCasual: return "very casual"
        }
    }

    public var subtitle: String {
        switch self {
        case .formal: return "Full punctuation & casing, removes fillers, supports bullets"
        case .casual: return "Natural casing & commas, drops trailing period"
        case .veryCasual: return "All lowercase, keeps natural commas, no trailing period"
        }
    }

    public var shortHint: String {
        switch self {
        case .formal: return "Full punctuation"
        case .casual: return "No trailing period"
        case .veryCasual: return "Lowercase, no period"
        }
    }

    public var symbolName: String {
        switch self {
        case .formal: return "briefcase"
        case .casual: return "bubble.left"
        case .veryCasual: return "textformat.abc"
        }
    }

    public var next: TranscriptionMode {
        switch self {
        case .formal: return .casual
        case .casual: return .veryCasual
        case .veryCasual: return .formal
        }
    }
}

/// What holding down one of the keyboard's two microphone buttons does.
public enum HoldAction: String, CaseIterable, Identifiable, Sendable {
    case emoji
    case undo
    case nextStyle = "next_style"
    case nextKeyboard = "next_keyboard"
    case nothing

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .emoji: return "Emoji"
        case .undo: return "Undo Last Dictation"
        case .nextStyle: return "Switch Profile"
        case .nextKeyboard: return "Next Keyboard"
        case .nothing: return "Nothing"
        }
    }
}

public struct DictionaryEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var spoken: String
    public var replacement: String
    public var caseSensitive: Bool

    public init(
        id: String = UUID().uuidString.lowercased(),
        spoken: String,
        replacement: String,
        caseSensitive: Bool = false
    ) {
        self.id = id
        self.spoken = spoken
        self.replacement = replacement
        self.caseSensitive = caseSensitive
    }

    enum CodingKeys: String, CodingKey {
        case id
        case spoken
        case replacement
        case caseSensitive = "case_sensitive"
    }
}

public struct DictationRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var rawText: String
    public var createdAt: Date
    public var durationSeconds: Double
    public var inferenceMs: Double
    public var mode: TranscriptionMode
    public var source: String
    public var nodeName: String?
    /// Set when AI Compose wrote the text. `rawText` is then what the user asked for.
    public var isComposed: Bool?

    public init(
        id: UUID = UUID(),
        text: String,
        rawText: String,
        createdAt: Date = Date(),
        durationSeconds: Double,
        inferenceMs: Double,
        mode: TranscriptionMode,
        source: String,
        nodeName: String? = nil,
        isComposed: Bool? = nil
    ) {
        self.id = id
        self.text = text
        self.rawText = rawText
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.inferenceMs = inferenceMs
        self.mode = mode
        self.source = source
        self.nodeName = nodeName
        self.isComposed = isComposed
    }
}

@MainActor
@Observable
public final class SharedStore {
    public static let shared = SharedStore()

    private enum Keys {
        static let nodes = "pf.nodes"
        static let languages = "pf.languages"
        /// The single address older versions stored. Only read, to move it into `nodes`.
        static let legacyServerURL = "pf.serverURL"
        static let legacyAPIToken = "pf.apiToken"
        static let mode = "pf.mode"
        static let useStreamingWebSocket = "pf.useStreamingWebSocket"
        static let smartSpacing = "pf.smartSpacing"
        static let enableHaptics = "pf.enableHaptics"
        static let prewarmWebView = "pf.prewarmWebView"
        static let autoTrailingSpace = "pf.autoTrailingSpace"
        static let holdDictate = "pf.holdDictate"
        static let holdCompose = "pf.holdCompose"
        static let autoCorrect = "pf.autoCorrect"
        static let ignoredCorrections = "pf.ignoredCorrections"
        static let declinedFixes = "pf.declinedFixes"
        static let emojiHistory = "pf.emojiHistory"
        static let dictionary = "pf.dictionary"
        static let history = "pf.history"
        static let didSeedDefaults = "pf.didSeedDefaults"
        static let pendingHandoffText = "pf.pendingHandoffText"
        static let pendingHandoffTimestamp = "pf.pendingHandoffTimestamp"
        static let lastDiagnostic = "pf.lastDiagnostic"
    }

    private let defaults: UserDefaults
    public let isAppGroupActive: Bool

    // The app and keyboard share these. Saving only real changes keeps one of them from
    // undoing an edit in the other just by reloading.

    /// Every node the user added, most preferred first.
    public var nodes: [TranscriptionNode] {
        didSet { if nodes != oldValue { saveCodable(nodes, forKey: Keys.nodes) } }
    }

    /// The nodes a dictation may use, most preferred first.
    public var usableNodes: [TranscriptionNode] {
        nodes.filter(\.isUsable).map {
            var node = $0
            node.languages = languages
            return node
        }
    }

    /// What the user speaks, as identifiers such as "pt-BR", with the main one first.
    public var languages: [String] {
        didSet { if languages != oldValue { defaults.set(languages, forKey: Keys.languages) } }
    }

    public var mode: TranscriptionMode {
        didSet { defaults.set(mode.rawValue, forKey: Keys.mode) }
    }

    public var useStreamingWebSocket: Bool {
        didSet { defaults.set(useStreamingWebSocket, forKey: Keys.useStreamingWebSocket) }
    }

    public var smartSpacing: Bool {
        didSet { defaults.set(smartSpacing, forKey: Keys.smartSpacing) }
    }

    public var enableHaptics: Bool {
        didSet { defaults.set(enableHaptics, forKey: Keys.enableHaptics) }
    }

    public var prewarmWebView: Bool {
        didSet { defaults.set(prewarmWebView, forKey: Keys.prewarmWebView) }
    }

    public var autoTrailingSpace: Bool {
        didSet { defaults.set(autoTrailingSpace, forKey: Keys.autoTrailingSpace) }
    }

    /// What holding the microphone button does.
    public var holdDictate: HoldAction {
        didSet { if holdDictate != oldValue { defaults.set(holdDictate.rawValue, forKey: Keys.holdDictate) } }
    }

    /// What holding the AI Compose button does.
    public var holdCompose: HoldAction {
        didSet { if holdCompose != oldValue { defaults.set(holdCompose.rawValue, forKey: Keys.holdCompose) } }
    }

    public var autoCorrect: Bool {
        didSet { if autoCorrect != oldValue { defaults.set(autoCorrect, forKey: Keys.autoCorrect) } }
    }

    /// Words the user changed back after a correction, in lowercase.
    public var ignoredCorrections: [String] {
        get { defaults.stringArray(forKey: Keys.ignoredCorrections) ?? [] }
        set { defaults.set(Array(newValue.suffix(500)), forKey: Keys.ignoredCorrections) }
    }

    /// Fixes to a dictation that the user didn't want Kylian to learn.
    public var declinedFixes: [String] {
        get { defaults.stringArray(forKey: Keys.declinedFixes) ?? [] }
        set { defaults.set(Array(newValue.suffix(200)), forKey: Keys.declinedFixes) }
    }

    /// Encoded by the keyboard, which is the only one that uses it.
    public var emojiHistory: Data? {
        get { defaults.data(forKey: Keys.emojiHistory) }
        set { defaults.set(newValue, forKey: Keys.emojiHistory) }
    }

    public var dictionary: [DictionaryEntry] {
        didSet { if dictionary != oldValue { saveCodable(dictionary, forKey: Keys.dictionary) } }
    }

    public var history: [DictationRecord] {
        didSet { if history != oldValue { saveCodable(history, forKey: Keys.history) } }
    }

    public var lastDiagnostic: String {
        didSet { defaults.set(lastDiagnostic, forKey: Keys.lastDiagnostic) }
    }

    private init() {
        if let suite = UserDefaults(suiteName: AppGroup.identifier) {
            self.defaults = suite
            self.isAppGroupActive = true
        } else {
            self.defaults = .standard
            self.isAppGroupActive = false
        }

        self.nodes = Self.loadNodes(from: defaults)
        self.languages = Self.loadLanguages(from: defaults)
        self.mode = TranscriptionMode.fromLegacyRawValue(defaults.string(forKey: Keys.mode) ?? "")
        self.useStreamingWebSocket = defaults.object(forKey: Keys.useStreamingWebSocket) as? Bool ?? true
        self.smartSpacing = defaults.object(forKey: Keys.smartSpacing) as? Bool ?? true
        self.enableHaptics = defaults.object(forKey: Keys.enableHaptics) as? Bool ?? true
        self.prewarmWebView = defaults.object(forKey: Keys.prewarmWebView) as? Bool ?? true
        self.autoTrailingSpace = defaults.object(forKey: Keys.autoTrailingSpace) as? Bool ?? false
        self.holdDictate = Self.loadHoldAction(from: defaults, forKey: Keys.holdDictate)
        self.holdCompose = Self.loadHoldAction(from: defaults, forKey: Keys.holdCompose)
        self.autoCorrect = defaults.object(forKey: Keys.autoCorrect) as? Bool ?? true
        self.lastDiagnostic = defaults.string(forKey: Keys.lastDiagnostic) ?? ""

        let loadedDict: [DictionaryEntry] = Self.loadCodable(from: defaults, forKey: Keys.dictionary) ?? []
        let seededDefaults: [DictionaryEntry]?
        if loadedDict.isEmpty && !defaults.bool(forKey: Keys.didSeedDefaults) {
            let seeded = [
                DictionaryEntry(spoken: "whisper flow", replacement: "Wispr Flow"),
                DictionaryEntry(spoken: "whisperflow", replacement: "Wispr Flow"),
                DictionaryEntry(spoken: "tail scale", replacement: "Tailscale"),
                DictionaryEntry(spoken: "parakeet", replacement: "Parakeet"),
            ]
            self.dictionary = seeded
            seededDefaults = seeded
        } else {
            self.dictionary = loadedDict
            seededDefaults = nil
        }

        self.history = Self.loadCodable(from: defaults, forKey: Keys.history) ?? []

        if let seededDefaults {
            defaults.set(true, forKey: Keys.didSeedDefaults)
            saveCodable(seededDefaults, forKey: Keys.dictionary)
        }
    }

    public func reload() {
        defaults.synchronize()
        nodes = Self.loadNodes(from: defaults)
        languages = Self.loadLanguages(from: defaults)
        mode = TranscriptionMode.fromLegacyRawValue(defaults.string(forKey: Keys.mode) ?? "")
        useStreamingWebSocket = defaults.object(forKey: Keys.useStreamingWebSocket) as? Bool ?? true
        smartSpacing = defaults.object(forKey: Keys.smartSpacing) as? Bool ?? true
        enableHaptics = defaults.object(forKey: Keys.enableHaptics) as? Bool ?? true
        prewarmWebView = defaults.object(forKey: Keys.prewarmWebView) as? Bool ?? true
        autoTrailingSpace = defaults.object(forKey: Keys.autoTrailingSpace) as? Bool ?? false
        holdDictate = Self.loadHoldAction(from: defaults, forKey: Keys.holdDictate)
        holdCompose = Self.loadHoldAction(from: defaults, forKey: Keys.holdCompose)
        autoCorrect = defaults.object(forKey: Keys.autoCorrect) as? Bool ?? true
        lastDiagnostic = defaults.string(forKey: Keys.lastDiagnostic) ?? ""
        if let loadedDict: [DictionaryEntry] = Self.loadCodable(from: defaults, forKey: Keys.dictionary) {
            dictionary = loadedDict
        }
        if let loadedHistory: [DictationRecord] = Self.loadCodable(from: defaults, forKey: Keys.history) {
            history = loadedHistory
        }
    }

    public func appendHistory(_ record: DictationRecord) {
        var next = history
        next.insert(record, at: 0)
        if next.count > 100 {
            next = Array(next.prefix(100))
        }
        history = next
    }

    public func deleteHistory(at offsets: IndexSet) {
        var next = history
        for index in offsets.sorted(by: >) {
            if next.indices.contains(index) {
                next.remove(at: index)
            }
        }
        history = next
    }

    public func clearHistory() {
        history = []
    }

    public func setPendingHandoffText(_ text: String) {
        defaults.set(text, forKey: Keys.pendingHandoffText)
        defaults.set(Date().timeIntervalSince1970, forKey: Keys.pendingHandoffTimestamp)
        defaults.synchronize()
    }

    public func consumePendingHandoffText(maxAgeSeconds: TimeInterval = 90) -> String? {
        defaults.synchronize()
        guard let text = defaults.string(forKey: Keys.pendingHandoffText), !text.isEmpty else {
            return nil
        }
        let ts = defaults.double(forKey: Keys.pendingHandoffTimestamp)
        defaults.removeObject(forKey: Keys.pendingHandoffText)
        defaults.removeObject(forKey: Keys.pendingHandoffTimestamp)
        defaults.synchronize()
        guard Date().timeIntervalSince1970 - ts <= maxAgeSeconds else {
            return nil
        }
        return text
    }

    private static func loadHoldAction(from defaults: UserDefaults, forKey key: String) -> HoldAction {
        defaults.string(forKey: key).flatMap(HoldAction.init) ?? .emoji
    }

    static func loadLanguages(
        from defaults: UserDefaults, ofPhone: [String] = SpokenLanguages.ofPhone
    ) -> [String] {
        if let saved = defaults.stringArray(forKey: Keys.languages), !saved.isEmpty { return saved }
        // Older versions kept one language with the phone's own entry in the list of nodes.
        struct OldNode: Decodable { let language: String? }
        let old: [OldNode] = loadCodable(from: defaults, forKey: Keys.nodes) ?? []
        return SpokenLanguages.unique(old.compactMap(\.language) + ofPhone)
    }

    static func loadNodes(
        from defaults: UserDefaults,
        defaultAddress: String? = AppGroup.defaultServerURL,
        deviceCanTranscribe: Bool = OnDeviceSpeech.isSupported || PhoneParakeet.isSupported
    ) -> [TranscriptionNode] {
        var nodes = loadSavedNodes(from: defaults, defaultAddress: defaultAddress)
        if deviceCanTranscribe, !nodes.contains(where: { $0.kind == .thisDevice }) {
            // First, because it is the fastest and works offline. The user can move it.
            nodes.insert(.thisDevice, at: 0)
        }
        return nodes
    }

    private static func loadSavedNodes(from defaults: UserDefaults, defaultAddress: String?) -> [TranscriptionNode] {
        if let saved: [TranscriptionNode] = loadCodable(from: defaults, forKey: Keys.nodes) {
            return saved
        }
        guard let address = defaults.string(forKey: Keys.legacyServerURL) ?? defaultAddress else { return [] }
        let node = TranscriptionNode(
            id: firstNodeID,
            address: address,
            token: defaults.string(forKey: Keys.legacyAPIToken) ?? ""
        )
        return node.baseURL == nil ? [] : [node]
    }

    /// Fixed, so the app and keyboard agree on the first node before either has saved it.
    private static let firstNodeID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(from defaults: UserDefaults, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
