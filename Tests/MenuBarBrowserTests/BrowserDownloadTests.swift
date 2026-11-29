import AppKit
import WebKit
import XCTest
@testable import MenuBarBrowser

final class BrowserDownloadTests: XCTestCase {
    @MainActor
    func testResponsePolicyAndBrowserFallback() throws {
        let url = URL(string: "https://example.com/export")!
        for value in ["attachment; filename=report.csv", " Attachment ; filename=report.csv"] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Disposition": value]))
            XCTAssertTrue(BrowserDownloadManager.shouldDownload(canShowMIMEType: true, response: response))
        }
        let response = URLResponse(url: url, mimeType: "text/html", expectedContentLength: 0, textEncodingName: nil)
        XCTAssertFalse(BrowserDownloadManager.shouldDownload(canShowMIMEType: true, response: response))
        XCTAssertTrue(BrowserDownloadManager.shouldDownload(canShowMIMEType: false, response: response))
        XCTAssertEqual(BrowserDownloadManager.fallbackURL(requestURL: url, sourceURL: nil), url)
        XCTAssertEqual(BrowserDownloadManager.fallbackURL(requestURL: URL(string: "blob:https://example.com/id"),
                                                         sourceURL: url), url)
        XCTAssertNil(BrowserDownloadManager.fallbackURL(requestURL: URL(string: "data:text/plain,hello"),
                                                       sourceURL: URL(string: "about:blank")))
    }

    @MainActor
    func testBlobDownloadAndSafeReplacement() async throws {
        try await verifyDownload(script: """
            const a = document.createElement('a');
            a.href = URL.createObjectURL(new Blob(['TabNest export'], {type:'text/plain'}));
            a.download = 'export.txt'; document.body.append(a); a.click();
            """, expected: "TabNest export", replaceExisting: true)
    }

    @MainActor
    func testDataDownloadInNewWindow() async throws {
        try await verifyDownload(script: """
            const a = document.createElement('a');
            a.href = 'data:text/plain;charset=utf-8,TabNest%20export';
            a.download = 'export.txt'; a.target = '_blank'; document.body.append(a); a.click();
            """, expected: "TabNest export")
    }

    @MainActor
    func testCancelledDestinationCreatesNoFile() async throws {
        try await verifyDownload(script: """
            const a = document.createElement('a');
            a.href = 'data:text/plain,export'; a.download = 'export.txt';
            document.body.append(a); a.click();
            """, expected: "", cancelDestination: true)
    }

    @MainActor
    func testUnwritableDestinationReportsFailureAndPreservesExistingFile() async throws {
        try await verifyDownload(script: """
            const a = document.createElement('a');
            a.href = 'data:text/plain,export'; a.download = 'export.txt';
            document.body.append(a); a.click();
            """, expected: "original", replaceExisting: true, invalidDestination: true)
    }

    @MainActor
    func testHTTPAttachmentRedirectCookieAndPOST() async throws {
        guard let base = ProcessInfo.processInfo.environment["TABNEST_DOWNLOAD_TEST_URL"] else {
            throw XCTSkip("Run with scripts/test_download_server.py and TABNEST_DOWNLOAD_TEST_URL")
        }
        try await verifyDownload(script: """
            const form = document.createElement('form');
            form.method = 'POST'; form.action = '\(base)/redirect'; form.target = '_blank';
            const input = document.createElement('input'); input.name = 'token'; input.value = 'export';
            form.append(input); document.body.append(form); form.submit();
            """, expected: "authenticated POST export", baseURL: URL(string: base))
    }

    @MainActor
    private func verifyDownload(script: String, expected: String, replaceExisting: Bool = false,
                                baseURL: URL? = nil, cancelDestination: Bool = false,
                                invalidDestination: Bool = false) async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("export.txt")
        if replaceExisting { try Data("original".utf8).write(to: destination) }
        let completed = expectation(description: "WebKit download finished")
        let manager = BrowserDownloadManager.shared
        defer { manager.chooseDestination = nil; manager.onFinish = nil; manager.onFailure = nil }
        manager.chooseDestination = { filename, completion in
            XCTAssertFalse(filename.isEmpty)
            if replaceExisting {
                XCTAssertEqual(try? String(contentsOf: destination), "original")
            }
            if cancelDestination {
                completion(nil)
                completed.fulfill()
            } else {
                completion(invalidDestination ? destination.appendingPathComponent("missing/file") : destination)
            }
        }
        manager.onFinish = { url in
            XCTAssertEqual(url, destination)
            XCTAssertEqual(try? String(contentsOf: url), expected)
            completed.fulfill()
        }
        manager.onFailure = { error, fallback in
            if !invalidDestination { XCTFail(error.localizedDescription) }
            XCTAssertNil(fallback)
            completed.fulfill()
        }
        let suite = "TabNest.DownloadTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = WebTabController(pin: Pin(name: "Download test", urlString: "about:blank"),
                                          notificationStore: PinStore(defaults: defaults))
        defer { controller.stop() }
        controller.webView.loadHTMLString("""
            <!doctype html><body><script>
            document.cookie = 'downloadSession=ok; path=/';
            window.addEventListener('load', () => setTimeout(() => { \(script) }, 100));
            </script></body>
            """, baseURL: baseURL)
        await fulfillment(of: [completed], timeout: 15)
        XCTAssertNil(controller.loadErrorMessage)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path),
                       cancelDestination ? [] : ["export.txt"])
        if invalidDestination { XCTAssertEqual(try String(contentsOf: destination), "original") }
    }
}
