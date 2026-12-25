import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What AI Compose wrote, and where.
public struct Composition: Sendable, Equatable {
    public let text: String
    public let nodeName: String
}

public enum ComposeError: LocalizedError, Sendable, Equatable {
    /// No computer in the list can write, and the phone can't either. Holds what to do about it.
    case unavailable(String)
    case failed

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return reason
        case .failed: return "AI Compose couldn't write that"
        }
    }
}

public enum ComposeStatus: Sendable, Equatable {
    case ready
    case unavailable(String)
}

public protocol ComposeTransport: Sendable {
    func composeStatus(of node: TranscriptionNode) async -> ComposeStatus
    func compose(_ request: String, on node: TranscriptionNode) async throws -> String
}

/// Writes what the user asked for, with the first node in their list that has a language model.
/// Dictation can use another node: not every computer that can transcribe can write.
public struct Composer: Sendable {
    private let transport: any ComposeTransport

    public init(transport: any ComposeTransport = NodeRouter.shared) {
        self.transport = transport
    }

    /// Finds out which nodes can write. Do this while the user is still talking.
    ///
    /// The phone comes last when it isn't in the list. Nothing leaves it, so writing there beats
    /// not writing at all.
    public func check(_ listed: [TranscriptionNode]) async -> [(node: TranscriptionNode, status: ComposeStatus)] {
        let nodes = listed.contains { $0.kind == .thisDevice } ? listed : listed + [.thisDevice]
        return await withTaskGroup(of: (Int, ComposeStatus).self) { group in
            for (index, node) in nodes.enumerated() {
                group.addTask { [transport] in (index, await transport.composeStatus(of: node)) }
            }
            var statuses = [ComposeStatus?](repeating: nil, count: nodes.count)
            for await (index, status) in group { statuses[index] = status }
            return zip(nodes, statuses).map { ($0, $1 ?? .unavailable("")) }
        }
    }

    /// Why nothing can write. The phone's reason is the one the user can act on.
    public static func reason(_ checked: [(node: TranscriptionNode, status: ComposeStatus)]) -> String {
        guard case .unavailable(let reason)? = checked.first(where: { $0.node.kind == .thisDevice })?.status else {
            return OnDeviceWriter.unsupported
        }
        return reason
    }

    public func compose(
        _ request: String, using checked: [(node: TranscriptionNode, status: ComposeStatus)]
    ) async throws -> Composition {
        let ready = checked.filter { $0.status == .ready }.map(\.node)
        guard !ready.isEmpty else {
            throw ComposeError.unavailable(Self.reason(checked))
        }
        for node in ready {
            do {
                let text = try await transport.compose(request, on: node)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return Composition(text: text, nodeName: node.displayName) }
            } catch {
                try Task.checkCancellation()
            }
        }
        throw ComposeError.failed
    }
}

extension NodeRouter: ComposeTransport {
    public func composeStatus(of node: TranscriptionNode) async -> ComposeStatus {
        switch node.kind {
        case .thisDevice: return OnDeviceWriter.status
        case .computer:
            guard case .ready(let health) = await ParakeetClient.shared.status(of: node) else {
                return .unavailable("\(node.displayName) isn't answering")
            }
            return health.canCompose ? .ready : .unavailable("\(node.displayName) has no language model")
        }
    }

    public func compose(_ request: String, on node: TranscriptionNode) async throws -> String {
        switch node.kind {
        case .thisDevice: return try await OnDeviceWriter.compose(request)
        case .computer: return try await ParakeetClient.shared.compose(request, on: node)
        }
    }
}

