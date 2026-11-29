import AppKit

/// System file panels use an out-of-process view service. Its clicks can reach
/// the global event monitor even though they belong to our save dialog.
@MainActor
final class FileDialogCoordinator {
    static let shared = FileDialogCoordinator()
    private var activePanels: Set<ObjectIdentifier> = []
    var isPresenting: Bool { !activePanels.isEmpty }

    func present(_ panel: NSSavePanel, for owner: NSWindow?,
                 completionHandler: @escaping (NSApplication.ModalResponse) -> Void) {
        let id = ObjectIdentifier(panel)
        activePanels.insert(id)
        let completed: (NSApplication.ModalResponse) -> Void = { [self] result in
            activePanels.remove(id)
            completionHandler(result)
        }
        if let owner, owner.isVisible, owner.attachedSheet == nil {
            panel.beginSheetModal(for: owner, completionHandler: completed)
        } else {
            // Background downloads can outlive their originating tab/window.
            panel.begin(completionHandler: completed)
        }
    }
}
