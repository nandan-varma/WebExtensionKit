// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit
import XCTest
@testable import WebExtensionKit

@MainActor
final class ExtensionHostBridgeTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(component: "ExtensionHostBridgeTests-\(UUID().uuidString)")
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

    private final class FakeHost: ExtensionHost {
        var notifications: [String: ExtensionNotificationOptions] = [:]

        func createNotification(id: String, options: ExtensionNotificationOptions,
                                for context: WKWebExtensionContext) async throws -> String {
            notifications[id] = options
            return id
        }

        func allNotifications(for context: WKWebExtensionContext) async throws -> [String] {
            Array(notifications.keys)
        }

        func notificationPermissionLevel(for context: WKWebExtensionContext) async -> String {
            "granted"
        }

        func bookmarkTree(for context: WKWebExtensionContext) async throws -> [ExtensionBookmarkNode] {
            [ExtensionBookmarkNode(id: "0", title: "", children: [
                ExtensionBookmarkNode(id: "1", parentID: "0", index: 0, title: "Example", url: "https://example.com")
            ])]
        }

        func topSites(for context: WKWebExtensionContext) async throws -> [ExtensionTopSite] {
            [ExtensionTopSite(url: "https://example.com", title: "Example")]
        }
    }

    /// The browser's own delegate: it answers the native application "report", which the tests' extensions use.
    private final class Reporter: NSObject, WKWebExtensionControllerDelegate {
        var reports: [[String: Any]] = []
        var expectation: XCTestExpectation?

        func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                    toApplicationWithIdentifier applicationIdentifier: String?,
                                    for extensionContext: WKWebExtensionContext,
                                    replyHandler: @escaping (Any?, (any Error)?) -> Void) {
            guard applicationIdentifier == "report" else {
                return replyHandler(nil, NSError(domain: "Reporter", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refused by the browser."]))
            }
            if let report = message as? [String: Any] { reports.append(report) }
            expectation?.fulfill()
            replyHandler(nil, nil)
        }
    }

    /// Loads the extension at `root` through `support` and waits for `count` reports.
    private func run(_ support: ExtensionSupport, reports count: Int = 1) async throws -> [[String: Any]] {
        let reporter = Reporter()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        support.attach(controller, delegate: reporter)
        let patched = root.deletingLastPathComponent().appending(component: "\(root.lastPathComponent)-patched")
        defer { try? FileManager.default.removeItem(at: patched) }
        try support.prepare(original: root, into: patched)
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: URL(filePath: patched.path, directoryHint: .isDirectory)))
        let reported = expectation(description: "reports")
        reported.expectedFulfillmentCount = count
        reporter.expectation = reported
        try support.load(context, into: controller)
        await fulfillment(of: [reported], timeout: 15)
        try support.detach(controller)
        return reporter.reports
    }

    func testEmptyCommandsEntryGetsDescription() throws {
        try write(#"{"manifest_version":3,"name":"My Ext","version":"1","commands":{"_execute_action":{},"toggle":{"suggested_key":{"default":"Ctrl+Shift+Y"}}}}"#,
                  to: "manifest.json")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let data = try Data(contentsOf: root.appending(component: "manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let commands = try XCTUnwrap(manifest["commands"] as? [String: [String: Any]])
        XCTAssertEqual(commands["_execute_action"]?["description"] as? String, "My Ext")
        XCTAssertEqual(commands["toggle"]?["description"] as? String, "toggle")
    }

    func testRequestedPermissionsLeaveOutWhatThePatchAdded() async throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","permissions":["storage","tabs"]}"#, to: "manifest.json")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let patched = try await WKWebExtension(resourceBaseURL: root)
        XCTAssertTrue(ExtensionCompatibility.isPatched(patched))
        XCTAssertTrue(patched.requestedPermissions.contains(.nativeMessaging), "The bridge needs it")
        XCTAssertEqual(ExtensionCompatibility.requestedPermissions(of: patched), [.storage, .tabs])
    }

    func testRequestedPermissionsKeepNativeMessagingTheExtensionAsksFor() async throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","permissions":["nativeMessaging"]}"#, to: "manifest.json")
        try ExtensionCompatibility.install(in: root, browserName: "Test")
        let patched = try await WKWebExtension(resourceBaseURL: root)
        XCTAssertEqual(ExtensionCompatibility.requestedPermissions(of: patched), [.nativeMessaging])
    }

    func testHostBridgeAnswersBuiltInAndHostAPIs() async throws {
        try write(#"""
            {
              "manifest_version": 3,
              "name": "Bridge Test",
              "version": "1",
              "background": { "service_worker": "bg.js" },
              "permissions": ["notifications", "offscreen", "idle", "bookmarks", "topSites", "system.cpu", "permissions"],
              "commands": { "_execute_action": {} }
            }
            """#, to: "manifest.json")
        try write("<html><head></head><body><script>chrome.runtime.onMessage.addListener(m => Promise.resolve('from-offscreen:' + m));</script></body></html>",
                  to: "offscreen.html")
        try write("""
            (async () => {
              const lang = await chrome.i18n.detectLanguage('Hello world, this is English text for language detection.');
              const idle = await chrome.idle.queryState(60);
              const cpu = await chrome.system.cpu.getInfo();
              const cmds = await chrome.commands.getAll();
              const notifId = await chrome.notifications.create('n1', { type: 'basic', title: 'Hi', message: 'Body', iconUrl: '' });
              const tree = await chrome.bookmarks.getTree();
              const sites = await chrome.topSites.get();
              const hasBefore = await chrome.offscreen.hasDocument();
              await chrome.offscreen.createDocument({ url: 'offscreen.html', reasons: ['DOM_PARSER'], justification: 'test' });
              const hasAfter = await chrome.offscreen.hasDocument();
              const contexts = await chrome.runtime.getContexts({ contextTypes: ['OFFSCREEN_DOCUMENT'] });
              await chrome.offscreen.closeDocument();
              const hasClosed = await chrome.offscreen.hasDocument();
              const unknownPerm = await chrome.permissions.contains({ permissions: ['tabGroups'] });
              const bridgePerm = await chrome.permissions.contains({ permissions: ['notifications'] });
              chrome.runtime.sendNativeMessage('report', {
                lang: lang.languages?.[0]?.language ?? '',
                idle,
                cpus: cpu.numOfProcessors,
                cmdCount: cmds.length,
                notifId,
                bookmarkCount: tree.length,
                topSiteCount: sites.length,
                hasBefore,
                hasAfter,
                contextCount: contexts.length,
                hasClosed,
                unknownPerm,
                bridgePerm,
              });
            })().catch(e => chrome.runtime.sendNativeMessage('report', { error: String(e) }));
            """, to: "bg.js")
        let fakeHost = FakeHost()
        let reports = try await run(ExtensionSupport(browserName: "Test", host: fakeHost))
        let report = try XCTUnwrap(reports.first)
        XCTAssertNil(report["error"], "Unexpected error: \(report["error"] ?? "")")
        XCTAssertEqual(report["lang"] as? String, "en")
        XCTAssertTrue(["active", "idle"].contains(report["idle"] as? String ?? ""))
        XCTAssertGreaterThan(report["cpus"] as? Int ?? 0, 0)
        XCTAssertEqual(report["cmdCount"] as? Int, 1)
        XCTAssertEqual(report["notifId"] as? String, "n1")
        XCTAssertEqual(fakeHost.notifications["n1"]?.title, "Hi")
        XCTAssertEqual(report["bookmarkCount"] as? Int, 1)
        XCTAssertEqual(report["topSiteCount"] as? Int, 1)
        XCTAssertEqual(report["hasBefore"] as? Bool, false)
        XCTAssertEqual(report["hasAfter"] as? Bool, true)
        XCTAssertEqual(report["contextCount"] as? Int, 1)
        XCTAssertEqual(report["hasClosed"] as? Bool, false)
        XCTAssertEqual(report["unknownPerm"] as? Bool, false)
        XCTAssertEqual(report["bridgePerm"] as? Bool, true)
    }

    func testOtherNativeApplicationsGoToTheBrowsersDelegate() async throws {
        try write(#"{"manifest_version":3,"name":"A","version":"1","background":{"service_worker":"bg.js"},"permissions":["nativeMessaging"]}"#,
                  to: "manifest.json")
        try write("""
            chrome.runtime.sendNativeMessage('com.example.missing', {}).then(
              () => chrome.runtime.sendNativeMessage('report', { outcome: 'resolved' }),
              error => chrome.runtime.sendNativeMessage('report', { outcome: error.message }));
            """, to: "bg.js")
        let reports = try await run(ExtensionSupport(browserName: "Test"))
        // ExtensionSupport answers only wek.host; the browser's delegate answers the rest, here with a refusal.
        XCTAssertEqual(reports.first?["outcome"] as? String, "Invalid call to runtime.sendNativeMessage(). Refused by the browser.")
    }

    func testSafariExtensionAppsDiscovery() throws {
        let appsDir = root.appending(component: "Apps")
        let appex = appsDir.appending(components: "CoolApp.app", "Contents", "PlugIns", "CoolExt.appex", "Contents")
        try FileManager.default.createDirectory(at: appex, withIntermediateDirectories: true)
        let appContents = appsDir.appending(components: "CoolApp.app", "Contents")
        let appPlist: [String: Any] = ["CFBundleDisplayName": "Cool App"]
        let extPlist: [String: Any] = [
            "CFBundleIdentifier": "com.example.coolext",
            "CFBundleDisplayName": "Cool Safari Extension",
            "CFBundleShortVersionString": "2.1",
            "NSExtension": ["NSExtensionPointIdentifier": SafariExtensionApps.extensionPointIdentifier],
        ]
        try PropertyListSerialization.data(fromPropertyList: appPlist, format: .xml, options: 0)
            .write(to: appContents.appending(component: "Info.plist"))
        try PropertyListSerialization.data(fromPropertyList: extPlist, format: .xml, options: 0)
            .write(to: appex.appending(component: "Info.plist"))

        let found = SafariExtensionApps.discover(in: [appsDir])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.id, "com.example.coolext")
        XCTAssertEqual(found.first?.name, "Cool Safari Extension")
        XCTAssertEqual(found.first?.appName, "Cool App")
        XCTAssertEqual(found.first?.version, "2.1")
        XCTAssertNotNil(SafariExtensionApps.appExtensionURL(in: appsDir.appending(component: "CoolApp.app")))
    }
}
