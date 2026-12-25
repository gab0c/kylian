import XCTest
@testable import Kylian

private let mac = TranscriptionNode(name: "Mac", address: "https://mac.example.ts.net")
private let homelab = TranscriptionNode(name: "Homelab", address: "https://homelab.example.ts.net")
private let laptop = TranscriptionNode(name: "Laptop", address: "https://laptop.example.ts.net")
private let phone = TranscriptionNode.thisDevice
private let speech = Data(repeating: 7, count: 200_000)

/// Computers that can be switched off, and that report the audio they were given.
private actor Fleet: NodeTransport {
    var down: Set<String> = []
    var models: [String: String] = [:]
    var phoneNeedsDownload = false
    var delays: [String: Duration] = [:]
    var refusesStreams = false
    var hangsOnFinish: Set<String> = []
    var failsOnFinish: Set<String> = []
    var checks: [String] = []
    var streams: [String] = []
    var uploads: [String] = []
    var received: [String: Data] = [:]
    var breaksAfterBytes: [String: Int] = [:]

    func set(_ change: @Sendable (isolated Fleet) -> Void) { change(self) }

    func status(of node: TranscriptionNode) async -> NodeStatus {
        checks.append(node.displayName)
        if node.kind == .thisDevice, phoneNeedsDownload { return .needsDownload }
        if let delay = delays[node.displayName] { try? await Task.sleep(for: delay) }
        guard !down.contains(node.displayName) else { return .unreachable("off") }
        return .ready(HealthResponse(
            status: "ok", ready: true, model: models[node.displayName] ?? "test", sampleRate: 16_000,
            device: "test", authRequired: false, uptimeSeconds: 1
        ))
    }

    func openStream(to node: TranscriptionNode, options: DictationOptions) async throws -> any NodeStream {
        if refusesStreams || down.contains(node.displayName) { throw ParakeetError.serverUnreachable("off") }
        streams.append(node.displayName)
        received[node.displayName] = Data()
        return FakeStream(fleet: self, name: node.displayName)
    }

    func receive(_ data: Data, on name: String) throws {
        received[name, default: Data()].append(data)
        if let limit = breaksAfterBytes[name], received[name]!.count > limit {
            down.insert(name)
            throw ParakeetError.serverUnreachable("dropped")
        }
    }

    func result(on name: String) throws -> TranscriptionResponse {
        if down.contains(name) { throw ParakeetError.serverUnreachable("off") }
        return try JSONDecoder().decode(TranscriptionResponse.self, from: Data("""
        {"text":"hi","raw_text":"hi","duration_seconds":1,"inference_ms":1,"total_ms":1,"model":"m","mode":"formal"}
        """.utf8))
    }

    func transcribe(pcm: Data, on node: TranscriptionNode, options: DictationOptions) async throws -> TranscriptionResponse {
        uploads.append(node.displayName)
        received[node.displayName] = pcm
        return try result(on: node.displayName)
    }
}

private final class FakeStream: NodeStream, @unchecked Sendable {
    let fleet: Fleet
    let name: String
    private let lock = NSLock()
    private var cancelled = false

    init(fleet: Fleet, name: String) {
        self.fleet = fleet
        self.name = name
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    func send(_ pcm: Data) async throws {
        if isCancelled { throw ParakeetError.cancelled }
        try await fleet.receive(pcm, on: name)
    }

    func finish() async throws -> TranscriptionResponse {
        while await fleet.hangsOnFinish.contains(name) {
            if isCancelled { throw ParakeetError.cancelled }
            try await Task.sleep(for: .milliseconds(5))
        }
        if await fleet.failsOnFinish.contains(name) { throw ParakeetError.onDeviceFailed("took too long") }
        return try await fleet.result(on: name)
    }
}

final class NodeFailoverTests: XCTestCase {
    private let fleet = Fleet()

