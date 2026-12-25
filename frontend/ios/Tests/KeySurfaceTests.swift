import XCTest

private final class Finger: UITouch {
    private let surface: UIView
    private let landed: TimeInterval
    var point: CGPoint

    init(on surface: UIView, at point: CGPoint, landed: TimeInterval) {
        self.surface = surface
        self.point = point
        self.landed = landed
        super.init()
    }

    override func location(in view: UIView?) -> CGPoint { point }
    override var timestamp: TimeInterval { landed }
}

@MainActor
final class KeySurfaceTests: XCTestCase {
    private let surface = KeySurfaceView(frame: CGRect(x: 0, y: 0, width: 402, height: 209))
    private var typed = ""
    private var landings: TimeInterval = 0

    override func setUp() async throws {
        surface.actions = KeySurfaceView.Actions(
            character: { self.typed += $0 },
            space: { self.typed += "_" },
            newline: { self.typed += "/" },
            delete: { self.typed += "<" },
            deleteWord: { self.typed += "«" },
            shiftDown: { self.typed += "^" },
            shiftUp: { self.typed += "v" },
            page: { self.surface.state.page = $0 },
            emoji: { self.typed += "☺" },
            moveCursor: { self.typed += $0 > 0 ? ">" : "‹" }
        )
        surface.layoutIfNeeded()
    }

    private func center(_ key: Key) throws -> CGPoint {
        let layout = KeyLayout(page: surface.state.page, field: surface.state.field, width: 402)
        let frame = try XCTUnwrap(layout.keys.first { $0.key == key }).frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func press(_ key: Key) throws -> Finger {
        landings += 1
        let finger = Finger(on: surface, at: try center(key), landed: landings)
        surface.touchesBegan([finger], with: nil)
        return finger
    }

    private func slide(_ finger: Finger, to point: CGPoint) {
        finger.point = point
        surface.touchesMoved([finger], with: nil)
    }

    private func lift(_ fingers: Finger...) {
        fingers.forEach { surface.touchesEnded([$0], with: nil) }
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    func testOverlappingFingersKeepTheirOrder() throws {
        var down: [Finger] = []
        // Every finger lifts only after the next two have landed.
        for letter in "quickbrownfox" {
            down.append(try press(.character(String(letter))))
            if down.count > 2 { lift(down.removeFirst()) }
        }
        down.forEach { lift($0) }
        XCTAssertEqual(typed, "quickbrownfox")
    }

    func testSpaceTouchedBeforeALetterIsLifted() throws {
        let a = try press(.character("a")), space = try press(.space), b = try press(.character("b"))
        lift(space, a, b)
        XCTAssertEqual(typed, "a_b")
    }

    func testShiftHeldWhileTyping() throws {
        let shift = try press(.shift)
        lift(try press(.character("a")))
        lift(try press(.character("b")))
        lift(shift)
        XCTAssertEqual(typed, "^abv")
    }

    func testSlidingToTheKeyThatWasMeant() throws {
        let finger = try press(.character("g"))
        slide(finger, to: try center(.character("h")))
        lift(finger)
        XCTAssertEqual(typed, "h")
    }

    func testSlidingFromNumbersTypesOneAndGoesBack() throws {
        let finger = try press(.page(.numbers))
        XCTAssertEqual(surface.state.page, .numbers)
        slide(finger, to: try center(.character("5")))
        lift(finger)
        XCTAssertEqual(typed, "5")
        XCTAssertEqual(surface.state.page, .letters)

        lift(try press(.page(.numbers)))
        XCTAssertEqual(surface.state.page, .numbers)
    }

    func testHoldingALetterOffersAccents() throws {
        let finger = try press(.character("e"))
        wait(0.5)
        lift(finger)
        XCTAssertEqual(typed, "e")

        let second = try press(.character("e"))
        wait(0.5)
        slide(second, to: CGPoint(x: second.point.x + 38, y: second.point.y - 30))
        lift(second)
        // Keys on the right open towards the left.
        let third = try press(.character("o"))
        wait(0.5)
        slide(third, to: CGPoint(x: third.point.x - 76, y: third.point.y))
        lift(third)
        XCTAssertEqual(typed, "eéô")
    }

    func testHoldingSpaceMovesTheCursor() throws {
        let finger = try press(.space)
        wait(0.5)
        slide(finger, to: CGPoint(x: finger.point.x + 10, y: finger.point.y))
        slide(finger, to: CGPoint(x: finger.point.x - 10, y: finger.point.y))
        lift(finger)
        XCTAssertEqual(typed, ">‹", "no space is typed")
    }

    func testHoldingDeleteRepeats() throws {
        let finger = try press(.delete)
        wait(0.85)
        lift(finger)
        let count = typed.count
        XCTAssertGreaterThan(count, 3)
        wait(0.3)
        XCTAssertEqual(typed.count, count, "it stops with the finger")
    }

    func testChangingYourMindAboutReturn() throws {
        let finger = try press(.returnKey)
        slide(finger, to: try center(.character("t")))
        lift(finger)
        XCTAssertEqual(typed, "")
        lift(try press(.returnKey))
        lift(try press(.emoji))
        XCTAssertEqual(typed, "/☺")
    }

    func testAnInterruptedTouchTypesNothing() throws {
        surface.touchesCancelled([try press(.character("a"))], with: nil)
        XCTAssertEqual(typed, "")
    }
}
