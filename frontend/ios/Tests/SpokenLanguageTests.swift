import XCTest
@testable import Kylian

final class SpokenLanguageTests: XCTestCase {
    private func health(_ model: String, languages: [String]? = nil) -> HealthResponse {
        HealthResponse(
            status: "ok", ready: true, model: model, sampleRate: 16_000, device: "test",
            authRequired: false, uptimeSeconds: 1, languages: languages
        )
    }

    func testKnowsWhichModelsOnlyKnowEnglish() {
        let spoken = ["en-CA", "pt-BR"]
        for model in ["parakeet-small", "models/ggml-base.en.bin", "base.en", "parakeet-tdt-0.6b-v2"] {
            XCTAssertEqual(health(model).missing(of: spoken), ["pt-BR"], model)
        }
        for model in ["parakeet-standard", "parakeet-tdt-0.6b-v3", "models/ggml-large-v3.bin", "unknown"] {
            XCTAssertEqual(health(model).missing(of: spoken), [], model)
        }
        XCTAssertEqual(health("parakeet-standard").missing(of: ["ja-JP"]), ["ja-JP"])
        XCTAssertEqual(health("Apple", languages: ["en_CA"]).missing(of: spoken), ["pt-BR"])
        XCTAssertEqual(health("Apple", languages: ["en_US", "pt_PT"]).missing(of: spoken), [])
    }

    /// "Um" is a filler in English and a word in Portuguese.
    func testTellsEnglishFromMixedSentences() {
        let both = ["en-CA", "pt-BR"]
        XCTAssertTrue(SpokenLanguages.isEnglish("Um, I think so, uh, yeah.", spoken: both))
        XCTAssertFalse(SpokenLanguages.isEnglish("I need um favor from you.", spoken: both))
        XCTAssertFalse(SpokenLanguages.isEnglish("Eu quero um café.", spoken: both))
        XCTAssertTrue(SpokenLanguages.isEnglish("ok", spoken: ["en-US"]))
        XCTAssertFalse(SpokenLanguages.isEnglish("ok", spoken: ["pt-BR"]))
        XCTAssertTrue(SpokenLanguages.isEnglish("ok", spoken: []))
    }

    /// Computers clean up as if everything was English.
    func testPutsBackWordsThatAComputerTookOut() {
        let response = TranscriptionResponse(
            text: "Eu quero café.", rawText: "Eu quero um café.", durationSeconds: 1,
            inferenceMs: 1, totalMs: 1, model: "parakeet-standard", mode: "formal"
        )
        let options = DictationOptions(mode: .formal, dictionary: [], context: nil, smartSpacing: true)
        var node = TranscriptionNode(name: "Homelab", address: "https://homelab.example.ts.net")
        node.languages = ["en-CA", "pt-BR"]
        XCTAssertEqual(response.from(node, options: options).text, "Eu quero um café.")
        node.languages = ["en-CA"]
        XCTAssertEqual(response.from(node, options: options).text, "Eu quero café.")
    }

    @MainActor
    func testStartsWithTheLanguagesOfThePhone() throws {
        let suite = "KylianTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let phone = ["en-CA", "pt-BR"]
        XCTAssertEqual(SharedStore.loadLanguages(from: defaults, ofPhone: phone), phone)

        // The one language that older versions let the user choose.
        defaults.set(Data("""
        [{"id":"00000000-0000-0000-0000-000000000002","kind":"thisDevice","name":"","address":"",
          "token":"","isEnabled":true,"language":"pt_PT"}]
        """.utf8), forKey: "pf.nodes")
        XCTAssertEqual(SharedStore.loadLanguages(from: defaults, ofPhone: phone), ["pt_PT", "en-CA"])

        defaults.set(["fr-CA"], forKey: "pf.languages")
        XCTAssertEqual(SharedStore.loadLanguages(from: defaults, ofPhone: phone), ["fr-CA"])
    }

    func testOneEntryPerLanguage() {
        XCTAssertEqual(SpokenLanguages.unique(["en-CA", "pt-BR", "en-US", "pt_PT", "fr"]), ["en-CA", "pt-BR", "fr"])
    }
}
