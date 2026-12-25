import XCTest

@MainActor
private final class Field: TypingTarget {
    var before = ""
    var after = ""
    var typingTraits = TypingTraits()
    var textBeforeCursor: String { before }
    var textAfterCursor: String { after }
    func insertText(_ text: String) { before += text }
    func deleteBackward() { if !before.isEmpty { before.removeLast() } }
}

@MainActor
private struct Words: Speller {
    var known: Set<String> = ["the", "hello", "world", "well"]
    var fixes = ["teh": ["the"], "helo": ["hello"], "wrold": ["world"]]
    func knows(_ word: String) -> Bool { known.contains(word.lowercased()) }
    func suggestions(for word: String) -> [String] { fixes[word.lowercased()] ?? [] }
}

@MainActor
final class TypistTests: XCTestCase {
    private let field = Field()
    private let typist = Typist()

    override func setUp() async throws {
        typist.target = field
        typist.corrector = WordCorrector(speller: Words())
        typist.startOver()
    }

    /// Types each character with the key that has it. Spaces come slowly.
    private var clock: TimeInterval = 100
    private func press(_ text: String) {
        for character in text {
            clock += 5
            character == " " ? typist.space(at: clock) : typist.type(String(character))
        }
    }

    func testSentencesStartWithACapital() {
        press("hello world. well")
        XCTAssertEqual(field.before, "Hello world. Well")
        typist.newline()
        press("the")
        XCTAssertEqual(field.before, "Hello world. Well\nThe")
    }

    func testTheFieldDecidesAboutCapitals() {
        field.typingTraits.capitalization = .none
        typist.startOver()
        press("hello")
        XCTAssertEqual(field.before, "hello")
        field.before = ""
        field.typingTraits.capitalization = .words
        typist.startOver()
        press("hello world")
        XCTAssertEqual(field.before, "Hello World")
    }

    func testShiftOnceTwiceAndHeld() {
        press("a")
        typist.shiftDown(at: 1)
        typist.shiftUp()
        press("bc")
        XCTAssertEqual(field.before, "ABc")

        typist.shiftDown(at: 10)
        typist.shiftUp()
        typist.shiftDown(at: 10.2)
        typist.shiftUp()
        XCTAssertEqual(typist.shift, .locked)
        press("de")
        typist.shiftDown(at: 20)
        typist.shiftUp()
        press("f")
        XCTAssertEqual(field.before, "ABcDEf")

        typist.shiftDown(at: 30)
        press("gh")
        typist.shiftUp()
        press("i")
        XCTAssertEqual(field.before, "ABcDEfGHi")
    }

    func testTwoQuickSpacesMakeAFullStop() {
        press("hello")
        typist.space(at: 1)
        typist.space(at: 1.3)
        XCTAssertEqual(field.before, "Hello. ")
        XCTAssertEqual(typist.shift, .on)
        typist.space(at: 1.5)
        XCTAssertEqual(field.before, "Hello.  ")

        field.before = "Hello"
        typist.space(at: 10)
        typist.space(at: 13)
        XCTAssertEqual(field.before, "Hello  ")
    }

    func testCorrectsAndTakesItBack() {
        press("hello teh ")
        XCTAssertEqual(field.before, "Hello the ")
        var rejected: String?
        typist.onRejectedCorrection = { rejected = $0 }
        typist.delete()
        XCTAssertEqual(field.before, "Hello teh ")
        XCTAssertEqual(rejected, "teh")
        // It has learned.
        press("teh ")
        XCTAssertEqual(field.before, "Hello teh teh ")
        typist.delete()
        XCTAssertEqual(field.before, "Hello teh teh")
    }

    func testCorrectsBeforePunctuationAndReturn() {
        press("helo,")
        XCTAssertEqual(field.before, "Hello,")
        press(" wrold")
        typist.newline()
        XCTAssertEqual(field.before, "Hello, world\n")
    }

    func testLeavesTextAloneWhereCorrectingIsWrong() {
        field.typingTraits.corrects = false
        press("teh ")
        XCTAssertEqual(field.before, "Teh ")

        field.typingTraits.corrects = true
        for prefix in ["me@", "site/", "#", "a_", "x."] {
            field.before = prefix
            press("teh ")
            XCTAssertEqual(field.before, prefix + "teh ")
        }
        field.before = "a "
        field.after = "n"
        press("teh ")
        XCTAssertEqual(field.before, "a teh ")
    }

    func testNumbersGoBackToLetters() {
        press("hello")
        typist.show(.numbers)
        typist.space(at: 1)
        XCTAssertEqual(typist.page, .numbers, "a space alone doesn't switch")
        press("42 ")
        XCTAssertEqual(typist.page, .letters)
        typist.show(.numbers)
        press("'")
        XCTAssertEqual(typist.page, .letters)
    }

    func testCurlyQuotesAndDashes() {
        field.typingTraits.capitalization = .none
        typist.show(.numbers)
        press("\"")
        typist.show(.letters)
        press("it")
        typist.show(.numbers)
        press("'")
        press("s")
        typist.show(.numbers)
        press("\"")
        XCTAssertEqual(field.before, "“it’s”")
        press("--")
        XCTAssertEqual(field.before, "“it’s”—")

        field.before = ""
        field.typingTraits.smartQuotes = false
        field.typingTraits.smartDashes = false
        press("\"--")
        XCTAssertEqual(field.before, "\"--")
    }

