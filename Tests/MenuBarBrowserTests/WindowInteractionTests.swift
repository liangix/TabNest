import AppKit
import XCTest
@testable import MenuBarBrowser

final class WindowInteractionTests: XCTestCase {
    @MainActor
    func testExpandedIconExcludesMouseDownAndTogglesOnPrimaryAction() async throws {
        try requireDesktop()
        let fixture = try Fixture(mode: .expanded)
        defer { fixture.stop() }
        try await fixture.show()
        let button = try XCTUnwrap(fixture.status.statusItem(for: fixture.pinID)?.button)
        let window = try XCTUnwrap(button.window)
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let point = NSPoint(x: frame.midX, y: frame.midY)
        XCTAssertTrue(fixture.status.containsStatusItem(at: point))
        fixture.registry.handleOutsideClick(at: point)
        XCTAssertTrue(fixture.controller.wantsVisible, "Mouse-down must leave the toggle state intact")
        NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button)
        XCTAssertFalse(fixture.controller.wantsVisible, "Mouse-up must close the displayed page")
        NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button)
        XCTAssertTrue(fixture.controller.wantsVisible, "The next click must open the page")
    }

    @MainActor
    func testCollapsedIconClosesCurrentPageInsteadOfOpeningMenu() async throws {
        try requireDesktop()
        let fixture = try Fixture(mode: .collapsed)
        defer { fixture.stop() }
        try await fixture.show()
        let button = try XCTUnwrap(fixture.status.statusItem(for: fixture.pinID)?.button)
        let window = try XCTUnwrap(button.window)
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        fixture.registry.handleOutsideClick(at: NSPoint(x: frame.midX, y: frame.midY))
        XCTAssertTrue(fixture.controller.wantsVisible)
        NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button)
        XCTAssertFalse(fixture.controller.wantsVisible)
        XCTAssertFalse(fixture.registry.toggleVisibleSelectedPanel(), "No displayed page remains; next click opens menu")
    }

    @MainActor
    func testCrossScreenPreservesAndSameScreenDismissesActualWindow() async throws {
        try requireDesktop()
        let fixture = try Fixture(mode: .expanded)
        defer { fixture.stop() }
        try await fixture.show()
        let original = fixture.controller.panel.frame
        fixture.registry.handleOutsideClick(at: NSPoint(x: fixture.virtualScreen.midX, y: fixture.virtualScreen.midY))
        XCTAssertTrue(fixture.controller.wantsVisible)
        XCTAssertTrue(fixture.controller.isVisible)
        fixture.registry.handleOutsideClick(at: NSPoint(x: original.midX, y: original.midY))
        XCTAssertTrue(fixture.controller.wantsVisible)
        let outside = NSPoint(x: fixture.actualScreen.minX + 2, y: fixture.actualScreen.minY + 2)
        XCTAssertFalse(original.contains(outside))
        AppDelegate.sharedSettings.settings.hideOnOutsideClick = false
        fixture.registry.handleOutsideClick(at: outside)
        XCTAssertTrue(fixture.controller.wantsVisible)
        AppDelegate.sharedSettings.settings.hideOnOutsideClick = true
        fixture.registry.handleOutsideClick(at: outside)
        XCTAssertFalse(fixture.controller.wantsVisible)
    }

    @MainActor
    func testExplicitCrossScreenIconClickMovesSamePageAndThenTogglesClosed() async throws {
        try requireDesktop()
        for mode in [StatusIconMode.expanded, .collapsed] {
            let fixture = try Fixture(mode: mode)
            defer { fixture.stop() }
            try await fixture.show()
            let webView = fixture.controller.webTab.webView
            for _ in 0..<40 {
                if !webView.isLoading { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try await webView.evaluateJavaScript("window.tabNestMoveState = 'preserved'")
            let originalURL = webView.url
            let originalFrame = fixture.controller.panel.frame
            let target = StatusItemAnchor(
                frame: NSRect(x: fixture.virtualScreen.midX, y: fixture.virtualScreen.maxY - 24,
                              width: 28, height: 24), visibleFrame: fixture.virtualScreen)
            if mode == .collapsed {
                XCTAssertTrue(fixture.registry.toggleVisibleSelectedPanel(at: target))
            } else {
                fixture.registry.toggle(pinID: fixture.pinID, at: target)
            }
            XCTAssertTrue(fixture.controller.wantsVisible)
            XCTAssertTrue(fixture.controller.isVisible)
            XCTAssertNotEqual(fixture.controller.panel.frame.origin, originalFrame.origin)
            XCTAssertTrue(fixture.controller.panel.frame.intersects(fixture.virtualScreen))
            XCTAssertTrue(fixture.controller.webTab.webView === webView)
            XCTAssertEqual(webView.url, originalURL)
            let state = try await webView.evaluateJavaScript("window.tabNestMoveState") as? String
            XCTAssertEqual(state, "preserved", "Moving screens must not reload or create a new page")
            fixture.controller.updateStatusItem(try XCTUnwrap(fixture.status.statusItem(for: fixture.pinID)))
            XCTAssertTrue(fixture.controller.panel.frame.intersects(fixture.virtualScreen),
                          "Passive status-item updates must not move it back")
            if mode == .collapsed {
                XCTAssertTrue(fixture.registry.toggleVisibleSelectedPanel(at: target))
            } else {
                fixture.registry.toggle(pinID: fixture.pinID, at: target)
            }
            XCTAssertFalse(fixture.controller.wantsVisible, "Another click on the same display closes it")
        }
    }

    @MainActor
    func testSwitchingTabsHidesOldPanelAndPreservesItsPageInBothIconModes() async throws {
        try requireDesktop()
        for mode in [StatusIconMode.expanded, .collapsed] {
            let fixture = try Fixture(mode: mode)
            defer { fixture.stop() }
            try await fixture.show()
            let originalWebView = fixture.controller.webTab.webView
            for _ in 0..<40 {
                if !originalWebView.isLoading { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try await originalWebView.evaluateJavaScript("window.tabNestSwitchState = 'preserved'")
            let secondPin = Pin(name: "Second", urlString: "data:text/html,%3Ctitle%3ESecond%3C/title%3E")
            XCTAssertTrue(fixture.store.add(secondPin))
            fixture.status.sync(with: fixture.store.pins)
            let second = try XCTUnwrap(fixture.registry.controller(for: secondPin.id))
            if mode == .expanded {
                let button = try XCTUnwrap(fixture.status.statusItem(for: secondPin.id)?.button)
                NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button)
            } else {
                // The collapsed menu forwards the selected Tab through toggle.
                fixture.registry.toggle(pinID: secondPin.id)
            }
            XCTAssertFalse(fixture.controller.wantsVisible)
            XCTAssertTrue(second.wantsVisible)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertFalse(fixture.controller.isVisible)
            XCTAssertTrue(second.isVisible)
            XCTAssertFalse(fixture.controller.webTab.isStopped)
            // Shortcut/notification activation uses show and must follow the same rule.
            fixture.registry.show(pinID: fixture.pinID)
            XCTAssertFalse(second.wantsVisible)
            XCTAssertTrue(fixture.controller.wantsVisible)
            XCTAssertTrue(fixture.controller.webTab.webView === originalWebView)
            let state = try await originalWebView.evaluateJavaScript("window.tabNestSwitchState") as? String
            XCTAssertEqual(state, "preserved")
            XCTAssertFalse(second.webTab.isStopped)
        }
    }

    private func requireDesktop() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TABNEST_WINDOW_INTERACTION_INTEGRATION"] == "1",
                          "Set TABNEST_WINDOW_INTERACTION_INTEGRATION=1 for menu bar interaction tests")
    }
}