    private func directory(maxAge: TimeInterval = 30, grace: Duration = .milliseconds(150)) -> NodeDirectory {
        NodeDirectory(maxAge: maxAge, grace: grace) { [fleet] in await fleet.status(of: $0) }
    }

    private func session(
        _ nodes: [TranscriptionNode], streaming: Bool = true, directory: NodeDirectory? = nil
    ) -> DictationSession {
        DictationSession(
            nodes: nodes,
            options: DictationOptions(mode: .formal, dictionary: [], context: nil, smartSpacing: true),
            useStreaming: streaming,
            directory: directory ?? self.directory(),
            transport: fleet,
            checkInterval: .milliseconds(20)
        )
    }

    private func speak(into session: DictationSession, from start: Int = 0, to end: Int = speech.count) async {
        for offset in stride(from: start, to: end, by: 4_000) {
            await session.appendPCMChunk(speech.subdata(in: offset..<min(offset + 4_000, end)))
        }
    }

    // MARK: Choosing

    func testPrefersTheFirstNodeEvenWhenALaterOneAnswersSooner() async {
        await fleet.set { $0.delays["Mac"] = .milliseconds(40) }
        let best = await directory().best(of: [mac, homelab])
        XCTAssertEqual(best, mac)
    }

    func testMovesDownTheListWhenTheFirstIsOff() async {
        await fleet.set { $0.down = ["Mac", "Homelab"] }
        let best = await directory().best(of: [mac, homelab, laptop])
        XCTAssertEqual(best, laptop)
    }

    func testDoesNotWaitLongForASleepingNode() async {
        await fleet.set { $0.delays["Mac"] = .seconds(20); $0.down = ["Mac"] }
        let start = ContinuousClock.now
        let best = await directory().best(of: [mac, homelab])
        XCTAssertEqual(best, homelab)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
    }

    func testReturnsToThePreferredNodeOnceItIsBack() async {
        let directory = directory(maxAge: 0)
        await fleet.set { $0.down = ["Mac"] }
        let first = await directory.best(of: [mac, homelab])
        await fleet.set { $0.down = [] }
        let second = await directory.best(of: [mac, homelab])
        XCTAssertEqual([first, second], [homelab, mac])
    }

    /// An English-only model writes nonsense when it hears Portuguese.
    func testPrefersANodeThatKnowsAllOfTheUsersLanguages() async {
        await fleet.set { $0.models["Mac"] = "parakeet-small" }
        var (small, standard) = (mac, homelab)
        small.languages = ["en-CA", "pt-BR"]
        standard.languages = small.languages
        let directory = directory()
        let first = await directory.best(of: [small, standard])
        let again = await directory.best(of: [small, standard])
        XCTAssertEqual([first, again], [standard, standard])

        await fleet.set { $0.down = ["Homelab"] }
        let onlyOne = await directory.best(of: [small, standard], ignoringRecentChecks: true)
        XCTAssertEqual(onlyOne, small)

        small.languages = ["en-CA"]
        standard.languages = small.languages
        await fleet.set { $0.down = [] }
        let english = await directory.best(of: [small, standard])
        XCTAssertEqual(english, small)
    }

    func testRecentChecksAreReused() async {
        let directory = directory()
        _ = await directory.best(of: [mac])
        _ = await directory.best(of: [mac])
        let checks = await fleet.checks
        XCTAssertEqual(checks.count, 1)
    }

    // MARK: Dictating

    func testStreamsAllAudioInOrderIncludingWhatCameBeforeTheConnection() async throws {
        await fleet.set { $0.delays["Mac"] = .milliseconds(50) }
        let session = session([mac])
        await session.open()
        await speak(into: session)
        let response = try await session.finish()
        let received = await fleet.received["Mac"]
        let uploads = await fleet.uploads
        XCTAssertEqual(response.nodeName, "Mac")
        XCTAssertEqual(received, speech)
        XCTAssertEqual(uploads, [])
    }

