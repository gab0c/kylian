import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation

struct DisplayGeometry: Equatable {
    let displayID: CGDirectDisplayID
    let frame: CGRect
}

enum TargetDisplaySelector {
    static func selectDisplay(
        for targetBounds: CGRect,
        from displays: [DisplayGeometry]
    ) -> CGDirectDisplayID? {
        guard !displays.isEmpty else {
            return nil
        }

        let targetCenter = CGPoint(
            x: targetBounds.midX,
            y: targetBounds.midY
        )

        return displays.min { lhs, rhs in
            let lhsIntersection = intersectionArea(targetBounds, lhs.frame)
            let rhsIntersection = intersectionArea(targetBounds, rhs.frame)
            if lhsIntersection != rhsIntersection {
                return lhsIntersection > rhsIntersection
            }

            let lhsDistance = squaredDistance(from: targetCenter, to: lhs.frame)
            let rhsDistance = squaredDistance(from: targetCenter, to: rhs.frame)
            if lhsDistance != rhsDistance {
                return lhsDistance < rhsDistance
            }

            return lhs.displayID < rhs.displayID
        }?.displayID
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else {
            return 0
        }
        return intersection.width * intersection.height
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let nearestX = min(max(point.x, rect.minX), rect.maxX)
        let nearestY = min(max(point.y, rect.minY), rect.maxY)
        let deltaX = point.x - nearestX
        let deltaY = point.y - nearestY
        return deltaX * deltaX + deltaY * deltaY
    }
}

@MainActor
final class TargetScreenContext {
    typealias WindowBoundsProvider = @MainActor (pid_t) -> CGRect?
    typealias DisplaysProvider = @MainActor () -> [DisplayGeometry]

    private(set) var targetDisplayID: CGDirectDisplayID?

    private let windowBoundsProvider: WindowBoundsProvider
    private let displaysProvider: DisplaysProvider

    init(
        windowBoundsProvider: @escaping WindowBoundsProvider = {
            TargetScreenContext.windowBounds(for: $0)
        },
        displaysProvider: @escaping DisplaysProvider = {
            TargetScreenContext.activeDisplays()
        }
    ) {
        self.windowBoundsProvider = windowBoundsProvider
        self.displaysProvider = displaysProvider
    }

    func captureTargetScreen(for processIdentifier: pid_t?) {
        guard let processIdentifier,
              let windowBounds = windowBoundsProvider(processIdentifier) else {
            targetDisplayID = nil
            return
        }

        targetDisplayID = TargetDisplaySelector.selectDisplay(
            for: windowBounds,
            from: displaysProvider()
        )
    }

    func resolveScreen(from screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        guard let targetDisplayID else {
            return nil
        }

        return screens.first {
            guard let screenNumber = $0.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber else {
                return false
            }
            return screenNumber.uint32Value == targetDisplayID
        }
    }

    private static func windowBounds(for processIdentifier: pid_t) -> CGRect? {
        focusedWindowBounds(for: processIdentifier)
            ?? frontmostWindowBounds(for: processIdentifier)
    }

    private static func focusedWindowBounds(for processIdentifier: pid_t) -> CGRect? {
        let application = AXUIElementCreateApplication(processIdentifier)
        var focusedWindowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindowValue
        ) == .success,
              let focusedWindowValue,
              CFGetTypeID(focusedWindowValue) == AXUIElementGetTypeID() else {
            return nil
        }

        let focusedWindow = focusedWindowValue as! AXUIElement
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedWindow,
            kAXPositionAttribute as CFString,
            &positionValue
        ) == .success,
              AXUIElementCopyAttributeValue(
                  focusedWindow,
                  kAXSizeAttribute as CFString,
                  &sizeValue
              ) == .success,
              let positionValue,
              let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(
            positionValue as! AXValue,
            .cgPoint,
            &origin
        ),
              AXValueGetValue(
                  sizeValue as! AXValue,
                  .cgSize,
                  &size
              ) else {
            return nil
        }

        return CGRect(origin: origin, size: size)
    }

    private static func frontmostWindowBounds(for processIdentifier: pid_t) -> CGRect? {
        guard let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        for window in windowInfo {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
                == processIdentifier,
                (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                !bounds.isEmpty else {
                continue
            }
            return bounds
        }

        return nil
    }

    private static func activeDisplays() -> [DisplayGeometry] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success,
              displayCount > 0 else {
            return []
        }

        var displayIDs = Array(
            repeating: CGDirectDisplayID(),
            count: Int(displayCount)
        )
        guard CGGetActiveDisplayList(
            displayCount,
            &displayIDs,
            &displayCount
        ) == .success else {
            return []
        }

        return displayIDs.prefix(Int(displayCount)).map {
            DisplayGeometry(displayID: $0, frame: CGDisplayBounds($0))
        }
    }
}

@MainActor
final class ScreenTrackingTargetCapture: ActiveTargetCapturing {
    private let base: any ActiveTargetCapturing
    private let screenContext: TargetScreenContext

    init(
        base: any ActiveTargetCapturing,
        screenContext: TargetScreenContext
    ) {
        self.base = base
        self.screenContext = screenContext
    }

    func captureTarget() -> CapturedTextTarget {
        let target = base.captureTarget()
        screenContext.captureTargetScreen(
            for: target.processIdentifier
        )
        return target
    }
}
