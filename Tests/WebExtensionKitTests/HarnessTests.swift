// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
import WebExtensionHarness

/// The harness's window and tab model, checked with small extensions of its own.
@MainActor
final class HarnessTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(component: "HarnessTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func loaded(manifest: String, files: [String: String]) async throws -> Harness {
        try write(manifest, to: "manifest.json")
        for (path, text) in files { try write(text, to: path) }
        let harness = Harness(source: root.path, browser: .tests)
        try await harness.prepare()
        try await harness.load()
        return harness
    }

    private func kinds(_ harness: Harness, _ kind: String) -> [[String: Any]] {
        harness.events.filter { $0["kind"] as? String == kind }
    }

    func testContentScriptsRunInTheTabAndTheirErrorsAreReported() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1",
             "content_scripts":[{"matches":["https://example.test/*"],"js":["content.js"]}]}
            """, files: ["content.js": "document.title = 'patched'; setTimeout(() => { throw new Error('boom') }, 0);"])
        let tab = await harness.open(html: "<title>plain</title>", baseURL: URL(string: "https://example.test/")!)
        try await harness.waitForEvents(of: "error", count: 1, within: .seconds(10))
        XCTAssertEqual(tab?.webView.title, "patched")
        XCTAssertTrue((kinds(harness, "error").first?["where"] as? String)?.hasPrefix("content https://example.test") == true, "\(harness.events)")
        // WebKit hides what a content script threw from the page's error event.
        XCTAssertEqual(kinds(harness, "error").first?["message"] as? String, "Script error.")
        try harness.unload()
    }

    func testTabsCreateOpensATabInTheWindow() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},"permissions":["tabs"]}
            """, files: [
                "bg.js": "chrome.tabs.create({ url: chrome.runtime.getURL('page.html') });",
                "page.html": "<html><head><title>mine</title></head></html>",
            ])
        try await harness.waitForEvents(of: "tabsCreate", count: 1, within: .seconds(10))
        XCTAssertEqual(harness.windows.first?.tabs.count, 2)
        let created = try XCTUnwrap(harness.windows.first?.tabs.last)
        await created.finishedLoading()
        let title = try await created.webView.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(title, "mine")
        XCTAssertEqual(created.webView.url?.scheme, "webkit-extension")
        try harness.unload()
    }

    func testThePopupOpensAndReportsItsSize() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","action":{"default_popup":"popup.html"}}
            """, files: [
                "popup.html": "<html><head></head><body style='margin:0'><div style='width:300px;height:120px'></div><script src=popup.js></script></body></html>",
                "popup.js": "chrome.runtime.sendNativeMessage('wek.probe', { kind: 'popupReady' });",
            ])
        try harness.openPopup()
        try await harness.waitForEvents(of: "popup", count: 1, within: .seconds(10))
        try await harness.waitForEvents(of: "popupReady", count: 1, within: .seconds(10))
        let popup = try XCTUnwrap(harness.report()["popup"] as? [String: Any])
        XCTAssertEqual(popup["size"] as? String, "300x120")
        XCTAssertTrue((popup["url"] as? String)?.hasSuffix("/popup.html") == true)
        try harness.unload()
    }

    func testAPopupThatShowsNothingFailsAndOneThatClosesItselfDoesNot() async throws {
        for (script, ok) in [("", false), ("setTimeout(() => window.close(), 100);", true)] {
            let harness = try await loaded(manifest: """
                {"manifest_version":3,"name":"A","description":"d","version":"1","action":{"default_popup":"popup.html"}}
                """, files: ["popup.html": "<html><head></head><body><script src=popup.js></script></body></html>", "popup.js": script])
            try harness.openPopup()
            try await harness.waitForEvents(of: "popup", count: 1, within: .seconds(10))
            try await Task.sleep(for: .seconds(1))
            try await harness.inspectPopup()
            let report = harness.report()
            XCTAssertEqual(report["ok"] as? Bool, ok, script)
            if !ok { XCTAssertEqual(report["firstError"] as? String, "The popup shows nothing.") }
            try harness.unload()
        }
    }

    func testActivatingATabReachesWebKitAndClosesThePopup() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},
             "permissions":["tabs"],"action":{"default_popup":"popup.html"}}
            """, files: [
                "bg.js": """
                    chrome.tabs.onActivated.addListener(() => chrome.runtime.sendNativeMessage('wek.probe', { kind: 'activated' }));
                    """,
                "popup.html": "<html><head></head><body>Popup<script src=popup.js></script></body></html>",
                // As after a click in the popup, once it shows.
                "popup.js": """
                    setTimeout(() => chrome.tabs.create({ url: 'about:blank', active: false }, tab => chrome.tabs.update(tab.id, { active: true })), 500);
                    """,
            ])
        try harness.openPopup()
        try await harness.waitForEvents(of: "activated", count: 1, within: .seconds(10))
        try await Task.sleep(for: .milliseconds(300))
        try await harness.inspectPopup()
        let popup = try XCTUnwrap(harness.report()["popup"] as? [String: Any])
        XCTAssertEqual(popup["closed"] as? String, "the active tab changed", "As in Chrome")
        XCTAssertNil(popup["shownElements"])
        try harness.unload()
    }
}
