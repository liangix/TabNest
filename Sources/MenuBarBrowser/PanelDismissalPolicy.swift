import AppKit

/// All rectangles/points use AppKit's global screen coordinates, including
/// negative origins and displays arranged above/below the primary display.
enum PanelDismissalPolicy {
    static func screenIndex(for windowFrame: NSRect, screens: [NSRect]) -> Int? {
        let overlaps = screens.enumerated().map { index, screen in
            let intersection = screen.intersection(windowFrame)
            return (index, intersection.isNull ? 0 : intersection.width * intersection.height)
        }
        guard let largest = overlaps.max(by: { $0.1 < $1.1 }), largest.1 > 0 else { return nil }
        return largest.0
    }

    static func shouldHide(panelFrame: NSRect, click: NSPoint, screens: [NSRect]) -> Bool {
        guard !panelFrame.contains(click),
              let panelScreen = screenIndex(for: panelFrame, screens: screens),
              let clickScreen = screens.firstIndex(where: { $0.contains(click) }) else { return false }
        return panelScreen == clickScreen
    }
}
