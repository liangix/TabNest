import AppKit
import Combine

/// 站点窗口注册表：懒创建 PinWindowController、全局快捷键分发、点击外部隐藏。
@MainActor
final class WindowManager {
    private var controllers: [UUID: PinWindowController] = [:]
    private var monitor: Any?
    private(set) var selectedPinID: UUID?
    private let pinStore: PinStore
    private let formWindow: FormWindowController
    private let fileDialogs: FileDialogCoordinator
    private let screenFrames: @MainActor () -> [NSRect]
    weak var statusItemManager: StatusItemManager?
    private var notificationInbox = WebNotificationInbox()

    func markNotificationsRead(_ pinID: UUID) {
        notificationInbox.markRead(pinID)
        statusItemManager?.dismissNotification(for: pinID)
        statusItemManager?.setUnreadPins(notificationInbox.unreadPinIDs)
    }

    func openNotification(_ notice: WebNotice) {
        guard pinStore.pin(with: notice.pinID) != nil,
              notificationInbox.latest[notice.pinID] == notice else { return }
        show(pinID: notice.pinID)
        controllers[notice.pinID]?.webTab.notificationBridge.dispatch("click", for: notice)
    }

    func receiveNotification(_ notice: WebNotice) {
        guard let pin = pinStore.pin(with: notice.pinID),
              WebNotificationPolicy.permission(for: pin, origin: notice.origin) == .granted else { return }
        if let old = notificationInbox.latest[notice.pinID] {
            controllers[notice.pinID]?.webTab.notificationBridge.dispatch("close", for: old)
        }
        notificationInbox.receive(notice)
        statusItemManager?.setUnreadPins(notificationInbox.unreadPinIDs)
        statusItemManager?.showNotification(notice)
    }