    func testAnotherNodeTakesOverMidDictationWithAllTheAudio() async throws {
        await fleet.set { $0.breaksAfterBytes["Mac"] = 60_000 }
        let session = session([mac, homelab], directory: directory(maxAge: 0))
        await session.open()
        await speak(into: session, to: 100_000)
        try await Task.sleep(for: .milliseconds(100))
        await speak(into: session, from: 100_000)
        let response = try await session.finish()
        let received = await fleet.received["Homelab"]
        let streams = await fleet.streams
        XCTAssertEqual(response.nodeName, "Homelab")
        XCTAssertEqual(received, speech)
        XCTAssertEqual(streams, ["Mac", "Homelab"])
    }

    func testNoticesANodeThatFallsAsleepWhileTheUserTalks() async throws {
        let session = session([mac, homelab])
        await session.open()
        await speak(into: session, to: 100_000)
        try await Task.sleep(for: .milliseconds(10))
        await fleet.set { $0.down = ["Mac"] }
        try await Task.sleep(for: .milliseconds(150))
        await speak(into: session, from: 100_000)
        let response = try await session.finish()
        let received = await fleet.received["Homelab"]
        let uploads = await fleet.uploads
        XCTAssertEqual(response.nodeName, "Homelab")
        XCTAssertEqual(received, speech)
        XCTAssertEqual(uploads, [])
    }

    func testTakesOverWhenANodeGoesSilentWhileTranscribing() async throws {
        await fleet.set { $0.hangsOnFinish = ["Mac"] }
        let session = session([mac, homelab])
        await session.open()
        await speak(into: session)
        let finishing = Task { try await session.finish() }
        try await Task.sleep(for: .milliseconds(100))
        await fleet.set { $0.down = ["Mac"] }
        let response = try await finishing.value
        let received = await fleet.received["Homelab"]
        XCTAssertEqual(response.nodeName, "Homelab")
        XCTAssertEqual(received, speech)
    }

    func testWaitsForASlowNodeThatIsStillUp() async throws {
        await fleet.set { $0.hangsOnFinish = ["Mac"] }
        let session = session([mac, homelab])
        await session.open()
        await speak(into: session)
        let finishing = Task { try await session.finish() }
        try await Task.sleep(for: .milliseconds(200))
        await fleet.set { $0.hangsOnFinish = [] }
        let response = try await finishing.value
        XCTAssertEqual(response.nodeName, "Mac")
    }

    func testUploadsWhenStreamingIsRefused() async throws {
        await fleet.set { $0.refusesStreams = true }
        let session = session([mac, homelab])
        await session.open()
        await speak(into: session)
        let response = try await session.finish()
        let received = await fleet.received["Mac"]
        XCTAssertEqual(response.nodeName, "Mac")
        XCTAssertEqual(received, speech)
    }

    func testChecksAgainBeforeGivingUp() async throws {
        let directory = directory()
        await fleet.set { $0.down = ["Mac"] }
        _ = await directory.best(of: [mac])
        await fleet.set { $0.down = [] }
        let session = session([mac], streaming: false, directory: directory)
        await speak(into: session)
        let response = try await session.finish()
        XCTAssertEqual(response.nodeName, "Mac")
    }

    func testSaysWhenNoNodeAnswers() async {
        await fleet.set { $0.down = ["Mac", "Homelab"] }
        let session = session([mac, homelab])
        await session.open()
        await speak(into: session)
        do {
            _ = try await session.finish()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "None of your nodes answered. Check Tailscale.")
        }
    }

    // MARK: This iPhone

    func testAComputerTakesOverUntilThePhoneHasItsModel() async throws {
        await fleet.set { $0.phoneNeedsDownload = true }
        let session = session([phone, mac])
        await session.open()
        await speak(into: session)
        let response = try await session.finish()
        XCTAssertEqual(response.nodeName, "Mac")
    }

