import AppKit

enum ScreenGeometry {
    /// Bottom strip kept free on every display, set by DockReserveController.
    /// Main thread only.
    static var reservedBottomInset: CGFloat = 0

    /// Find the screen that contains the largest portion of the given AX-coordinate rect.
    static func screenContaining(_ axRect: CGRect) -> NSScreen? {
        let cocoaRect = convertToCocoaCoordinates(axRect)
        var bestScreen = NSScreen.main
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let intersection = screen.frame.intersection(cocoaRect)
            if !intersection.isNull {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestScreen = screen
                }
            }
        }
        return bestScreen
    }

    /// Convert AX coordinates (top-left origin) to Cocoa coordinates (bottom-left origin).
    static func convertToCocoaCoordinates(_ rect: CGRect) -> CGRect {
        guard let primaryScreen = NSScreen.screens.first else { return rect }
        let primaryHeight = primaryScreen.frame.height
        let cocoaY = primaryHeight - rect.origin.y - rect.height
        return CGRect(x: rect.origin.x, y: cocoaY, width: rect.width, height: rect.height)
    }

    /// Convert an NSScreen rect (Cocoa bottom-left origin) to AX coordinates (top-left origin).
    static func convertToAXCoordinates(_ rect: CGRect, screen: NSScreen) -> CGRect {
        guard let primaryScreen = NSScreen.screens.first else { return rect }
        return convertToAXCoordinates(rect, primaryHeight: primaryScreen.frame.height)
    }

    static func convertToAXCoordinates(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.origin.x, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Cut the visible frame so it ends above the bottom inset of its screen.
    /// Both rects are in AX coordinates.
    static func usableFrame(visible: CGRect, screen: CGRect, bottomInset: CGFloat) -> CGRect {
        guard bottomInset > 0 else { return visible }
        let bottom = min(visible.maxY, screen.maxY - bottomInset)
        return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: bottom - visible.minY)
    }

    /// The area window placement may use on a screen, in AX coordinates.
    static func usableAXFrame(for screen: NSScreen) -> CGRect {
        usableFrame(
            visible: convertToAXCoordinates(screen.visibleFrame, screen: screen),
            screen: convertToAXCoordinates(screen.frame, screen: screen),
            bottomInset: reservedBottomInset
        )
    }

    /// Returns the main screen's usable frame in AX coordinates.
    static func mainScreenAXFrame() -> CGRect? {
        guard let screen = NSScreen.main else { return nil }
        return usableAXFrame(for: screen)
    }
}
