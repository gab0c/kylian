import CoreGraphics
import Testing
@testable import Kylian

@Suite("Target screen context")
struct TargetScreenContextTests {
    private let left = DisplayGeometry(
        displayID: 11,
        frame: CGRect(x: 0, y: 0, width: 1_000, height: 800)
    )
    private let right = DisplayGeometry(
        displayID: 22,
        frame: CGRect(x: 1_000, y: 0, width: 1_200, height: 900)
    )

    @Test
    func choosesDisplayContainingMostOfTargetWindow() {
        let displayID = TargetDisplaySelector.selectDisplay(
            for: CGRect(x: 850, y: 100, width: 900, height: 600),
            from: [left, right]
        )

        #expect(displayID == right.displayID)
    }

    @Test
    func choosesNearestDisplayWhenWindowHasNoIntersection() {
        let displayID = TargetDisplaySelector.selectDisplay(
            for: CGRect(x: 2_300, y: 100, width: 200, height: 300),
            from: [left, right]
        )

        #expect(displayID == right.displayID)
    }

    @Test
    func equalPlacementUsesStableDisplayIDTieBreak() {
        let upper = DisplayGeometry(
            displayID: 41,
            frame: CGRect(x: 0, y: 0, width: 800, height: 800)
        )
        let lowerID = DisplayGeometry(
            displayID: 9,
            frame: CGRect(x: 800, y: 0, width: 800, height: 800)
        )

        let displayID = TargetDisplaySelector.selectDisplay(
            for: CGRect(x: 700, y: 100, width: 200, height: 300),
            from: [upper, lowerID]
        )

        #expect(displayID == lowerID.displayID)
    }

    @Test
    func noDisplaysReturnsNoSelection() {
        #expect(
            TargetDisplaySelector.selectDisplay(
                for: CGRect(x: 0, y: 0, width: 100, height: 100),
                from: []
            ) == nil
        )
    }

    @MainActor
    @Test
    func capturesDisplayForCapturedProcessWindow() {
        var requestedProcessIdentifier: pid_t?
        let context = TargetScreenContext(
            windowBoundsProvider: {
                requestedProcessIdentifier = $0
                return CGRect(x: 1_100, y: 100, width: 500, height: 500)
            },
            displaysProvider: { [left, right] }
        )

        context.captureTargetScreen(for: 321)

        #expect(requestedProcessIdentifier == 321)
        #expect(context.targetDisplayID == right.displayID)
    }

    @MainActor
    @Test
    func targetCaptureTracksTheReturnedTargetWithoutReplacingIt() {
        let expectedTarget = CapturedTextTarget(processIdentifier: 654)
        let base = TargetScreenTestCapture(target: expectedTarget)
        var requestedProcessIdentifier: pid_t?
        let context = TargetScreenContext(
            windowBoundsProvider: {
                requestedProcessIdentifier = $0
                return CGRect(x: 10, y: 10, width: 300, height: 300)
            },
            displaysProvider: { [left] }
        )
        let capture = ScreenTrackingTargetCapture(
            base: base,
            screenContext: context
        )

        let returnedTarget = capture.captureTarget()

        #expect(returnedTarget === expectedTarget)
        #expect(requestedProcessIdentifier == 654)
        #expect(context.targetDisplayID == left.displayID)
    }
}

@MainActor
private final class TargetScreenTestCapture: ActiveTargetCapturing {
    private let target: CapturedTextTarget

    init(target: CapturedTextTarget) {
        self.target = target
    }

    func captureTarget() -> CapturedTextTarget {
        target
    }
}
