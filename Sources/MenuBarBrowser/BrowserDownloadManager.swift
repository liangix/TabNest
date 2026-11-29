import AppKit
import WebKit

/// WebKit owns the request (including cookies, POST bodies and blob resources).
/// Retain downloads independently of tabs so closing a tab doesn't discard their delegates.
@MainActor
final class BrowserDownloadManager: NSObject, WKDownloadDelegate {
    static let shared = BrowserDownloadManager()

    struct Transfer {
        let download: WKDownload
        let sourceURL: URL?
        weak var sourceWindow: NSWindow?
        var destination: URL?
        var stagingDirectory: URL?
        var panel: NSPanel?
        var progress: NSProgressIndicator?
        var savePanel: NSSavePanel?
    }
    private var transfers: [ObjectIdentifier: Transfer] = [:]
    private var timer: Timer?

    // Test seams also allow real WebKit transfers to be verified without dialogs.
    var chooseDestination: ((String, @escaping (URL?) -> Void) -> Void)?
    var onFinish: ((URL) -> Void)?
    var onFailure: ((Error, URL?) -> Void)?

    static func shouldDownload(canShowMIMEType: Bool, response: URLResponse) -> Bool {
        let disposition = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return !canShowMIMEType || disposition.split(separator: ";", maxSplits: 1)
            .first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "attachment"
    }

    static func fallbackURL(requestURL: URL?, sourceURL: URL?) -> URL? {
        [requestURL, sourceURL].compactMap { $0 }.first(where: BrowserWebView.isBrowserURL)
    }

    func track(_ download: WKDownload, sourceURL: URL?, sourceWindow: NSWindow? = nil) {
        transfers[ObjectIdentifier(download)] = Transfer(download: download, sourceURL: sourceURL,
                                                       sourceWindow: sourceWindow)
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let id = ObjectIdentifier(download)
        // A server-supplied name must never select a path outside the chosen directory.
        let name = (suggestedFilename as NSString).lastPathComponent
        let filename = name.isEmpty || name == "." || name == ".." ? "Download" : name
        let selected: (URL?) -> Void = { [self] url in
            transfers[id]?.savePanel = nil
            guard transfers[id] != nil else { completionHandler(nil); return }
            guard let url else {
                completionHandler(nil)
                remove(id)
                return
            }
            do {
                // WKDownload requires a nonexistent file. Stage alongside the destination,
                // keeping an existing file intact until the replacement has fully downloaded.
                let staging = url.deletingLastPathComponent()
                    .appendingPathComponent(".tabnest-download-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                transfers[id]?.destination = url
                transfers[id]?.stagingDirectory = staging
            } catch {
                completionHandler(nil)
                self.download(download, didFailWithError: error, resumeData: nil)
                return
            }
            if chooseDestination == nil { showProgress(for: id, filename: url.lastPathComponent) }
            completionHandler(transfers[id]?.stagingDirectory?.appendingPathComponent("payload"))
        }
        if let chooseDestination {
            chooseDestination(filename, selected)
            return
        }
        let panel = NSSavePanel()
        panel.title = L10n.text(.downloadSave)
        panel.nameFieldStringValue = filename
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.level = .floating
        transfers[id]?.savePanel = panel
        NSApp.activate(ignoringOtherApps: true)
        FileDialogCoordinator.shared.present(panel, for: transfers[id]?.sourceWindow) { result in
            selected(result == .OK ? panel.url : nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        let id = ObjectIdentifier(download)
        guard let transfer = transfers[id], let destination = transfer.destination,
              let staging = transfer.stagingDirectory else { return }
        do {
            let payload = staging.appendingPathComponent("payload")
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: payload)
            } else {
                try FileManager.default.moveItem(at: payload, to: destination)
            }
        } catch {
            self.download(download, didFailWithError: error, resumeData: nil)
            return
        }
        remove(id)
        if let onFinish { onFinish(destination) }
        else { NSWorkspace.shared.activateFileViewerSelecting([destination]) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let id = ObjectIdentifier(download)
        guard let transfer = transfers[id] else { return }
        // An external browser cannot replay the WebView's POST body or blob URL.
        let request = download.originalRequest
        let replayableURL = request?.httpMethod == nil || request?.httpMethod == "GET"
            ? request?.url : nil
        let fallback = Self.fallbackURL(requestURL: replayableURL, sourceURL: transfer.sourceURL)
        remove(id)
        if let onFailure { onFailure(error, fallback); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text(.downloadFailed)
        alert.informativeText = error.localizedDescription + "\n\n" + L10n.text(.downloadBrowserHint)
        if fallback != nil { alert.addButton(withTitle: L10n.text(.menuOpenInDefaultBrowser)) }
        alert.addButton(withTitle: L10n.text(.commonClose))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, let fallback {
            NSWorkspace.shared.open(fallback)
        }
    }

    private func showProgress(for id: ObjectIdentifier, filename: String) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 116),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = L10n.text(.downloadInProgress)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: filename)
        label.frame = NSRect(x: 20, y: 77, width: 360, height: 20)
        label.lineBreakMode = .byTruncatingMiddle
        let progress = NSProgressIndicator(frame: NSRect(x: 20, y: 50, width: 360, height: 16))
        progress.style = .bar
        progress.maxValue = 1
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        let cancel = NSButton(title: L10n.text(.commonCancel), target: self, action: #selector(cancelDownload(_:)))
        cancel.frame = NSRect(x: 282, y: 10, width: 100, height: 30)
        cancel.identifier = NSUserInterfaceItemIdentifier(String(describing: id))
        panel.contentView?.addSubview(label)
        panel.contentView?.addSubview(progress)
        panel.contentView?.addSubview(cancel)
        transfers[id]?.panel = panel
        transfers[id]?.progress = progress
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateProgress() }
            }
        }
    }

    private func updateProgress() {
        for transfer in transfers.values {
            let value = transfer.download.progress
            transfer.progress?.isIndeterminate = value.totalUnitCount <= 0
            if value.totalUnitCount > 0 { transfer.progress?.doubleValue = value.fractionCompleted }
        }
    }

    @objc private func cancelDownload(_ sender: NSButton) {
        guard let entry = transfers.first(where: {
            String(describing: $0.key) == sender.identifier?.rawValue
        }) else { return }
        let download = entry.value.download
        let staging = entry.value.stagingDirectory
        transfers[entry.key]?.stagingDirectory = nil
        remove(entry.key)
        download.cancel { _ in
            if let staging { try? FileManager.default.removeItem(at: staging) }
        }
    }

    private func remove(_ id: ObjectIdentifier) {
        if let staging = transfers[id]?.stagingDirectory {
            try? FileManager.default.removeItem(at: staging)
        }
        transfers[id]?.panel?.close()
        transfers[id]?.savePanel?.cancel(nil)
        transfers.removeValue(forKey: id)
        if transfers.isEmpty { timer?.invalidate(); timer = nil }
    }
}
