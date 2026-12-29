// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import NaturalLanguage
import WebKit

/// Routes calls from `ChromeCompatibility.js` over WebKit's native messaging channel (`wek.host`) to macOS
/// system services (offscreen documents, `idle`, `power`, `system.*`, `i18n.detectLanguage`) and to the
/// browser's `ExtensionHost` (notifications, auth flow, bookmarks, history, downloads, sessions, management).
@MainActor
public final class ExtensionHostBridge {
    /// Reserved native messaging application ID intercepted before real native hosts.
    public nonisolated static let applicationID = "wek.host"

    public weak var host: (any ExtensionHost)?

    private struct OffscreenDocument {
        let webView: WKWebView
        let url: URL
    }

    private var offscreenDocuments: [String: OffscreenDocument] = [:]
    private var powerAssertions: [String: IOPMAssertionID] = [:]

    public init(host: (any ExtensionHost)? = nil) {
        self.host = host
    }

    /// Releases any offscreen documents and power assertions owned by `context` (call when unloading an extension).
    public func cleanup(for context: WKWebExtensionContext) {
        let key = context.uniqueIdentifier
        offscreenDocuments.removeValue(forKey: key)
        releasePowerAssertion(for: key)
    }

    /// Handles a `webExtensionController(_:sendMessage:toApplicationWithIdentifier:for:replyHandler:)` call.
    /// Returns `true` if `applicationIdentifier == Self.applicationID` (meaning the bridge owns the reply).
    public func handle(message: Any, applicationIdentifier: String?, for context: WKWebExtensionContext,
                       replyHandler: @escaping (Any?, (any Error)?) -> Void) -> Bool {
        guard applicationIdentifier == Self.applicationID else { return false }
        guard let payload = message as? [String: Any], let method = payload["method"] as? String else {
            replyHandler(["error": "Invalid host bridge call."], nil)
            return true
        }
        let params = payload["params"] as? [String: Any] ?? [:]
        Task { @MainActor in
            do {
                let value = try await dispatch(method: method, params: params, context: context)
                replyHandler(["value": value], nil)
            } catch {
                replyHandler(["error": error.localizedDescription], nil)
            }
        }
        return true
    }

    // MARK: Permission checks

    private func declaredPermissions(in context: WKWebExtensionContext) -> Set<String> {
        let manifest = context.webExtension.manifest
        let required = manifest["permissions"] as? [String] ?? []
        let optional = manifest["optional_permissions"] as? [String] ?? []
        return Set(required + optional)
    }

    private func requirePermission(_ permission: String, in context: WKWebExtensionContext) throws {
        guard declaredPermissions(in: context).contains(permission) else {
            throw ExtensionHostError.permissionDenied(permission)
        }
    }

    // MARK: Dispatch