    func testHeldDeleteTakesWholeWords() {
        field.before = "one two  three"
        typist.deleteWord()
        XCTAssertEqual(field.before, "one two  ")
        typist.deleteWord()
        XCTAssertEqual(field.before, "one ")
        typist.deleteWord()
        typist.deleteWord()
        XCTAssertEqual(field.before, "")
    }

    func testDomainsKeepTheirCase() {
        typist.type(".com")
        XCTAssertEqual(field.before, ".com")
    }
}

/// Uses the real dictionaries of iOS.
@MainActor
final class WordCorrectorTests: XCTestCase {
    private var corrector = WordCorrector(speller: SystemSpeller(preferred: ["en-CA"]))

    private func assertCorrects(_ pairs: [String: String], line: UInt = #line) {
        for (typed, meant) in pairs.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(corrector.correction(for: typed, startsSentence: false), meant, typed, line: line)
        }
    }

    func testFixesSlipsOfTheFinger() {
        assertCorrects([
            "teh": "the", "adn": "and", "hte": "the", "becuase": "because", "recieve": "receive",
            "definately": "definitely", "tomorow": "tomorrow", "wierd": "weird", "freind": "friend",
            "thnaks": "thanks", "helllo": "hello", "peopel": "people", "seperate": "separate",
            "wrok": "work", "thier": "their", "agian": "again", "tonigth": "tonight", "whihc": "which",
            "i": "I", "im": "I'm", "dont": "don't", "youre": "you're", "alot": "a lot",
        ])
    }

    func testLeavesRealWordsNamesAndShorthandAlone() {
        let fine = [
            "hello", "well", "were", "colour", "color", "its", "ill", "id", "wed", "lol", "ok", "pm",
            "Pedro", "Kylian", "McGill", "iPhone", "NASA", "xkcd", "qwrtp",
        ]
        for word in fine {
            XCTAssertNil(corrector.correction(for: word, startsSentence: false), word)
        }
    }

    func testKeepsTheCapitalAtTheStart() {
        XCTAssertEqual(corrector.correction(for: "Teh", startsSentence: true), "The")
        XCTAssertNil(corrector.correction(for: "Teh", startsSentence: false))
    }

    func testReplacementsAndKnownWordsComeFirst() {
        corrector.replacements = ["omw": "On my way!"]
        corrector.knownWords = ["teh"]
        XCTAssertEqual(corrector.correction(for: "omw", startsSentence: false), "On my way!")
        XCTAssertNil(corrector.correction(for: "teh", startsSentence: false))
    }

    func testAcceptsEveryLanguageOfThePhone() {
        let both = WordCorrector(speller: SystemSpeller(preferred: ["en-CA", "pt-BR"]))
        for word in ["obrigado", "amanhã", "você", "tomorrow"] {
            XCTAssertNil(both.correction(for: word, startsSentence: false), word)
        }
    }
}

final class EmojiTests: XCTestCase {
    private let catalog = EmojiCatalog(
        list: try! String(contentsOf: Bundle(for: EmojiTests.self).url(forResource: "emoji", withExtension: "txt")!, encoding: .utf8)
    )

    func testHasEveryGroupAndNoMissingPictures() {
        XCTAssertEqual(catalog.sections.map(\.category), EmojiCatalog.Category.allCases.filter { $0 != .recent })
        let all = catalog.sections.flatMap(\.emoji)
        XCTAssertGreaterThan(all.count, 1_800)
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertTrue(EmojiCatalog.isDrawable("👩‍🚀"))
        XCTAssertFalse(EmojiCatalog.isDrawable("\u{1FFFD}"), "nobody has a picture for this one")
        XCTAssertFalse(EmojiCatalog.isDrawable("🚀\u{200D}👋"), "two pictures side by side")
    }

    func testSkinTones() {
        let tone: Unicode.Scalar = "\u{1F3FD}"
        XCTAssertEqual(Emoji(text: "👋", hasSkinTones: true).withTone(tone), "👋🏽")
        XCTAssertEqual(Emoji(text: "✌️", hasSkinTones: true).withTone(tone), "✌🏽")
        XCTAssertEqual(Emoji(text: "🕵️‍♀️", hasSkinTones: true).withTone(tone), "🕵🏽‍♀️")
        XCTAssertEqual(Emoji(text: "😀", hasSkinTones: false).withTone(tone), "😀")
        for emoji in catalog.sections.flatMap(\.emoji) where emoji.hasSkinTones {
            XCTAssertTrue(EmojiCatalog.isDrawable(emoji.withTone(tone)), emoji.text)
        }
    }

    func testHasRecentsFromTheStart() {
        var history = EmojiHistory()
        XCTAssertEqual(history.frequent.first, "😂")
        let all = Set(catalog.sections.flatMap(\.emoji).map(\.text))
        XCTAssertEqual(history.frequent.filter { !all.contains($0) }, [])
        history.use("👍🏽")
        XCTAssertEqual(history.frequent.first, "👍🏽")
        XCTAssertFalse(history.frequent.contains("👍"))
        XCTAssertEqual(Set(history.frequent).count, history.frequent.count)
    }

    func testRemembersWhatIsUsed() {
        var history = EmojiHistory()
        ["😀", "🎉", "🎉", "👋🏽"].forEach { history.use($0) }
        XCTAssertEqual(history.frequent.first, "🎉")
        history.use("👋🏽", of: Emoji(text: "👋", hasSkinTones: true))
        XCTAssertEqual(history.tones["👋"], "👋🏽")
        (0..<200).forEach { history.use("\($0)") }
        XCTAssertLessThanOrEqual(history.scores.count, EmojiHistory.limit * 2)
        XCTAssertEqual(history.frequent.count, EmojiHistory.limit)
    }
}