    init(pinStore: PinStore, formWindow: FormWindowController,
         fileDialogs: FileDialogCoordinator? = nil,
         screenFrames: @escaping @MainActor () -> [NSRect] = { NSScreen.screens.map(\.frame) }) {
        self.pinStore = pinStore
        self.formWindow = formWindow
        self.fileDialogs = fileDialogs ?? .shared
        self.screenFrames = screenFrames

        HotkeyManager.shared.onHotkey = { [weak self] pinID in
            guard let self else { return }
            if self.pinStore.pin(with: pinID) == nil {
                self.pinStore.openPreset(pinID)
            }
            self.show(pinID: pinID)
        }

        // 只收起被点击屏幕上的浮窗；系统保存框与本应用图标的点击另行处理。
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Check at receipt as well as delivery: a save/close click may end
                // the dialog before a queued outside-click handler runs.
                guard let self, !self.fileDialogs.isPresenting else { return }
                // Capture now: the pointer may move to another display before delivery.
                let location = NSEvent.mouseLocation
                guard self.statusItemManager?.containsStatusItem(at: location) != true else { return }
                DispatchQueue.main.async { [weak self] in self?.handleOutsideClick(at: location) }
            }
        }
    }

    func handleOutsideClick(at location: NSPoint) {
        guard !fileDialogs.isPresenting,
              AppDelegate.sharedSettings.settings.hideOnOutsideClick,
              statusItemManager?.containsStatusItem(at: location) != true else { return }
        let screens = screenFrames()
        for controller in controllers.values where controller.wantsVisible && controller.isVisible {
            if PanelDismissalPolicy.shouldHide(panelFrame: controller.panel.frame,
                                               click: location, screens: screens) {
                controller.hide()
            }
        }
    }

    /// A visible page toggles on the same display and moves to an explicitly
    /// clicked other display. With no visible page, the collapsed icon opens its menu.
    @discardableResult
    func toggleVisibleSelectedPanel(at anchor: StatusItemAnchor? = nil) -> Bool {
        guard let selectedPinID, let controller = controllers[selectedPinID],
              controller.wantsVisible else { return false }
        toggle(pinID: selectedPinID, at: anchor)
        return true
    }

    func controller(for pinID: UUID) -> PinWindowController? {
        ensureController(pinID)
        return controllers[pinID]
    }

    func isVisible(_ pinID: UUID) -> Bool {
        controllers[pinID]?.isVisible ?? false
    }

    /// Read the actual page origin without creating or loading a controller for a menu.
    func notificationOrigin(for pinID: UUID) -> String? {
        if let controller = controllers[pinID] {
            return WebNotificationPolicy.origin(for: controller.webTab.webView.url)
        }
        return WebNotificationPolicy.origin(for: pinStore.pin(with: pinID)?.url)
    }

    func toggle(pinID: UUID, at anchor: StatusItemAnchor? = nil) {
        guard let controller = controller(for: pinID) else { return }
        selectedPinID = pinID
        mbbTrace("切换站点面板 \(pinID)")
        hideAll(except: pinID)
        if controller.wantsVisible {
            if let anchor, !controller.isPresented(on: anchor) {
                markNotificationsRead(pinID)
                controller.show(at: anchor)
            } else {
                controller.hide()
            }
        } else {
            markNotificationsRead(pinID)
            controller.show(at: anchor)
        }
    }

    func show(pinID: UUID) {
        guard let controller = controller(for: pinID) else { return }
        markNotificationsRead(pinID)
        selectedPinID = pinID
        hideAll(except: pinID)
        controller.show()
    }

    func hideAll(except pinID: UUID?) {
        for (id, controller) in controllers where id != pinID {
            controller.hide()
        }
    }

    /// 同步站点变化：清理已删除站点的控制器。
    func sync(with pins: [Pin]) {
        notificationInbox.retain(Set(pins.filter(\.notificationsEnabled).map(\.id)))
        statusItemManager?.setUnreadPins(notificationInbox.unreadPinIDs)
        if let selectedPinID, !pins.contains(where: { $0.id == selectedPinID }) {
            self.selectedPinID = nil
        }
        for dead in controllers.keys where !pins.contains(where: { $0.id == dead }) {
            controllers[dead]?.closeForRemoval()
            controllers[dead] = nil
        }
        for pin in pins {
            controllers[pin.id]?.syncPin(pin)
        }
    }

    func rebindStatusItems(with pins: [Pin]) {
        // Previously authorized open Tabs resume notification delivery after app relaunch.
        // Use the publisher's snapshot: @Published delivers before PinStore.pins is assigned.
        for pin in pins where pin.notificationsEnabled && pin.notificationPermissions.values.contains(.granted) {
            ensureController(pin.id, pin: pin)
        }
        for (id, controller) in controllers {
            if let item = statusItemManager?.statusItem(for: id) {
                controller.updateStatusItem(item)
            }
        }
    }

    func beginAdd() {
        formWindow.presentAdd()
    }

    func beginEdit(pinID: UUID) {
        guard let pin = pinStore.preset(with: pinID) ?? pinStore.pin(with: pinID) else { return }
        formWindow.presentEdit(pin)
    }

    func showPresetManager() {
        formWindow.presentPresetManager()
    }

    func showAbout() {
        formWindow.presentAbout()
    }

    func stopMonitoring() {
        statusItemManager?.setUnreadPins([])
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        HotkeyManager.shared.onHotkey = nil
    }

    /// 懒创建：首次唤起时才构建 WebView 与面板。
    private func ensureController(_ pinID: UUID, pin snapshot: Pin? = nil) {
        guard controllers[pinID] == nil,
              let pin = snapshot ?? pinStore.pin(with: pinID),
              pin.url != nil,
              let item = statusItemManager?.statusItem(for: pinID) else {
            return
        }
        let controller = PinWindowController(pin: pin, statusItem: item, pinStore: pinStore)
        controllers[pinID] = controller
        (controller.webTab.webView as? BrowserWebView)?.openNewTab = { [weak self] url in
            guard let self, let source = self.pinStore.pin(with: pinID),
                  let tab = self.pinStore.openLink(url, from: source) else { return }
            self.show(pinID: tab.id)
        }
        controller.webTab.notificationBridge.onNotice = { [weak self] in self?.receiveNotification($0) }
        controller.webTab.notificationBridge.onClose = { [weak self] id, documentID in
            guard let self else { return }
            self.notificationInbox.close(pinID: pinID, id: id, documentID: documentID)
            self.statusItemManager?.setUnreadPins(self.notificationInbox.unreadPinIDs)
        }
        controller.webTab.notificationBridge.onInvalidate = { [weak self] in
            self?.markNotificationsRead(pinID)
        }
    }

}
