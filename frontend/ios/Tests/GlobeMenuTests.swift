import XCTest
@testable import Kylian

final class GlobeMenuTests: XCTestCase {
    func testCountsTheKeyboardsBelowEmoji() {
        XCTAssertEqual(GlobeMenu.distanceToEmoji(in: ["en-CA", "emoji", "fr-FR", "de-DE", "en-US"]), 191)
        XCTAssertEqual(GlobeMenu.distanceToEmoji(in: ["en-US", "en-CA", "emoji"]), 41)
        XCTAssertEqual(GlobeMenu.distanceToEmoji(in: ["emoji", "dictation", "en-US"]), 91)
    }

    func testGivesUpWhenItCannotTell() {
        XCTAssertNil(GlobeMenu.distanceToEmoji(in: ["en-CA", "en-US"]))
        XCTAssertNil(GlobeMenu.distanceToEmoji(in: ["emoji"] + Array(repeating: "en-US", count: 8)))
    }
}
