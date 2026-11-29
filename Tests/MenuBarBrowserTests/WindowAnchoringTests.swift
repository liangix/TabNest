import AppKit
import XCTest
@testable import MenuBarBrowser

final class WindowAnchoringTests: XCTestCase {
    @MainActor
    func testFirstShowWaitsForAnchorThenKeepsOpeningPositionAcrossRebindingAndResize() async throws {
        try requireDesktop()
        let item = NSStatusBar.system.statusItem(withLength: 28)
        let collapsed = NSStatusBar.system.statusItem(withLength: 28)
        var anchor: StatusItemAnchor?
        var currentItem: NSStatusItem?
        let controller = PinWindowController(pin: Pin(name: "Anchor", urlString: "about:blank"),
                                             statusItem: item) { receivedItem in
            currentItem = receivedItem
            return anchor
        }
        defer {
            controller.closeForRemoval()
            NSStatusBar.system.removeStatusItem(item)
            NSStatusBar.system.removeStatusItem(collapsed)
        }
        controller.show()
        XCTAssertTrue(controller.wantsVisible)
        XCTAssertFalse(controller.isVisible, "Never show at the initial bottom-left frame")
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertFalse(controller.isVisible)

        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        anchor = StatusItemAnchor(frame: NSRect(x: screen.midX, y: screen.maxY, width: 28, height: 24),
                                  visibleFrame: screen)
        for _ in 0..<40 {
            if controller.isVisible { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(controller.isVisible)
        assertAnchored(controller, to: try XCTUnwrap(anchor))
        controller.panel.setContentSize(NSSize(width: 640, height: 500))
        assertAnchored(controller, to: try XCTUnwrap(anchor))

        let openingAnchor = try XCTUnwrap(anchor)
        let openingFrame = controller.panel.frame
        // Rebinding may happen during an unrelated PinStore update, including a
        // transient zero-height status item. It must not hide/migrate an open page.
        anchor = nil
        controller.updateStatusItem(collapsed)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.wantsVisible)
        XCTAssertEqual(controller.panel.frame, openingFrame)
        anchor = StatusItemAnchor(frame: NSRect(x: screen.minX + 30, y: screen.maxY, width: 28, height: 24),
                                  visibleFrame: screen)
        controller.updateStatusItem(collapsed)
        XCTAssertEqual(controller.panel.frame, openingFrame)
        controller.panel.setContentSize(NSSize(width: 600, height: 450))
        assertAnchored(controller, to: openingAnchor)

        // A new presentation deliberately resolves the current status item again.
        controller.hide()
        controller.show()
        XCTAssertTrue(currentItem === collapsed)
        XCTAssertTrue(controller.isVisible)
        assertAnchored(controller, to: try XCTUnwrap(anchor))
    }

    @MainActor
    func testPendingShowIsCancelledByToggleHideAndRemoval() async throws {
        try requireDesktop()
        let item = NSStatusBar.system.statusItem(withLength: 28)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let ready = StatusItemAnchor(frame: NSRect(x: screen.midX, y: screen.maxY, width: 28, height: 24),
                                     visibleFrame: screen)
        for action in ["toggle", "hide", "close"] {
            var anchor: StatusItemAnchor?
            let controller = PinWindowController(pin: Pin(name: "Cancel", urlString: "about:blank"),
                                                 statusItem: item) { _ in anchor }
            controller.show()
            switch action {
            case "toggle": controller.toggle()
            case "hide": controller.hide()
            default: controller.closeForRemoval()
            }
            anchor = ready
            try await Task.sleep(nanoseconds: 150_000_000)
            XCTAssertFalse(controller.wantsVisible, action)
            XCTAssertFalse(controller.isVisible, action)
            if action != "close" {
                controller.show()
                XCTAssertTrue(controller.isVisible)
                assertAnchored(controller, to: ready)
                // An old hide-animation completion must not hide a newly reopened panel.
                controller.hide()
                controller.show()
                try await Task.sleep(nanoseconds: 200_000_000)
                XCTAssertTrue(controller.isVisible)
            } else {
                controller.show()
                XCTAssertFalse(controller.isVisible)
            }
            controller.closeForRemoval()
        }
    }

    @MainActor
    func testMenuBarRelocationToAnotherDisplayDoesNotMoveOpenPanel() async throws {
        try requireDesktop()
        let item = NSStatusBar.system.statusItem(withLength: 28)
        item.button?.title = "Anchor"
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let original = StatusItemAnchor(frame: NSRect(x: screen.midX, y: screen.maxY, width: 28, height: 24),
                                        visibleFrame: screen)
        var liveAnchor: StatusItemAnchor? = original
        let controller = PinWindowController(pin: Pin(name: "Stationary", urlString: "about:blank"),
                                             statusItem: item) { _ in liveAnchor }
        defer {
            controller.closeForRemoval()
            NSStatusBar.system.removeStatusItem(item)
        }
        controller.show()
        let originalFrame = controller.panel.frame
        for _ in 0..<40 {
            if item.button?.window != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let iconWindow = try XCTUnwrap(item.button?.window)
        liveAnchor = StatusItemAnchor(frame: original.frame.offsetBy(dx: screen.width + 100, dy: 0),
                                     visibleFrame: screen.offsetBy(dx: screen.width + 100, dy: 0))
        for notification in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                             NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.post(name: notification, object: iconWindow)
            XCTAssertEqual(controller.panel.frame, originalFrame)
            XCTAssertTrue(controller.isVisible)
        }
        // Repeated show/shortcut and PinStore rebinding cannot relocate it either.
        controller.show()
        controller.updateStatusItem(item)
        XCTAssertEqual(controller.panel.frame, originalFrame)
        controller.panel.setContentSize(NSSize(width: 620, height: 500))
        assertAnchored(controller, to: original)
        liveAnchor = nil
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: iconWindow)
        XCTAssertTrue(controller.isVisible)
        assertAnchored(controller, to: original)
    }

    @MainActor
    private func assertAnchored(_ controller: PinWindowController, to anchor: StatusItemAnchor,
                                file: StaticString = #filePath, line: UInt = #line) {
        let expected = PopoverGeometry.anchoredFrame(size: controller.panel.frame.size,
                                                    anchor: anchor.frame, visibleFrame: anchor.visibleFrame)
        XCTAssertEqual(controller.panel.frame.minX, expected.minX, accuracy: 1, file: file, line: line)
        XCTAssertEqual(controller.panel.frame.maxY, expected.maxY, accuracy: 1, file: file, line: line)
    }

    private func requireDesktop() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TABNEST_NOTIFICATION_INTEGRATION"] == "1"
                          || ProcessInfo.processInfo.environment["TABNEST_WINDOW_INTERACTION_INTEGRATION"] == "1",
                          "Requires a macOS desktop session for native windows")
    }
}
