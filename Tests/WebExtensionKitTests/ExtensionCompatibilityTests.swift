// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit
import XCTest
@testable import WebExtensionKit

@MainActor
final class ExtensionCompatibilityTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(component: "ExtensionCompatibilityTests-\(UUID().uuidString)")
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

    private func read(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }

    private func manifest() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(component: "manifest.json"))) as? [String: Any])
    }

    // MARK: Patching

    func testScriptTagGoesFirstInTheHead() {
        let tag = "<script src=\"/_wek/chrome.js\"></script>"
        XCTAssertEqual(ExtensionCompatibility.withScriptTag("<html><head lang=\"en\"><script src=a.js></script></head></html>"),
                       "<html><head lang=\"en\">\(tag)<script src=a.js></script></head></html>")
        XCTAssertEqual(ExtensionCompatibility.withScriptTag("<HTML><body></body></HTML>"), "<HTML>\(tag)<body></body></HTML>")
        XCTAssertEqual(ExtensionCompatibility.withScriptTag("<header>x</header>"), "\(tag)<header>x</header>")
    }

    func testClassicWorkerLoadsBesideItself() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"./js/bg.js"}}"#, to: "manifest.json")
        try write("", to: "js/bg.js")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let background = try XCTUnwrap(try manifest()["background"] as? [String: Any])
        XCTAssertEqual(background["service_worker"] as? String, "js/wek-background.js")
        let loader = try read("js/wek-background.js")
        XCTAssertTrue(loader.hasPrefix("importScripts(\"/_wek/chrome.js\");\n"), loader)
        XCTAssertTrue(loader.hasSuffix("importScripts(\"/js/bg.js\");\n"), loader)
        XCTAssertTrue(loader.contains("js/bg.js\".split('\\n')"), "The loader knows the extension's scripts")
        XCTAssertTrue(try read("_wek/chrome.js").contains("const CHROME_VERSION = '\(ChromeWebStore.chromeVersion)'"))
    }

    func testModuleWorkerImportsTheScriptFirst() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"bg.js","type":"module"}}"#, to: "manifest.json")
        try write("", to: "bg.js")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        XCTAssertEqual(try read("wek-background.js"), "import \"/_wek/chrome.js\";\nimport \"/bg.js\";\n")
    }

    func testBackgroundScriptsAndPagesGetTheScriptButSandboxedPagesDont() throws {
        try write(#"{"manifest_version":2,"name":"A","version":"1","background":{"scripts":["a.js","b.js"]},"sandbox":{"pages":["sandbox.html"]}}"#,
                  to: "manifest.json")
        try write("<html><head></head></html>", to: "popup/popup.html")
        try write("<html><head></head></html>", to: "sandbox.html")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let background = try XCTUnwrap(try manifest()["background"] as? [String: Any])
        XCTAssertEqual(background["scripts"] as? [String], ["_wek/chrome.js", "a.js", "b.js"])
        XCTAssertTrue(try read("popup/popup.html").contains("/_wek/chrome.js"))
        XCTAssertEqual(try read("sandbox.html"), "<html><head></head></html>")
    }

    func testScriptTagGoesAfterTheDoctypeWithoutAHead() {
        XCTAssertEqual(ExtensionCompatibility.withScriptTag("<!DOCTYPE html><p>x"),
                       "<!DOCTYPE html><script src=\"/_wek/chrome.js\"></script><p>x")
    }

    func testWorkerPathIsQuotedAsAString() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"it's.js"}}"#, to: "manifest.json")
        try write("", to: "it's.js")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        XCTAssertTrue(try read("wek-background.js").hasSuffix("importScripts(\"/it's.js\");\n"))
    }

    func testAWorkerOutsideTheExtensionFailsTheInstall() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"../bg.js"}}"#, to: "manifest.json")
        XCTAssertThrowsError(try ExtensionCompatibility.install(in: root, browserName: "Test")) { error in
            XCTAssertEqual(error as? ExtensionCompatibility.Error, .pathOutsideExtension("../bg.js"))
        }
    }

    func testContentScriptsGetTheGlobalsScriptFirst() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","content_scripts":[{"matches":["<all_urls>"],"js":["c.js"]},{"matches":["<all_urls>"],"css":["c.css"]}]}"#,
                  to: "manifest.json")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let entries = try XCTUnwrap(try manifest()["content_scripts"] as? [[String: Any]])
        XCTAssertEqual(entries[0]["js"] as? [String], ["_wek/globals.js", "c.js"])
        XCTAssertNil(entries[1]["js"])
    }

    func testPreparingPatchesACopyAndLeavesTheOriginal() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"bg.js"}}"#, to: "manifest.json")
        try write("", to: "bg.js")
        let original = try read("manifest.json")
        let loaded = root.deletingLastPathComponent().appending(components: "Loaded-\(UUID().uuidString)", "a")
        defer { try? FileManager.default.removeItem(at: loaded.deletingLastPathComponent()) }
        try ExtensionCompatibility.prepare(original: root, into: loaded, browserName: "Test")
        XCTAssertEqual(try read("manifest.json"), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(component: "_wek").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: loaded.appending(path: "_wek/chrome.js").path))

        // Preparing again starts from the original, so it never patches twice.
        try write("changed", to: "bg.js")
        try ExtensionCompatibility.prepare(original: root, into: loaded, browserName: "Newer")
        XCTAssertEqual(try String(contentsOf: loaded.appending(component: "bg.js"), encoding: .utf8), "changed")
        XCTAssertTrue(try String(contentsOf: loaded.appending(path: "_wek/chrome.js"), encoding: .utf8).contains("const BROWSER = 'Newer'"))
    }

    func testPreparingAnUnchangedExtensionKeepsItsCopy() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"bg.js"}}"#, to: "manifest.json")
        try write("", to: "bg.js")
        let loaded = root.deletingLastPathComponent().appending(components: "Loaded-\(UUID().uuidString)", "a")
        defer { try? FileManager.default.removeItem(at: loaded.deletingLastPathComponent()) }
        try ExtensionCompatibility.prepare(original: root, into: loaded, browserName: "Test")
        let marker = loaded.appending(component: "marker")
        try Data().write(to: marker)
        try ExtensionCompatibility.prepare(original: root, into: loaded, browserName: "Test")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "Nothing changed, so the copy stays")
        try ExtensionCompatibility.prepare(original: root, into: loaded, browserName: "Other")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "Another browser name makes a fresh copy")
    }

    // MARK: Manifest

    func testPatternsWebKitRejectsAreDroppedOrRewritten() throws {
        try write(#"""
            {"manifest_version":3,"name":"A","version":"1",
             "host_permissions":["ws://*/*","http://localhost:8080/*","https://*/*"],
             "content_scripts":[{"matches":["wss://x.com/*"],"js":["a.js"]},{"matches":["ftp://*/*","chrome-extension://*/*"],"js":["b.js"]}],
             "web_accessible_resources":[{"resources":["/js/main.js","img/*"],"matches":["*://*/*","ftp://*/*","file:///*"]}]}
            """#, to: "manifest.json")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let manifest = try manifest()
        XCTAssertEqual(manifest["host_permissions"] as? [String], ["http://localhost/*", "https://*/*"])
        let scripts = try XCTUnwrap(manifest["content_scripts"] as? [[String: Any]])
        XCTAssertEqual(scripts.count, 1, "An entry left with no pattern WebKit can use is dropped")
        XCTAssertEqual(scripts[0]["matches"] as? [String], ["ftp://*/*"])
        let resources = try XCTUnwrap((manifest["web_accessible_resources"] as? [[String: Any]])?.first)
        XCTAssertEqual(resources["resources"] as? [String], ["js/main.js", "img/*"])
    }

    func testAFileListedTwiceForOnePageRunsOnce() throws {
        try write(#"""
            {"manifest_version":3,"name":"A","version":"1","content_scripts":[
              {"matches":["http://*/*","https://*/*"],"all_frames":true,"js":["polyfill.js","functions.js","content.js"]},
              {"matches":["https://getadblock.com/*"],"all_frames":true,"js":["polyfill.js","functions.js","site.js"]},
              {"matches":["https://getadblock.com/*"],"run_at":"document_start","js":["polyfill.js","early.js"]},
              {"matches":["https://*/*"],"world":"MAIN","js":["main.js"]}]}
            """#, to: "manifest.json")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let scripts = try XCTUnwrap(try manifest()["content_scripts"] as? [[String: Any]])
        XCTAssertEqual(scripts[0]["js"] as? [String], ["_wek/globals.js", "polyfill.js", "functions.js", "content.js"])
        XCTAssertEqual(scripts[1]["js"] as? [String], ["_wek/globals.js", "site.js"])
        XCTAssertEqual(scripts[2]["js"] as? [String], ["_wek/globals.js", "polyfill.js", "early.js"], "An earlier run_at keeps its copy")
        XCTAssertEqual(scripts[3]["js"] as? [String], ["_wek/main-world.js", "main.js"],
                       "The page's world gets only the web platform layer")
    }

    func testPatternCoverage() {
        typealias Pattern = ManifestFixes.Pattern
        let all = Pattern("*://*/*")!
        XCTAssertTrue(all.covers(Pattern("https://getadblock.com/*")!))
        XCTAssertFalse(all.covers(Pattern("file:///*")!))
        XCTAssertTrue(Pattern("https://*.x.com/*")!.covers(Pattern("https://a.x.com/b/*")!))
        XCTAssertTrue(Pattern("https://*.x.com/*")!.covers(Pattern("https://x.com/*")!))
        XCTAssertFalse(Pattern("https://x.com/a/*")!.covers(Pattern("https://x.com/*")!))
        XCTAssertTrue(Pattern("https://x.com/a/*")!.covers(Pattern("https://x.com/a/b")!))
        XCTAssertNil(Pattern("https://x.com"))
        XCTAssertNil(Pattern("data:*"))
    }

    func testAnExistingWEKFolderFailsTheInstall() throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1"}"#, to: "manifest.json")
        try write("", to: "_wek/mine.js")
        XCTAssertThrowsError(try ExtensionCompatibility.install(in: root, browserName: "Test")) { error in
            XCTAssertEqual(error as? ExtensionCompatibility.Error, .nameTaken("_wek"))
        }
    }

    // MARK: In WebKit

    /// Reports what the background sees over native messaging, the one channel that reaches the delegate.
    private final class Reporter: NSObject, WKWebExtensionControllerDelegate {
        var reports: [[String: Any]] = []
        var expectation: XCTestExpectation?

        func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                    toApplicationWithIdentifier applicationIdentifier: String?,
                                    for extensionContext: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
            // The kit's own calls (diagnostics, lastError) have no bridge here.
            guard applicationIdentifier == "test" else { return replyHandler(nil, nil) }
            if let report = message as? [String: Any] { reports.append(report) }
            expectation?.fulfill()
            replyHandler(nil, nil)
        }
    }

    /// A Chrome-style module worker starts with the APIs WebKit lacks, keeps them, and hears it was installed.
    func testModuleWorkerStartsWithChromeAPIsAndGetsInstalled() async throws {
        try write(#"{"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js","type":"module"},"permissions":["nativeMessaging","webNavigation","notifications","storage"]}"#,
                  to: "manifest.json")
        try write("""
            const report = at => chrome.runtime.sendNativeMessage('test', {
              at, platform: chrome.runtime.PlatformOs.MAC, managed: typeof chrome.storage?.managed,
              historyState: typeof chrome.webNavigation.onHistoryStateUpdated?.addListener,
              notifications: typeof chrome.notifications?.onClicked, chrome: navigator.userAgent.includes('Chrome/') });
            chrome.runtime.onUpdateAvailable.addListener(() => {});
            chrome.runtime.onInstalled.addListener(details => chrome.runtime.sendNativeMessage('test', { installed: details.reason }));
            report('load');
            setTimeout(() => report('later'), 1000);
            """, to: "bg.js")
        try ExtensionCompatibility.install(in: root, browserName: "Test")

        let controller = WKWebExtensionController(configuration: .init(identifier: UUID()))
        let reporter = Reporter()
        controller.delegate = reporter
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: URL(filePath: root.path, directoryHint: .isDirectory)))
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        context.setPermissionStatus(.grantedExplicitly, for: .webNavigation)
        context.setPermissionStatus(.grantedExplicitly, for: .storage)
        context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: "notifications"))
        // WebKit treats loads in a controller's first five seconds as a browser launch, not an install.
        let launchWindow = expectation(description: "launch window")
        launchWindow.isInverted = true
        await fulfillment(of: [launchWindow], timeout: 5.5)

        let reported = expectation(description: "three reports")
        reported.expectedFulfillmentCount = 3
        reporter.expectation = reported
        try controller.load(context)
        await fulfillment(of: [reported], timeout: 15)

        XCTAssertEqual(context.errors.count, 0, "\(context.errors)")
        XCTAssertTrue(reporter.reports.contains { $0["installed"] as? String == "install" })
        for at in ["load", "later"] {
            let report = try XCTUnwrap(reporter.reports.first { $0["at"] as? String == at })
            XCTAssertEqual(report["platform"] as? String, "mac")
            XCTAssertEqual(report["managed"] as? String, "object")
            XCTAssertEqual(report["historyState"] as? String, "function")
            XCTAssertEqual(report["notifications"] as? String, "object")
            XCTAssertEqual(report["chrome"] as? Bool, true)
        }
        try controller.unload(context)
    }

    /// An extension that swaps `chrome` and `browser` for a Proxy, as Proton Pass does, still gets its messages.
    func testReplacingTheGlobalsKeepsMessagesFlowing() async throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"bg.js"},"permissions":["nativeMessaging"]}"#,
                  to: "manifest.json")
        try write("""
            const api = chrome;
            api.runtime.onMessage.addListener(() => Promise.resolve('pong'));
            setTimeout(() => { for (const name of ['chrome', 'browser']) globalThis[name] = new Proxy({}, {}); }, 0);
            """, to: "bg.js")
        try write("<html><head></head><body><script src=page.js></script></body></html>", to: "page.html")
        try write("""
            const api = chrome;
            setTimeout(() => api.runtime.sendMessage('ping').then(
              reply => api.runtime.sendNativeMessage('test', { reply: String(reply) }),
              error => api.runtime.sendNativeMessage('test', { reply: String(error) })), 500);
            """, to: "page.js")
        try ExtensionCompatibility.install(in: root, browserName: "Test")

        let controller = WKWebExtensionController(configuration: .init(identifier: UUID()))
        let reporter = Reporter()
        controller.delegate = reporter
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: URL(filePath: root.path, directoryHint: .isDirectory)))
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        try controller.load(context)
        let started = expectation(description: "background started")
        started.isInverted = true
        await fulfillment(of: [started], timeout: 2)

        let replied = expectation(description: "reply")
        reporter.expectation = replied
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let page = WKWebView(frame: window.contentLayoutRect, configuration: try XCTUnwrap(context.webViewConfiguration))
        window.contentView = page
        page.load(URLRequest(url: context.baseURL.appending(path: "page.html")))
        await fulfillment(of: [replied], timeout: 10)
        XCTAssertEqual(reporter.reports.first?["reply"] as? String, "pong")
        try controller.unload(context)
    }

    /// The web platform layer's ReadableStream.from, run where WebKit's own is removed, as on macOS 26.
    func testReadableStreamFromFollowsTheStreamsSpec() async throws {
        let page = WKWebView()
        page.loadHTMLString("<title>streams</title>", baseURL: URL(string: "https://example.test/"))
        while page.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await page.evaluateJavaScript("delete ReadableStream.from; "
            + CompatibilityScripts.source(of: ["readable-stream-from"], replacing: [:]))
        let json = try await page.callAsyncJavaScript("""
            const read = async stream => {
              const reader = stream.getReader(), values = [];
              for (;;) { const { done, value } = await reader.read(); if (done) return values; values.push(value); }
            };
            async function* letters() { yield 'a'; yield 'b'; }
            let returned;
            const endless = { [Symbol.asyncIterator]: () => ({
              next: async () => ({ done: false, value: 1 }),
              return: async reason => { returned = reason; return { done: true }; },
            }) };
            await ReadableStream.from(endless).cancel('stop');
            let notIterable;
            try { ReadableStream.from(5); } catch (error) { notIterable = error.constructor.name; }
            return JSON.stringify({
              filledIn: !String(ReadableStream.from).includes('[native code]'),
              sync: await read(ReadableStream.from([1, Promise.resolve(2), 3])),
              async: await read(ReadableStream.from(letters())),
              returned, notIterable,
            });
            """, contentWorld: .page) as? String
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(json).utf8)) as? [String: Any])
        XCTAssertEqual(result["filledIn"] as? Bool, true)
        XCTAssertEqual(result["sync"] as? [Int], [1, 2, 3], "A sync iterable's values are awaited")
        XCTAssertEqual(result["async"] as? [String], ["a", "b"])
        XCTAssertEqual(result["returned"] as? String, "stop", "Cancelling calls the iterator's return()")
        XCTAssertEqual(result["notIterable"] as? String, "TypeError")
    }
}