    private func dispatch(method: String, params: [String: Any], context: WKWebExtensionContext) async throws -> Any {
        switch method {
        // MARK: Offscreen documents (built-in)
        case "offscreen.hasDocument":
            try requirePermission("offscreen", in: context)
            return offscreenDocuments[context.uniqueIdentifier] != nil

        case "offscreen.createDocument":
            try requirePermission("offscreen", in: context)
            guard let rawURL = params["url"] as? String, !rawURL.isEmpty else {
                throw ExtensionHostError.invalidArguments("offscreen.createDocument() requires a url.")
            }
            let key = context.uniqueIdentifier
            guard offscreenDocuments[key] == nil else {
                throw ExtensionHostError.failed("Only a single offscreen document may be created.")
            }
            guard let config = context.webViewConfiguration else {
                throw ExtensionHostError.failed("Extension web view configuration isn’t available.")
            }
            let targetURL: URL
            if rawURL.contains("://"), let parsed = URL(string: rawURL) {
                targetURL = parsed
            } else {
                let clean = rawURL.hasPrefix("/") ? String(rawURL.dropFirst()) : rawURL
                targetURL = context.baseURL.appending(path: clean)
            }
            let webView = WKWebView(frame: .zero, configuration: config)
            webView.load(URLRequest(url: targetURL))
            offscreenDocuments[key] = OffscreenDocument(webView: webView, url: targetURL)
            return NSNull()

        case "offscreen.closeDocument":
            try requirePermission("offscreen", in: context)
            let key = context.uniqueIdentifier
            guard offscreenDocuments.removeValue(forKey: key) != nil else {
                throw ExtensionHostError.notFound("No current offscreen document.")
            }
            return NSNull()

        // MARK: runtime.getContexts (built-in)
        case "runtime.getContexts":
            let filterTypes = Set(params["contextTypes"] as? [String] ?? [])
            var contexts: [[String: Any]] = []
            if filterTypes.isEmpty || filterTypes.contains("OFFSCREEN_DOCUMENT"),
               let doc = offscreenDocuments[context.uniqueIdentifier] {
                contexts.append([
                    "contextType": "OFFSCREEN_DOCUMENT",
                    "contextId": "offscreen-\(context.uniqueIdentifier)",
                    "documentId": "offscreen-\(context.uniqueIdentifier)",
                    "documentOrigin": context.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                    "documentUrl": doc.url.absoluteString,
                    "incognito": false,
                    "tabId": -1,
                    "windowId": -1,
                    "frameId": 0,
                ])
            }
            if filterTypes.isEmpty || filterTypes.contains("BACKGROUND") {
                contexts.append([
                    "contextType": "BACKGROUND",
                    "contextId": "background-\(context.uniqueIdentifier)",
                    "incognito": false,
                    "tabId": -1,
                    "windowId": -1,
                    "frameId": -1,
                ])
            }
            return contexts

        // MARK: i18n.detectLanguage (built-in via NaturalLanguage)
        case "i18n.detectLanguage":
            let text = params["text"] as? String ?? ""
            return detectLanguage(text)

        // MARK: idle (built-in via CoreGraphics)
        case "idle.queryState":
            try requirePermission("idle", in: context)
            let threshold = max(15, params["detectionIntervalInSeconds"] as? Int ?? 60)
            let anyInput = CGEventType(rawValue: ~0) ?? .mouseMoved
            let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            return idleSeconds >= Double(threshold) ? "idle" : "active"

        // MARK: power (built-in via IOKit)
        case "power.requestKeepAwake":
            try requirePermission("power", in: context)
            let level = params["level"] as? String ?? "system"
            requestPowerAssertion(for: context.uniqueIdentifier, display: level == "display")
            return NSNull()

        case "power.releaseKeepAwake":
            try requirePermission("power", in: context)
            releasePowerAssertion(for: context.uniqueIdentifier)
            return NSNull()

        // MARK: system.* (built-in)
        case "system.cpu.getInfo":
            try requirePermission("system.cpu", in: context)
            return cpuInfo()

        case "system.memory.getInfo":
            try requirePermission("system.memory", in: context)
            return memoryInfo()

        case "system.display.getInfo":
            try requirePermission("system.display", in: context)
            return displayInfo()

        case "system.storage.getInfo":
            try requirePermission("system.storage", in: context)
            return storageInfo()

        // MARK: Notifications (host)
        case "notifications.create":
            try requirePermission("notifications", in: context)
            guard let host else { throw ExtensionHostError.unsupported("notifications.create") }
            let id = (params["notificationId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            let options = notificationOptions(from: params["options"] as? [String: Any] ?? [:])
            return try await host.createNotification(id: id, options: options, for: context)

        case "notifications.update":
            try requirePermission("notifications", in: context)
            guard let host else { throw ExtensionHostError.unsupported("notifications.update") }
            guard let id = params["notificationId"] as? String, !id.isEmpty else {
                throw ExtensionHostError.invalidArguments("notifications.update() requires a notificationId.")
            }
            let options = notificationOptions(from: params["options"] as? [String: Any] ?? [:])
            return try await host.updateNotification(id: id, options: options, for: context)

        case "notifications.clear":
            try requirePermission("notifications", in: context)
            guard let host, let id = params["notificationId"] as? String else { return false }
            return try await host.clearNotification(id: id, for: context)

        case "notifications.getAll":
            try requirePermission("notifications", in: context)
            guard let host else { return [String: Bool]() }
            let ids = try await host.allNotifications(for: context)
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, true) })

        case "notifications.getPermissionLevel":
            try requirePermission("notifications", in: context)
            guard let host else { return "denied" }
            return await host.notificationPermissionLevel(for: context)

        // MARK: Identity (host)
        case "identity.launchWebAuthFlow":
            try requirePermission("identity", in: context)
            guard let host else { throw ExtensionHostError.unsupported("identity.launchWebAuthFlow") }
            guard let raw = params["url"] as? String, let url = URL(string: raw) else {
                throw ExtensionHostError.invalidArguments("identity.launchWebAuthFlow() requires a valid url.")
            }
            let interactive = params["interactive"] as? Bool ?? false
            let prefix = "https://\(context.uniqueIdentifier).chromiumapp.org/"
            return try await host.launchWebAuthFlow(url: url, interactive: interactive, callbackURLPrefix: prefix,
                                                    for: context).absoluteString

        // MARK: Bookmarks (host)
        case "bookmarks.getTree":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported("bookmarks.getTree") }
            return try await host.bookmarkTree(for: context).map(\.dictionary)

