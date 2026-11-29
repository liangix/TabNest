import AppKit
import XCTest
@testable import MenuBarBrowser

final class PanelDismissalTests: XCTestCase {
    let primary = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let panel = NSRect(x: 800, y: 200, width: 560, height: 680)

    func testClickAnchorUsesClickedDisplayWhenStatusWindowStillReportsOldDisplay() {
        let old = StatusItemAnchor(frame: NSRect(x: 1000, y: 876, width: 28, height: 24),
                                   visibleFrame: primary, screenID: 1)
        let otherScreen = NSRect(x: -1920, y: -200, width: 1920, height: 1080)
        let visible = otherScreen.insetBy(dx: 0, dy: 24)
        let clicked = StatusItemAnchor.clickedAnchor(liveAnchor: old, location: NSPoint(x: -100, y: 870),
            screenFrame: otherScreen, visibleFrame: visible, screenID: 2)
        XCTAssertEqual(clicked.screenID, 2)
        XCTAssertEqual(clicked.visibleFrame, visible)
        XCTAssertEqual(clicked.frame.midX, -100)
        XCTAssertEqual(clicked.frame.maxY, otherScreen.maxY)
        let same = StatusItemAnchor.clickedAnchor(liveAnchor: old, location: NSPoint(x: 1004, y: 880),
            screenFrame: primary, visibleFrame: primary, screenID: 1)
        XCTAssertEqual(same.frame, old.frame)
    }

    func testSameScreenOutsideClickHidesButClickInsidePanelDoesNot() {
        XCTAssertTrue(PanelDismissalPolicy.shouldHide(panelFrame: panel,
            click: NSPoint(x: 100, y: 100), screens: [primary]))
        XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: panel,
            click: NSPoint(x: 1000, y: 400), screens: [primary]))
    }

    func testOtherDisplaysPreservePanelRegardlessOfArrangement() {
        for secondary in [NSRect(x: -1920, y: 0, width: 1920, height: 1080),
                          NSRect(x: 1440, y: -200, width: 1920, height: 1080),
                          NSRect(x: 0, y: 900, width: 1920, height: 1080),
                          NSRect(x: 0, y: -1080, width: 1920, height: 1080)] {
            let screens = [primary, secondary]
            let click = NSPoint(x: secondary.midX, y: secondary.midY)
            XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: panel, click: click, screens: screens))
            let secondPanel = NSRect(x: secondary.minX + 200, y: secondary.minY + 200,
                                     width: 500, height: 500)
            XCTAssertTrue(PanelDismissalPolicy.shouldHide(panelFrame: secondPanel,
                click: NSPoint(x: secondary.minX + 10, y: secondary.minY + 10), screens: screens))
            XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: secondPanel,
                click: NSPoint(x: 100, y: 100), screens: screens))
        }
    }

    func testSpanningWindowBelongsToDisplayWithLargestOverlap() {
        let secondary = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
        let spanning = NSRect(x: 1300, y: 200, width: 600, height: 500)
        let screens = [primary, secondary]
        XCTAssertEqual(PanelDismissalPolicy.screenIndex(for: spanning, screens: screens), 1)
        XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: spanning,
            click: NSPoint(x: 100, y: 100), screens: screens))
        XCTAssertTrue(PanelDismissalPolicy.shouldHide(panelFrame: spanning,
            click: NSPoint(x: 2200, y: 100), screens: screens))
    }

    func testMissingDisplayOrClickInGapDoesNotDismiss() {
        let secondary = NSRect(x: 1640, y: 0, width: 1920, height: 1080)
        XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: panel,
            click: NSPoint(x: 1540, y: 100), screens: [primary, secondary]))
        XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: panel,
            click: NSPoint(x: 100, y: 100), screens: []))
        XCTAssertFalse(PanelDismissalPolicy.shouldHide(panelFrame: panel,
            click: NSPoint(x: 2000, y: 100), screens: [secondary]))
    }
}
