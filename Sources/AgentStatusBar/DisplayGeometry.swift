import AppKit

enum DisplayGeometry {
    /// Resolves whether the target screen has a hardware notch with flanking dead space
    /// or is an external/non-notched display.
    @MainActor
    static func resolveMode(for screen: NSScreen = NSScreen.main ?? NSScreen.screens[0]) -> DisplayMode {
        if let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea,
           left.width > 0, right.width > 0 {
            return .notchFlanks(left: left, right: right)
        }
        return .externalOLED(screenFrame: screen.frame)
    }

    /// Gentle deterministic pixel-drift offset for OLED burn-in hygiene (±6pt).
    static func oledDriftOffset(step: Int) -> CGPoint {
        let pattern: [(CGFloat, CGFloat)] = [
            (0, 0), (4, 0), (6, 2), (2, 4),
            (-2, 4), (-6, 2), (-4, 0), (0, 2)
        ]
        let (dx, dy) = pattern[abs(step) % pattern.count]
        return CGPoint(x: dx, y: dy)
    }
}