    func testThePhoneTakesOverWhenNoComputerAnswers() async throws {
        await fleet.set { $0.down = ["Mac"] }
        let session = session([mac, phone])
        await session.open()
        await speak(into: session)
        let response = try await session.finish()
        XCTAssertEqual(response.nodeName, "This iPhone")
    }

    func testAComputerGetsTheAudioWhenThePhoneFailsButStillSaysItIsReady() async throws {
        await fleet.set { $0.failsOnFinish = ["This iPhone"] }
        let session = session([phone, mac])
        await session.open()
        await speak(into: session)
        let response = try await session.finish()
        let uploads = await fleet.uploads
        let received = await fleet.received["Mac"]
        XCTAssertEqual(response.nodeName, "Mac")
        XCTAssertEqual(uploads, ["Mac"])
        XCTAssertEqual(received, speech)
    }

    func testThePhoneTriesAgainWhenItIsTheOnlyNode() async throws {
        await fleet.set { $0.failsOnFinish = ["This iPhone"] }
        let session = session([phone])
        await session.open()
        await speak(into: session)
        let response = try await session.finish()
        XCTAssertEqual(response.nodeName, "This iPhone")
    }

    func testAsksForTheModelWhenThePhoneIsTheOnlyNode() async {
        await fleet.set { $0.phoneNeedsDownload = true }
        let session = session([phone])
        await session.open()
        await speak(into: session)
        do {
            _ = try await session.finish()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This iPhone isn't ready. Open Kylian to set it up.")
        }
    }

    // MARK: Saved nodes

    @MainActor
    func testAddsThePhoneToAListSavedBeforeItCouldTranscribe() throws {
        let suite = "KylianTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("""
        [{"id":"7B6F8F5E-3C1D-4D55-9C1B-2D6E0B6E3A11","name":"Homelab",
          "address":"https://homelab.example.ts.net","token":"secret","isEnabled":true}]
        """.utf8), forKey: "pf.nodes")

        let nodes = SharedStore.loadNodes(from: defaults, defaultAddress: nil, deviceCanTranscribe: true)
        XCTAssertEqual(nodes.map(\.displayName), ["This iPhone", "Homelab"])
        XCTAssertEqual(nodes.map(\.isUsable), [true, true])
        XCTAssertEqual(nodes.last?.token, "secret")

        let older = SharedStore.loadNodes(from: defaults, defaultAddress: nil, deviceCanTranscribe: false)
        XCTAssertEqual(older.map(\.displayName), ["Homelab"])

        // Where the user puts it, and whether it is on, has to survive.
        var moved = Array(nodes.reversed())
        moved[1].isEnabled = false
        moved[1].model = .parakeet
        defaults.set(try JSONEncoder().encode(moved), forKey: "pf.nodes")
        let saved = SharedStore.loadNodes(from: defaults, defaultAddress: nil, deviceCanTranscribe: true)
        XCTAssertEqual(saved, moved)
    }

    @MainActor
    func testMovesTheOldSingleAddressIntoTheList() throws {
        let suite = "KylianTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SharedStore.loadNodes(from: defaults, defaultAddress: nil, deviceCanTranscribe: false), [])

        defaults.set("https://homelab.example.ts.net:8449", forKey: "pf.serverURL")
        defaults.set("secret", forKey: "pf.apiToken")
        let nodes = SharedStore.loadNodes(from: defaults, defaultAddress: nil, deviceCanTranscribe: false)
        XCTAssertEqual(nodes.map(\.address), ["https://homelab.example.ts.net:8449"])
        XCTAssertEqual(nodes.map(\.token), ["secret"])
        XCTAssertEqual(nodes.first?.displayName, "homelab")
    }

    func testRejectsAddressesThatAreNotWebAddresses() {
        for address in ["", "homelab", "ftp://homelab", "https://"] {
            XCTAssertNil(TranscriptionNode(address: address).baseURL, address)
        }
    }
}
