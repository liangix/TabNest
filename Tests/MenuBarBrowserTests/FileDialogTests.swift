import AppKit
import XCTest
@testable import MenuBarBrowser

final class FileDialogTests: XCTestCase {
    @MainActor
    func testSaveSheetPreservesBrowserAndRestoresOutsideClickAfterCancel() async throws {
        try requireDesktop()
        _ = NSApplication.shared
        let suite = "TabNest.FileDialogTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PinStore(defaults: defaults)
        let coordinator = FileDialogCoordinator()
        let registry = WindowManager(pinStore: store, formWindow: FormWindowController(pinStore: store),
                                     fileDialogs: coordinator)
        let status = StatusItemManager(pinStore: store, favicon: .shared)
        registry.statusItemManager = status
        status.attach(registry: registry)
        status.sync(with: store.pins)
        let oldSetting = AppDelegate.sharedSettings.settings.hideOnOutsideClick
        AppDelegate.sharedSettings.settings.hideOnOutsideClick = true
        defer {
            registry.sync(with: [])
            registry.stopMonitoring()
            AppDelegate.sharedSettings.settings.hideOnOutsideClick = oldSetting
            var removed = Set<ObjectIdentifier>()
            for pin in store.pins {
                if let item = status.statusItem(for: pin.id), removed.insert(ObjectIdentifier(item)).inserted {
                    NSStatusBar.system.removeStatusItem(item)
                }
            }
        }
        let pin = try XCTUnwrap(store.pins.first)
        registry.show(pinID: pin.id)
        let controller = try XCTUnwrap(registry.controller(for: pin.id))
        for _ in 0..<40 {
            if controller.isVisible { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(controller.isVisible)
        let panel = NSSavePanel()
        let closed = expectation(description: "Save sheet cancelled")
        coordinator.present(panel, for: controller.panel) { response in
            XCTAssertEqual(response, .cancel)
            closed.fulfill()
        }
        defer { panel.cancel(nil) }
        XCTAssertTrue(coordinator.isPresenting)
        XCTAssertTrue(controller.panel.attachedSheet === panel)
        // File-panel view-service clicks arrive through this same global-monitor path.
        let screen = try XCTUnwrap(controller.panel.screen).frame
        let outside = NSPoint(x: screen.minX + 2, y: screen.minY + 2)
        registry.handleOutsideClick(at: outside)
        XCTAssertTrue(controller.wantsVisible)
        XCTAssertTrue(controller.isVisible)
        panel.nameFieldStringValue = "renamed-download.txt"
        registry.handleOutsideClick(at: outside)
        XCTAssertTrue(controller.wantsVisible)
        panel.cancel(nil)
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertFalse(coordinator.isPresenting)
        registry.handleOutsideClick(at: outside)
        XCTAssertFalse(controller.wantsVisible)
    }

    @MainActor
    func testStandaloneDialogWithoutSourceWindowReleasesProtectionAfterCancel() async throws {
        try requireDesktop()
        _ = NSApplication.shared
        let coordinator = FileDialogCoordinator()
        let panel = NSSavePanel()
        panel.directoryURL = FileManager.default.temporaryDirectory
        panel.nameFieldStringValue = "TabNest-dialog-\(UUID()).txt"
        let closed = expectation(description: "Standalone save panel cancelled")
        // App-modal file panels may enter a nested AppKit run loop. Present
        // outside the XCTest async task, as the production WebKit callback does.
        DispatchQueue.main.async {
            coordinator.present(panel, for: nil) { response in
                XCTAssertEqual(response, .cancel)
                closed.fulfill()
            }
        }
        defer { panel.cancel(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertTrue(coordinator.isPresenting)
            panel.cancel(nil)
        }
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertFalse(coordinator.isPresenting)
        // Cancelling does not create a download/file.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(panel.nameFieldStringValue).path
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    @MainActor
    func testConcurrentSaveSheetsRemainProtectedUntilBothClose() async throws {
        try requireDesktop()
        _ = NSApplication.shared
        let coordinator = FileDialogCoordinator()
        let owners = (0..<2).map { index in
            NSWindow(contentRect: NSRect(x: 100 + index * 80, y: 200, width: 400, height: 300),
                     styleMask: [.titled], backing: .buffered, defer: false)
        }
        let panels = [NSSavePanel(), NSSavePanel()]
        defer {
            for panel in panels { panel.cancel(nil) }
            for owner in owners { owner.orderOut(nil) }
        }
        let first = expectation(description: "First panel closed")
        let second = expectation(description: "Second panel closed")
        for index in 0..<2 {
            owners[index].orderFront(nil)
            coordinator.present(panels[index], for: owners[index]) { _ in
                (index == 0 ? first : second).fulfill()
            }
        }
        XCTAssertTrue(coordinator.isPresenting)
        panels[0].cancel(nil)
        await fulfillment(of: [first], timeout: 5)
        XCTAssertTrue(coordinator.isPresenting)
        panels[1].cancel(nil)
        await fulfillment(of: [second], timeout: 5)
        XCTAssertFalse(coordinator.isPresenting)
    }

    private func requireDesktop() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TABNEST_FILE_DIALOG_INTEGRATION"] == "1",
                          "Set TABNEST_FILE_DIALOG_INTEGRATION=1 for native save-panel tests")
    }
}
