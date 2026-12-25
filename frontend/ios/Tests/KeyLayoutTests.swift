import XCTest

/// Compares the layout with Apple's keyboard, as measured on an iPhone 17 with iOS 27.
final class KeyLayoutTests: XCTestCase {
    private func frame(_ key: Key, in layout: KeyLayout) throws -> CGRect {
        try XCTUnwrap(layout.keys.first { $0.key == key }).frame
    }

    private func assert(_ key: Key, _ layout: KeyLayout, x: CGFloat, width: CGFloat, line: UInt = #line) throws {
        let frame = try frame(key, in: layout)
        XCTAssertEqual(frame.minX, x, accuracy: 0.5, line: line)
        XCTAssertEqual(frame.width, width, accuracy: 0.5, line: line)
        XCTAssertEqual(frame.height, 43, line: line)
    }

    func testLettersMatchApples() throws {
        let layout = KeyLayout(page: .letters, field: .text, width: 402)
        try assert(.character("q"), layout, x: 6.67, width: 33.33)
        try assert(.character("p"), layout, x: 362, width: 33.67)
        try assert(.character("a"), layout, x: 26.33, width: 33.33)
        try assert(.character("z"), layout, x: 65.67, width: 33.67)
        try assert(.shift, layout, x: 6.67, width: 45.33)
        try assert(.delete, layout, x: 350, width: 45.67)
        try assert(.page(.numbers), layout, x: 6.67, width: 43.33)
        try assert(.emoji, layout, x: 56, width: 43.33)
        try assert(.space, layout, x: 105.33, width: 191.33)
        try assert(.returnKey, layout, x: 302.67, width: 93)
        XCTAssertEqual(try frame(.space, in: layout).minY - frame(.shift, in: layout).minY, 54)
    }

    func testFieldsGetTheirOwnKeys() throws {
        let email = KeyLayout(page: .letters, field: .email, width: 402)
        try assert(.space, email, x: 105.33, width: 92.67)
        try assert(.character("@"), email, x: 204, width: 43.33)
        let url = KeyLayout(page: .letters, field: .url, width: 402)
        XCTAssertNil(url.keys.first { $0.key == .space })
        XCTAssertNotNil(url.keys.first { $0.key == .character(".com") })
        let decimal = KeyLayout(page: .letters, field: .decimalPad, width: 402, decimalSeparator: ",")
        XCTAssertEqual(decimal.keys.count, 12)
        XCTAssertNotNil(decimal.keys.first { $0.key == .character(",") })
        let globe = KeyLayout(page: .letters, field: .text, width: 375, showsGlobe: true)
        XCTAssertNotNil(globe.keys.first { $0.key == .globe })
        XCTAssertNil(globe.keys.first { $0.key == .emoji })
    }

    func testKeysNeverOverlapOrLeaveTheScreen() {
        for page in [KeyPage.letters, .numbers, .symbols] {
            for field in [KeyboardField.text, .email, .url, .webSearch, .social, .numberPad, .decimalPad] {
                for (width, metrics) in [(CGFloat(375), KeyLayout.Metrics.portrait), (440, .portrait), (724, .landscape)] {
                    let keys = KeyLayout(page: page, field: field, width: width, metrics: metrics, showsGlobe: true).keys
                    let bounds = CGRect(x: 0, y: 0, width: width, height: metrics.height + 1)
                    for (index, key) in keys.enumerated() {
                        XCTAssertTrue(bounds.contains(key.frame), "\(key.key) on \(page) for \(field)")
                        for other in keys[(index + 1)...] {
                            XCTAssertFalse(key.frame.intersects(other.frame), "\(key.key) and \(other.key)")
                        }
                    }
                }
            }
        }
    }

    func testEveryTouchFindsTheNearestKey() {
        let layout = KeyLayout(page: .letters, field: .text, width: 402)
        // Beside the A, between two keys, and above the top row.
        XCTAssertEqual(layout.key(at: CGPoint(x: 4, y: 80))?.key, .character("a"))
        XCTAssertEqual(layout.key(at: CGPoint(x: 41, y: 20))?.key, .character("q"))
        XCTAssertEqual(layout.key(at: CGPoint(x: 45, y: 20))?.key, .character("w"))
        XCTAssertEqual(layout.key(at: CGPoint(x: 200, y: 0))?.key, .character("t"))
    }
}
