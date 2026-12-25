import XCTest
@testable import Kylian

private let mac = TranscriptionNode(name: "Mac", address: "https://mac.example.ts.net")
private let homelab = TranscriptionNode(name: "Homelab", address: "https://homelab.example.ts.net")

private struct Writers: ComposeTransport {
    var ready: Set<String>
    var broken: Set<String> = []
    var reason = "no model"

    func composeStatus(of node: TranscriptionNode) async -> ComposeStatus {
        ready.contains(node.displayName) ? .ready : .unavailable(reason)
    }

    func compose(_ request: String, on node: TranscriptionNode) async throws -> String {
        if broken.contains(node.displayName) { throw ParakeetError.serverUnreachable("off") }
        return " \(request)!\n"
    }
}

final class ComposerTests: XCTestCase {
    private func compose(_ writers: Writers, _ nodes: [TranscriptionNode]) async throws -> Composition {
        let composer = Composer(transport: writers)
        return try await composer.compose("hi", using: composer.check(nodes))
    }

    func testUsesTheFirstNodeThatCanWrite() async throws {
        let nodes = [TranscriptionNode.thisDevice, mac, homelab]
        let phone = try await compose(Writers(ready: ["This iPhone", "Mac"]), nodes)
        XCTAssertEqual(phone, Composition(text: "hi!", nodeName: "This iPhone"))
        let next = try await compose(Writers(ready: ["Homelab"]), nodes)
        XCTAssertEqual(next.nodeName, "Homelab")
    }

    func testMovesOnWhenOneFails() async throws {
        let result = try await compose(Writers(ready: ["Mac", "Homelab"], broken: ["Mac"]), [mac, homelab])
        XCTAssertEqual(result.nodeName, "Homelab")
    }

    func testThePhoneWritesWhenNothingInTheListCan() async throws {
        let result = try await compose(Writers(ready: ["This iPhone"]), [mac, homelab])
        XCTAssertEqual(result.nodeName, "This iPhone")
        let computer = try await compose(Writers(ready: ["This iPhone", "Homelab"]), [mac, homelab])
        XCTAssertEqual(computer.nodeName, "Homelab")
    }

    func testNamesTheLanguageUnlessItIsEnglishOrAnotherIsWanted() {
        let request = "escreve uma mensagem pro meu chefe dizendo que vou chegar atrasado"
        XCTAssertEqual(OnDeviceWriter.namingLanguage(request), request + "\n\n(Write everything in Portuguese.)")
        for asIs in ["write to my boss that I'll be late", "traduz pra inglês eu chego na estação às seis da tarde"] {
            XCTAssertEqual(OnDeviceWriter.namingLanguage(asIs), asIs)
        }
        XCTAssertTrue(OnDeviceWriter.namingLanguage("diz pro João que o português dele tá ótimo").hasSuffix("Portuguese.)"))
    }

    func testSaysWhyNothingCanWrite() async {
        do {
            _ = try await compose(Writers(ready: [], reason: "Turn it on"), [mac, .thisDevice])
            XCTFail()
        } catch {
            XCTAssertEqual(error as? ComposeError, .unavailable("Turn it on"))
        }
        do {
            _ = try await compose(Writers(ready: ["Mac"], broken: ["Mac"]), [mac])
            XCTFail()
        } catch {
            XCTAssertEqual(error as? ComposeError, .failed)
        }
    }

    func testRemovesBlanksTheModelLeft() {
        let letter = "Dear [Landlord's Name],\n\nThe heater is broken.\n\nSincerely,\n[Your Name]\n[Your Contact Information]"
        XCTAssertEqual(
            OnDeviceWriter.withoutBlanks(letter, request: "write a letter"),
            "Dear,\n\nThe heater is broken.\n\nSincerely,"
        )
        XCTAssertEqual(OnDeviceWriter.withoutBlanks("- [ ] milk", request: "a list with [ ] boxes"), "- [ ] milk")
    }

    func testReadsWhetherANodeCanWrite() throws {
        func health(_ extra: String) throws -> HealthResponse {
            try JSONDecoder().decode(HealthResponse.self, from: Data("""
            {"status":"ok","ready":true,"model":"m","sample_rate":16000,"device":"linux","auth_required":false,
             "uptime_seconds":1\(extra)}
            """.utf8))
        }
        XCTAssertTrue(try health(#","components":{"ollama":"ready","model":"ready"}"#).canCompose)
        XCTAssertFalse(try health(#","components":{"ollama":"disabled"}"#).canCompose)
        XCTAssertFalse(try health("").canCompose)
    }

    func testHistoryFromOlderVersionsStillLoads() throws {
        let old = Data("""
        [{"id":"00000000-0000-0000-0000-000000000009","text":"a","rawText":"a","createdAt":0,"durationSeconds":1,
          "inferenceMs":1,"mode":"formal","source":"Keyboard"}]
        """.utf8)
        XCTAssertNil(try JSONDecoder().decode([DictationRecord].self, from: old)[0].isComposed)
    }
}

final class SpeechSpectrumTests: XCTestCase {
    private func tone(_ frequency: Double, amplitude: Double) -> Data {
        let samples = (0..<683).map { Int16(amplitude * 32_000 * sin(2 * .pi * frequency * Double($0) / 16_000)) }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func testASoundMovesItsOwnBars() throws {
        var spectrum = SpeechSpectrum()
        var bands: [Float] = []
        for _ in 0..<10 { bands = spectrum.add(tone(200, amplitude: 0.3)) }
        let low = try XCTUnwrap(bands.firstIndex(of: bands.max()!))
        XCTAssertLessThan(low, 5)
        XCTAssertGreaterThan(bands[low], 0.8)
        XCTAssertLessThan(bands[14], 0.3)
        for _ in 0..<10 { bands = spectrum.add(tone(3_000, amplitude: 0.3)) }
        XCTAssertGreaterThan(try XCTUnwrap(bands.firstIndex(of: bands.max()!)), 11)
    }

    func testSilenceSettlesAndAQuietVoiceStillShows() {
        var spectrum = SpeechSpectrum()
        var bands: [Float] = []
        for _ in 0..<40 { bands = spectrum.add(Data(count: 1_366)) }
        XCTAssertLessThan(bands.max()!, 0.05)
        for _ in 0..<10 { bands = spectrum.add(tone(300, amplitude: 0.02)) }
        XCTAssertGreaterThan(bands.max()!, 0.6)
    }
}
