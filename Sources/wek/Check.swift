// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebExtensionKit
import WebKit

/// One `wek check` run: stage, patch, load and watch an extension, then report.
@MainActor
struct Check {
    let source: String
    let page: String?
    let seconds: Double

    /// Reports from the probe script, which runs first in the background and pages and forwards what it sees.
    private final class Reporter: NSObject, WKWebExtensionControllerDelegate {
        var events: [[String: Any]] = []

        func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                    toApplicationWithIdentifier applicationIdentifier: String?,
                                    for extensionContext: WKWebExtensionContext,
                                    replyHandler: @escaping (Any?, (any Error)?) -> Void) {
            if applicationIdentifier == Probe.applicationID, let event = message as? [String: Any] {
                events.append(event)
                replyHandler(nil, nil)
            } else {
                events.append(["kind": "nativeMessage", "application": applicationIdentifier ?? ""])
                replyHandler(nil, NSError(domain: "wek", code: 1, userInfo: [NSLocalizedDescriptionKey: "wek has no native hosts"]))
            }
        }
    }

    func run() async throws -> String {
        let root = try await stage()
        let id = try extensionID(of: root)
        try ExtensionCompatibility.install(in: root, browserName: "wek")
        try Probe.install(in: root)

        let controller = WKWebExtensionController(configuration: .init(identifier: UUID()))
        let reporter = Reporter()
        controller.delegate = reporter
        let webExtension = try await WKWebExtension(resourceBaseURL: URL(filePath: root.path, directoryHint: .isDirectory))
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = id
        for permission in webExtension.requestedPermissions.union(webExtension.optionalPermissions) {
            context.setPermissionStatus(.grantedExplicitly, for: permission)
        }
        for pattern in webExtension.allRequestedMatchPatterns.union(webExtension.optionalPermissionMatchPatterns) {
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        // Loads in a controller's first 5 seconds count as a browser launch, not an install.
        try await Task.sleep(for: .seconds(5.5))
        try controller.load(context)

        var window: NSWindow?
        if let page {
            try await Task.sleep(for: .seconds(1))
            let shown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled],
                                 backing: .buffered, defer: false)
            let webView = WKWebView(frame: shown.contentLayoutRect, configuration: context.webViewConfiguration!)
            shown.contentView = webView
            webView.load(URLRequest(url: context.baseURL.appending(path: page)))
            window = shown
        }
        try await Task.sleep(for: .seconds(seconds))
        _ = window

        let report: [String: Any] = [
            "id": id,
            "name": webExtension.displayName ?? "",
            "version": webExtension.version ?? "",
            "manifestErrors": webExtension.errors.map(\.localizedDescription),
            "contextErrors": context.errors.map(\.localizedDescription),
            "events": reporter.events,
        ]
        try? controller.unload(context)
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// A writable copy of the extension in a temporary folder.
    private func stage() async throws -> URL {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appending(component: "wek-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let root = staging.appending(component: "extension")
        if ChromeWebStore.isExtensionID(source) {
            let archive = staging.appending(component: "\(source).zip")
            try await ChromeWebStore.download(source).write(to: archive)
            try unzip(archive, to: root)
        } else {
            let url = URL(filePath: (source as NSString).expandingTildeInPath)
            if url.pathExtension == "zip" { try unzip(url, to: root) } else { try files.copyItem(at: url, to: root) }
        }
        return root
    }

    private func extensionID(of root: URL) throws -> String {
        if ChromeWebStore.isExtensionID(source) { return source }
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(component: "manifest.json")),
                                                        options: .json5Allowed) as? [String: Any]
        return try ChromeExtensionID.fromManifestKey(manifest?["key"]) ?? UUID().uuidString
    }

    private func unzip(_ archive: URL, to folder: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, folder.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "wek", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn’t unzip \(archive.lastPathComponent)"])
        }
    }
}
