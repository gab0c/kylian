import XCTest
@testable import Kylian

@MainActor
final class DictationFixTests: XCTestCase {
    private struct Words: Speller {
        static let known = Set("""
            i told her that a the store closes we need to call about their there will be ready can you check why isn't \
            it on my phone send link now tomorrow whisper flow is fast ask run cube control cluster eu vou comprar \
            pão pan hoje leg meet at five house great idea and then let's go with new plan killing time
            """.split(separator: " ").map(String.init))
        func knows(_ word: String) -> Bool { Self.known.contains(word) }
        func suggestions(for word: String) -> [String] { [] }
    }

    private func fixes(_ dictated: String, before: String = "", now: String) -> [DictationFix] {
        DictationFixFinder(speller: Words()).find(dictated: dictated, before: before, now: now)
    }

    private func fix(_ dictated: String, before: String = "", now: String) -> DictationFix? {
        let found = fixes(dictated, before: before, now: now)
        XCTAssertLessThan(found.count, 2)
        return found.first
    }

    func testLearnsAMisheardName() {
        XCTAssertEqual(
            fix("Can you check why Killian isn't on my phone?", now: "Can you check why Kylian isn't on my phone?"),
            DictationFix(heard: "killian", meant: "Kylian", replaces: true)
        )
    }

    func testLearnsSeveralWordsHeardAsOneAndTheOtherWayAround() {
        XCTAssertEqual(
            fix("Whisperflow is fast.", now: "Wispr Flow is fast."),
            DictationFix(heard: "whisperflow", meant: "Wispr Flow", replaces: true)
        )
        XCTAssertEqual(
            fix("Ask her to run cube control now", now: "Ask her to run kubectl now"),
            DictationFix(heard: "cube control", meant: "kubectl", replaces: true)
        )
    }

    func testLearnsTheLastWordEvenWhenTheUserTypedOn() {
        XCTAssertEqual(
            fix("Send it to Killian", now: "Send it to Kylian tomorrow and then call"),
            DictationFix(heard: "killian", meant: "Kylian", replaces: true)
        )
    }

    func testFindsTheDictationInALongerText() {
        XCTAssertEqual(
            fix("we need to call Jo\u{e3}ozinho", before: "I told her that", now: "I told her that we need to call Joazinho. Great idea"),
            DictationFix(heard: "joãozinho", meant: "Joazinho", replaces: true)
        )
        // iOS left out the start of the text.
        XCTAssertEqual(
            fix("I told her that we need to call Killian about the store", now: "to call Kylian about the store"),
            DictationFix(heard: "killian", meant: "Kylian", replaces: true)
        )
    }

    func testLearnsTheCapitalsOfAName() {
        XCTAssertEqual(
            fix("ask tailscale about it", now: "ask Tailscale about it"),
            DictationFix(heard: "tailscale", meant: "Tailscale", replaces: true)
        )
        XCTAssertNil(fix("it will be ready", now: "it Will be ready"))
    }

    /// "Killing" has to keep working, but it helps to know that there is a Kylian.
    func testNeverReplacesAnOrdinaryWord() {
        XCTAssertEqual(
            fix("Send it to killing tomorrow", now: "Send it to Kyling tomorrow"),
            DictationFix(heard: "killing", meant: "Kyling", replaces: false)
        )
        XCTAssertEqual(DictationFix(heard: "killing", meant: "Kyling", replaces: false).spoken, "Kyling")
        XCTAssertNil(fix("their house", now: "there house"))
        XCTAssertNil(fix("Eu vou comprar pan hoje", now: "Eu vou comprar pão hoje"))
    }

    func testIgnoresAChangeOfMind() {
        for (dictated, now) in [
            ("Let's meet at five", "Let's meet at Marcello's"),
            ("Let's meet at five", "Let's meet at 5:30"),
            ("Send the link now", "Send the link"),
            ("Send the link", "Send the new link now"),
            ("Send the link now", "Send the link now"),
            ("Send the link now", "Xqwzk vbnm"),
            ("Send the link now", ""),
            ("Can you check why Killian isn't on my phone", "Great idea, let's go with the new plan"),
        ] {
            XCTAssertNil(fix(dictated, now: now), now)
        }
    }