@MainActor
private final class Fixture {
    let defaults: UserDefaults
    let suite = "TabNest.WindowInteraction.\(UUID())"
    let previousSettings: AppSettings
    let store: PinStore
    let registry: WindowManager
    let status: StatusItemManager
    let pinID: UUID
    let actualScreen: NSRect
    let virtualScreen: NSRect
    let controller: PinWindowController

    init(mode: StatusIconMode) throws {
        _ = NSApplication.shared
        previousSettings = AppDelegate.sharedSettings.settings
        actualScreen = try XCTUnwrap(NSScreen.main).frame
        virtualScreen = actualScreen.offsetBy(dx: actualScreen.width + 10000, dy: 0)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        store = PinStore(defaults: defaults)
        var pin = try XCTUnwrap(store.pins.first)
        pin.urlString = "about:blank"
        _ = store.update(pin)
        pinID = pin.id
        var settings = previousSettings
        settings.statusIconMode = mode
        settings.hideOnOutsideClick = true
        AppDelegate.sharedSettings.settings = settings
        let screens = [actualScreen, virtualScreen]
        registry = WindowManager(pinStore: store, formWindow: FormWindowController(pinStore: store),
                                 screenFrames: { screens })
        status = StatusItemManager(pinStore: store, favicon: .shared)
        registry.statusItemManager = status
        status.attach(registry: registry)
        controller = try XCTUnwrap(registry.controller(for: pin.id))
    }

    func show() async throws {
        registry.show(pinID: pinID)
        for _ in 0..<40 {
            if controller.isVisible { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(controller.isVisible)
    }

    func stop() {
        registry.sync(with: [])
        registry.stopMonitoring()
        var removed = Set<ObjectIdentifier>()
        for pin in store.pins {
            if let item = status.statusItem(for: pin.id), removed.insert(ObjectIdentifier(item)).inserted {
                NSStatusBar.system.removeStatusItem(item)
            }
        }
        AppDelegate.sharedSettings.settings = previousSettings
        defaults.removePersistentDomain(forName: suite)
    }
}