/// Writes on the phone, with the language model that is part of Apple Intelligence. iOS runs
/// it in its own process, so it works within a keyboard's small memory limit, and offline.
public enum OnDeviceWriter {
    public static var status: ComposeStatus {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            switch model.availability {
            case .available: return .ready
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable("Turn on Apple Intelligence to use AI Compose")
            case .unavailable(.modelNotReady):
                return .unavailable("Apple Intelligence is still downloading")
            case .unavailable: break
            }
        }
        #endif
        return .unavailable(unsupported)
    }

    static let unsupported = "AI Compose needs a computer with Ollama"

    /// Loads the model while the user is still talking.
    public static func prewarm() {
        #if canImport(FoundationModels)
        guard #available(iOS 26, *), status == .ready else { return }
        session().prewarm()
        #endif
    }

    static func compose(_ request: String) async throws -> String {
        #if canImport(FoundationModels)
        guard #available(iOS 26, *) else { throw ComposeError.failed }
        let session = session()
        let writing = Task {
            try await session.respond(to: namingLanguage(request), options: Self.steady).content
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(25))
            writing.cancel()
        }
        defer { deadline.cancel() }
        let text = try await withTaskCancellationHandler {
            try await writing.value
        } onCancel: {
            writing.cancel()
        }
        return withoutBlanks(text, request: request)
        #else
        throw ComposeError.failed
        #endif
    }

    /// Small models like to leave blanks such as "[Your Name]". Those are worse than nothing
    /// in a message that is about to be sent.
    static func withoutBlanks(_ text: String, request: String) -> String {
        guard !request.contains("["), text.contains("[") else { return text }
        let lines = text.components(separatedBy: "\n").compactMap { line -> String? in
            let filled = line.replacingOccurrences(of: #"\s*\[[^\]\n]{1,40}\]"#, with: "", options: .regularExpression)
            return filled != line && filled.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).isEmpty
                ? nil : filled
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let instructions = """
    You are the writing key on a phone keyboard. The user says what they want written, and you write it. \
    Your answer is typed directly into the app they have open, as if they had written it themselves.

    Rules:
    - Answer with the finished text only. No introduction, no explanation, no quotation marks.
    - "Tell Sarah…", "ask Tom…", "text my mom…" and "write to my boss…" mean: write the message that person \
    will read, speaking to them as "you".
    - Use only what the user said. Never add reasons, dates, names or promises. Never write a blank to fill \
    in, such as [Name]. When a name is unknown, leave it out.
    - Follow the tone, format and length they ask for. Otherwise write plain, natural prose.
    - Use bullets only when they ask for a list. Write a subject, greeting and closing only when they ask for \
    an email or a letter.
    - If there is no request in it, return their words with grammar and punctuation fixed.
    """

    /// A small model follows examples more reliably than rules.
    static let examples = [
        ("tell Alex I'm stuck in traffic and to start without me", "Hey Alex, I'm stuck in traffic. Start without me!"),
        ("make a list call the bank pack the charger two shirts", "- Call the bank\n- Pack the charger\n- Two shirts"),
        (
            "write a formal email to my teacher saying I finished the report and it's attached",
            "Subject: Completed Report\n\nHello,\n\nI have finished the report. Please find it attached.\n\nThank you,"
        ),
        ("dile a Marta que la reunión es a las tres", "Hola Marta, la reunión es a las tres."),
        ("reply and say yes but make it sound excited", "Yes! I'd love to!"),
        ("so um I looked at the numbers and they're they're fine", "So I looked at the numbers and they're fine."),
    ]

    /// Adds the language to a request that isn't in English. The model otherwise tends to answer
    /// in English, and it only listens when this comes right after the request.
    static func namingLanguage(_ request: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(request)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              language != .english, confidence > 0.7,
              let name = Locale(identifier: "en").localizedString(forIdentifier: language.rawValue) else { return request }
        // "Traduz pra inglês…" already says which language it wants.
        let spoken = Locale(identifier: language.rawValue), words = request.lowercased()
        let asksForAnother = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).contains { code in
            guard code.count == 2, code != language.rawValue,
                  let other = spoken.localizedString(forLanguageCode: code) else { return false }
            return other.count > 3 && words.contains(other.lowercased())
        }
        return asksForAnother ? request : "\(request)\n\n(Write everything in \(name).)"
    }

    #if canImport(FoundationModels)
    /// Always the likeliest words, so the same request gives the same text.
    @available(iOS 26, *)
    private static var steady: GenerationOptions {
        #if compiler(>=6.4)
        GenerationOptions(samplingMode: .greedy)
        #else
        GenerationOptions(sampling: .greedy)
        #endif
    }

    /// Rewording what the user said is their own text, so the lighter guardrails apply.
    @available(iOS 26, *)
    private static let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)

    @available(iOS 26, *)
    private static func session() -> LanguageModelSession {
        func text(_ content: String) -> [Transcript.Segment] { [.text(.init(content: content))] }
        var entries: [Transcript.Entry] = [
            .instructions(.init(segments: text(instructions), toolDefinitions: [])),
        ]
        for (request, answer) in examples {
            entries.append(.prompt(.init(segments: text(request))))
            entries.append(.response(.init(assetIDs: [], segments: text(answer))))
        }
        return LanguageModelSession(model: model, transcript: Transcript(entries: entries))
    }
    #endif
}