    func testAnUnfinishedWordIsNotLikeEnough() {
        XCTAssertNil(fix("Send it to Killian", now: "Send it to Kyl"))
    }

    func testFindsEveryFixInTheOrderOfTheText() {
        XCTAssertEqual(
            fixes(
                "Killian will be there and then ask joaozino about whisperflow",
                now: "Kylian will be there and then ask Joãozinho about Wispr Flow"
            ),
            [
                DictationFix(heard: "killian", meant: "Kylian", replaces: true),
                DictationFix(heard: "joaozino", meant: "Joãozinho", replaces: true),
                DictationFix(heard: "whisperflow", meant: "Wispr Flow", replaces: true),
            ]
        )
    }

    func testFindsAFixNextToAChangeOfMind() {
        XCTAssertEqual(
            fixes("Send Killian the link now", now: "Send Kylian the plan now"),
            [DictationFix(heard: "killian", meant: "Kylian", replaces: true)]
        )
    }

    func testKeepsNeighborsApartUnlessTheyBelongTogether() {
        XCTAssertEqual(
            fixes("ask Killian joaozino about it", now: "ask Kylian Joãozinho about it"),
            [
                DictationFix(heard: "killian", meant: "Kylian", replaces: true),
                DictationFix(heard: "joaozino", meant: "Joãozinho", replaces: true),
            ]
        )
        XCTAssertEqual(
            fixes("ask Killian tailskale server", now: "ask Kylian Tailscale server"),
            [
                DictationFix(heard: "killian", meant: "Kylian", replaces: true),
                DictationFix(heard: "tailskale", meant: "Tailscale", replaces: true),
            ]
        )
        // "Whisper" has to keep working by itself.
        XCTAssertEqual(
            fixes("whisper flow is fast", now: "Wispr Flow is fast"),
            [DictationFix(heard: "whisper flow", meant: "Wispr Flow", replaces: true)]
        )
    }

    func testTheSameWordTwiceIsOneFix() {
        XCTAssertEqual(
            fixes("Killian will call Killian now", now: "Kylian will call Kylian now"),
            [DictationFix(heard: "killian", meant: "Kylian", replaces: true)]
        )
    }

    // MARK: - Asking

    private let kylian = DictationFix(heard: "killian", meant: "Kylian", replaces: true)
    private let joao = DictationFix(heard: "joaozino", meant: "Joãozinho", replaces: true)

    func testAsksAboutOneAfterTheOther() {
        var queue = DictationFixQueue()
        XCTAssertTrue(queue.add([joao]))
        // A second fix, earlier in the text, waits for its turn.
        XCTAssertTrue(queue.add([kylian, joao]))
        XCTAssertEqual(queue.current, joao)
        XCTAssertEqual(queue.next(), joao)
        XCTAssertEqual(queue.current, kylian)
        // Both are still in the text, but one has been answered.
        XCTAssertFalse(queue.add([kylian, joao]))
        XCTAssertEqual(queue.next(), kylian)
        XCTAssertFalse(queue.add([kylian, joao]))
        XCTAssertNil(queue.current)
        XCTAssertNil(queue.next())
    }

    func testAsksAboutTheLastSpellingOfAWord() {
        var queue = DictationFixQueue()
        _ = queue.add([DictationFix(heard: "killian", meant: "Kylan", replaces: true), joao])
        _ = queue.add([kylian, joao])
        XCTAssertEqual(queue.waiting, [kylian, joao])
    }

    func testStopsAskingWhenIgnoredUntilTheNextDictation() {
        var queue = DictationFixQueue()
        _ = queue.add([kylian, joao])
        queue.ignoreAll()
        XCTAssertNil(queue.current)
        XCTAssertFalse(queue.add([kylian, joao]))
        queue.startOver()
        XCTAssertTrue(queue.add([kylian]))
    }

    func testStaysQuickForLongText() {
        let long = Array(repeating: "we need to call about the store", count: 300).joined(separator: " ")
        let started = ContinuousClock.now
        XCTAssertNil(fix(long, now: long))
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(500))
    }
}
