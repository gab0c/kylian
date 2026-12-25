import XCTest
@testable import Kylian

final class TranscriptCleanupTests: XCTestCase {
    private struct Case: Decodable {
        var name: String
        var raw: String
        var style: String
        var dictionary: [Entry]
        var context: String?
        var smartSpacing: Bool
        var expected: String

        struct Entry: Decodable {
            var spoken: String
            var replacement: String
            var caseSensitive: Bool
        }
    }

    /// The node checks the same file in `backend/tests/cleanup.rs`.
    func testMatchesTheNode() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "cleanup", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let cases = try decoder.decode([Case].self, from: Data(contentsOf: url))

        var skippedStyles: Set<String> = []
        for item in cases {
            guard let mode = TranscriptionMode(rawValue: item.style) else {
                skippedStyles.insert(item.style)
                continue
            }
            let text = TranscriptCleanup.clean(item.raw, options: DictationOptions(
                mode: mode,
                dictionary: item.dictionary.map {
                    DictionaryEntry(spoken: $0.spoken, replacement: $0.replacement, caseSensitive: $0.caseSensitive)
                },
                context: item.context,
                smartSpacing: item.smartSpacing
            ))
            // Swift counts "é" and "e" with an added accent as equal, so compare the bytes.
            XCTAssertEqual(Array(text.utf8), Array(item.expected.utf8), "\(item.name): got \(text.debugDescription)")
        }
        XCTAssertEqual(skippedStyles, ["raw"], "The iPhone has every style except raw")
    }

    func testKeepsWordsThatOnlyLookLikeFillersInOtherLanguages() {
        func clean(_ text: String) -> String {
            TranscriptCleanup.clean(text, options: DictationOptions(
                mode: .formal, dictionary: [], context: nil, smartSpacing: true
            ), isEnglish: false)
        }
        XCTAssertEqual(clean("Eu tenho um carro."), "Eu tenho um carro.")
        XCTAssertEqual(clean("Wir treffen uns um acht."), "Wir treffen uns um acht.")
        XCTAssertEqual(clean("Nous nous sommes vus."), "Nous nous sommes vus.")
    }

    /// The node cuts the context before its cleanup, so the fixture can't cover this.
    func testOnlyTheLast1000CharactersOfContextCount() {
        func clean(spaces: Int) -> String {
            TranscriptCleanup.clean("Hello", options: DictationOptions(
                mode: .formal,
                dictionary: [],
                context: "word" + String(repeating: " ", count: spaces),
                smartSpacing: true
            ))
        }
        XCTAssertEqual(clean(spaces: 999), "hello")
        XCTAssertEqual(clean(spaces: 1_000), "Hello")
    }
}