        case "bookmarks.get", "bookmarks.getSubTree":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let ids = Set(params["ids"] as? [String] ?? [])
            let tree = try await host.bookmarkTree(for: context)
            return findBookmarks(ids: ids, in: tree).map(\.dictionary)

        case "bookmarks.getChildren":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let id = params["id"] as? String else { return [[String: Any]]() }
            let tree = try await host.bookmarkTree(for: context)
            return (findBookmarks(ids: [id], in: tree).first?.children ?? []).map(\.dictionary)

        case "bookmarks.search":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let query = params["query"] as? String ?? ""
            return try await host.searchBookmarks(query: query, for: context).map(\.dictionary)

        case "bookmarks.create":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let title = params["title"] as? String ?? ""
            let url = params["url"] as? String
            let parentID = params["parentId"] as? String
            return try await host.createBookmark(parentID: parentID, title: title, url: url, for: context).dictionary

        case "bookmarks.update":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let id = params["id"] as? String else {
                throw ExtensionHostError.invalidArguments("bookmarks.update() requires an id.")
            }
            return try await host.updateBookmark(id: id, title: params["title"] as? String,
                                                 url: params["url"] as? String, for: context).dictionary

        case "bookmarks.remove", "bookmarks.removeTree":
            try requirePermission("bookmarks", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let id = params["id"] as? String else {
                throw ExtensionHostError.invalidArguments("\(method)() requires an id.")
            }
            try await host.removeBookmark(id: id, for: context)
            return NSNull()

        // MARK: History & Top Sites (host)
        case "history.search":
            try requirePermission("history", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let text = params["text"] as? String ?? ""
            let start = (params["startTime"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            let end = (params["endTime"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            let maxResults = max(1, min(1000, params["maxResults"] as? Int ?? 100))
            return try await host.searchHistory(text: text, startTime: start, endTime: end, maxResults: maxResults,
                                                for: context).map(\.dictionary)

        case "history.deleteUrl":
            try requirePermission("history", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let raw = params["url"] as? String, let url = URL(string: raw) else {
                throw ExtensionHostError.invalidArguments("history.deleteUrl() requires a valid url.")
            }
            try await host.deleteHistoryURL(url, for: context)
            return NSNull()

        case "history.deleteAll":
            try requirePermission("history", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            try await host.deleteAllHistory(for: context)
            return NSNull()

        case "topSites.get":
            try requirePermission("topSites", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            return try await host.topSites(for: context).map(\.dictionary)

        // MARK: Downloads (host)
        case "downloads.search":
            try requirePermission("downloads", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let query = (params["query"] as? [String])?.joined(separator: " ")
            let limit = max(1, min(1000, params["limit"] as? Int ?? 100))
            return try await host.downloads(query: query, limit: limit, for: context).map(\.dictionary)

        case "downloads.download":
            try requirePermission("downloads", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let raw = params["url"] as? String, let url = URL(string: raw) else {
                throw ExtensionHostError.invalidArguments("downloads.download() requires a valid url.")
            }
            return try await host.startDownload(url: url, filename: params["filename"] as? String, for: context)

        // MARK: Sessions (host)
        case "sessions.getRecentlyClosed":
            try requirePermission("sessions", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let maxResults = max(1, min(25, params["maxResults"] as? Int ?? 25))
            return try await host.recentlyClosedSessions(maxResults: maxResults, for: context).map(\.dictionary)

        case "sessions.restore":
            try requirePermission("sessions", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let restored = try await host.restoreSession(id: params["sessionId"] as? String, for: context) else {
                throw ExtensionHostError.notFound("No recently closed session to restore.")
            }
            return restored.dictionary

        // MARK: Browsing Data (host)
        case "browsingData.remove":
            try requirePermission("browsingData", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            let sinceMs = params["since"] as? Double ?? 0
            let since = sinceMs > 0 ? Date(timeIntervalSince1970: sinceMs / 1000) : .distantPast
            let types = Set(params["types"] as? [String] ?? [])
            try await host.removeBrowsingData(since: since, types: types, for: context)
            return NSNull()

        // MARK: Management (host)
        case "management.getAll":
            try requirePermission("management", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            return try await host.installedExtensions(for: context).map(\.dictionary)

        case "management.get":
            try requirePermission("management", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let id = params["id"] as? String else {
                throw ExtensionHostError.invalidArguments("management.get() requires an id.")
            }
            guard let found = try await host.installedExtensions(for: context).first(where: { $0.id == id }) else {
                throw ExtensionHostError.notFound("No such extension.")
            }
            return found.dictionary

        case "management.setEnabled":
            try requirePermission("management", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let id = params["id"] as? String, let enabled = params["enabled"] as? Bool else {
                throw ExtensionHostError.invalidArguments("management.setEnabled() requires id and enabled.")
            }
            try await host.setExtensionEnabled(id: id, enabled: enabled, for: context)
            return NSNull()

        case "management.uninstall":
            try requirePermission("management", in: context)
            guard let host else { throw ExtensionHostError.unsupported(method) }
            guard let id = params["id"] as? String else {
                throw ExtensionHostError.invalidArguments("management.uninstall() requires an id.")
            }
            try await host.uninstallExtension(id: id, for: context)
            return NSNull()

        default:
            throw ExtensionHostError.unsupported(method)
        }
    }

    // MARK: Built-in system helpers

    private func notificationOptions(from dict: [String: Any]) -> ExtensionNotificationOptions {
        ExtensionNotificationOptions(
            title: dict["title"] as? String ?? "",
            message: dict["message"] as? String ?? "",
            iconURL: dict["iconUrl"] as? String
        )
    }

    private func detectLanguage(_ text: String) -> [String: Any] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
            .sorted { $0.value > $1.value }
        let languages: [[String: Any]] = hypotheses.map { lang, prob in
            ["language": lang.rawValue, "percentage": Int((prob * 100).rounded())]
        }
        let reliable = (hypotheses.first?.value ?? 0) >= 0.5
        return ["isReliable": reliable, "languages": languages]
    }

    private func requestPowerAssertion(for key: String, display: Bool) {
        releasePowerAssertion(for: key)
        var assertionID: IOPMAssertionID = 0
        let type: CFString = display
            ? (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)
        let reason = "Web extension \(key) requested keep-awake" as CFString
        if IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &assertionID) == kIOReturnSuccess {
            powerAssertions[key] = assertionID
        }
    }

    private func releasePowerAssertion(for key: String) {
        if let id = powerAssertions.removeValue(forKey: key) {
            IOPMAssertionRelease(id)
        }
    }

    private func cpuInfo() -> [String: Any] {
        let count = ProcessInfo.processInfo.processorCount
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let processors: [[String: Any]] = (0..<count).map { _ in
            ["usage": ["user": 0, "kernel": 0, "idle": 0, "total": 0]]
        }
        return [
            "numOfProcessors": count,
            "archName": arch,
            "modelName": "Apple Silicon",
            "features": [String](),
            "processors": processors,
            "temperatures": [Double](),
        ]
    }

    private func memoryInfo() -> [String: Any] {
        let total = ProcessInfo.processInfo.physicalMemory
        return ["capacity": total, "availableCapacity": total / 2]
    }

    private func displayInfo() -> [[String: Any]] {
        let primary = NSScreen.screens.first
        return NSScreen.screens.enumerated().map { index, screen in
            let frame = screen.frame
            let visible = screen.visibleFrame
            return [
                "id": "\(index)",
                "name": screen.localizedName,
                "isPrimary": screen === primary,
                "isInternal": false,
                "isEnabled": true,
                "dpiX": Double(72 * screen.backingScaleFactor),
                "dpiY": Double(72 * screen.backingScaleFactor),
                "rotation": 0,
                "bounds": ["left": Int(frame.minX), "top": Int(frame.minY), "width": Int(frame.width), "height": Int(frame.height)],
                "workArea": ["left": Int(visible.minX), "top": Int(visible.minY), "width": Int(visible.width), "height": Int(visible.height)],
            ]
        }
    }

    private func storageInfo() -> [[String: Any]] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeIsRemovableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.enumerated().compactMap { index, url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return [
                "id": "\(index)",
                "name": values.volumeName ?? url.lastPathComponent,
                "type": (values.volumeIsRemovable == true) ? "removable" : "fixed",
                "capacity": values.volumeTotalCapacity ?? 0,
            ]
        }
    }

    private func findBookmarks(ids: Set<String>, in nodes: [ExtensionBookmarkNode]) -> [ExtensionBookmarkNode] {
        var result: [ExtensionBookmarkNode] = []
        for node in nodes {
            if ids.contains(node.id) { result.append(node) }
            if let children = node.children {
                result.append(contentsOf: findBookmarks(ids: ids, in: children))
            }
        }
        return result
    }
}
