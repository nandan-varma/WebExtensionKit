// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// Errors returned by `ExtensionHost` implementations to extension callers.
public enum ExtensionHostError: LocalizedError, Sendable {
    case unsupported(String)
    case permissionDenied(String)
    case invalidArguments(String)
    case notFound(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let api): "\(api) isn’t supported in this browser."
        case .permissionDenied(let permission): "The extension doesn’t have the “\(permission)” permission."
        case .invalidArguments(let detail): detail
        case .notFound(let detail): detail
        case .failed(let detail): detail
        }
    }
}

/// A notification an extension asked for with `chrome.notifications.create` or `update`.
public struct ExtensionNotificationOptions: Sendable {
    public let title: String
    public let message: String
    public let iconURL: String?
    public let contextMessage: String?
    /// Button titles, at most two in Chrome. A click on one is reported with
    /// `ExtensionHostBridge.send("notifications.onButtonClicked", arguments: [id, index], to:)`.
    public let buttons: [String]
    public let requireInteraction: Bool
    public let silent: Bool
    /// 0…100 for a progress notification.
    public let progress: Int?

    public init(title: String, message: String, iconURL: String? = nil, contextMessage: String? = nil, buttons: [String] = [],
                requireInteraction: Bool = false, silent: Bool = false, progress: Int? = nil) {
        self.title = title
        self.message = message
        self.iconURL = iconURL
        self.contextMessage = contextMessage
        self.buttons = buttons
        self.requireInteraction = requireInteraction
        self.silent = silent
        self.progress = progress
    }
}

public struct ExtensionBookmarkNode: Sendable {
    public let id: String
    public let parentID: String?
    public let index: Int?
    public let title: String
    public let url: String?
    public let dateAdded: Double?
    public let children: [ExtensionBookmarkNode]?

    public init(id: String, parentID: String? = nil, index: Int? = nil, title: String, url: String? = nil,
                dateAdded: Double? = nil, children: [ExtensionBookmarkNode]? = nil) {
        self.id = id
        self.parentID = parentID
        self.index = index
        self.title = title
        self.url = url
        self.dateAdded = dateAdded
        self.children = children
    }

    public var dictionary: [String: Any] {
        var dict: [String: Any] = ["id": id, "title": title]
        if let parentID { dict["parentId"] = parentID }
        if let index { dict["index"] = index }
        if let url { dict["url"] = url }
        if let dateAdded { dict["dateAdded"] = dateAdded }
        if let children { dict["children"] = children.map(\.dictionary) }
        return dict
    }
}

public struct ExtensionHistoryItem: Sendable {
    public let id: String
    public let url: String
    public let title: String
    public let lastVisitTime: Double
    public let visitCount: Int
    public let typedCount: Int

    public init(id: String, url: String, title: String, lastVisitTime: Double, visitCount: Int, typedCount: Int) {
        self.id = id
        self.url = url
        self.title = title
        self.lastVisitTime = lastVisitTime
        self.visitCount = visitCount
        self.typedCount = typedCount
    }

    public var dictionary: [String: Any] {
        [
            "id": id,
            "url": url,
            "title": title,
            "lastVisitTime": lastVisitTime,
            "visitCount": visitCount,
            "typedCount": typedCount,
        ]
    }
}

public struct ExtensionTopSite: Sendable {
    public let url: String
    public let title: String

    public init(url: String, title: String) {
        self.url = url
        self.title = title
    }

    public var dictionary: [String: Any] { ["url": url, "title": title] }
}

public struct ExtensionDownloadItem: Sendable {
    public let id: Int
    public let url: String
    public let filename: String
    public let state: String
    public let bytesReceived: Int64
    public let totalBytes: Int64
    public let startTime: String

    public init(id: Int, url: String, filename: String, state: String, bytesReceived: Int64, totalBytes: Int64,
                startTime: String) {
        self.id = id
        self.url = url
        self.filename = filename
        self.state = state
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
        self.startTime = startTime
    }

    public var dictionary: [String: Any] {
        [
            "id": id,
            "url": url,
            "filename": filename,
            "state": state,
            "bytesReceived": bytesReceived,
            "totalBytes": totalBytes,
            "startTime": startTime,
            "exists": FileManager.default.fileExists(atPath: filename),
            "danger": "safe",
            "incognito": false,
        ]
    }
}

public struct ExtensionClosedSession: Sendable {
    public let sessionID: String
    public let lastModified: Int
    public let tabTitle: String
    public let tabURL: String

    public init(sessionID: String, lastModified: Int, tabTitle: String, tabURL: String) {
        self.sessionID = sessionID
        self.lastModified = lastModified
        self.tabTitle = tabTitle
        self.tabURL = tabURL
    }

    public var dictionary: [String: Any] {
        [
            "lastModified": lastModified,
            "tab": [
                "sessionId": sessionID,
                "title": tabTitle,
                "url": tabURL,
            ],
        ]
    }
}

public struct ExtensionManagementInfo: Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let description: String
    public let enabled: Bool
    public let homepageURL: String
    public let optionsURL: String

    public init(id: String, name: String, version: String, description: String = "", enabled: Bool,
                homepageURL: String = "", optionsURL: String = "") {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.enabled = enabled
        self.homepageURL = homepageURL
        self.optionsURL = optionsURL
    }

    public var dictionary: [String: Any] {
        [
            "id": id,
            "name": name,
            "shortName": name,
            "description": description,
            "version": version,
            "enabled": enabled,
            "mayDisable": true,
            "installType": "normal",
            "type": "extension",
            "isApp": false,
            "offlineEnabled": false,
            "homepageUrl": homepageURL,
            "optionsUrl": optionsURL,
            "permissions": [String](),
            "hostPermissions": [String](),
            "icons": [[String: Any]](),
        ]
    }
}

/// A tab group, for `chrome.tabGroups`. Colors are Chrome's names: grey, blue, red, yellow, green, pink, purple,
/// cyan and orange.
public struct ExtensionTabGroup {
    public let id: Int
    public var title: String
    public var color: String
    public var collapsed: Bool
    /// The window holding the group's tabs.
    public weak var window: (any WKWebExtensionWindow)?

    public init(id: Int, title: String = "", color: String = "grey", collapsed: Bool = false, window: (any WKWebExtensionWindow)?) {
        self.id = id
        self.title = title
        self.color = color
        self.collapsed = collapsed
        self.window = window
    }
}

/// Changes to a tab group from `chrome.tabGroups.update`; nil leaves a property as it is.
public struct ExtensionTabGroupChanges: Sendable {
    public let title: String?
    public let color: String?
    public let collapsed: Bool?
}

/// Something an extension's background or one of its pages reported that its developer would see in Chrome's
/// console: an uncaught error, an unhandled promise rejection or a `console.error`.
public struct ExtensionDiagnostic: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case error, rejection, consoleError, consoleWarning
    }

    public let kind: Kind
    /// `background`, or the path of the extension page, such as `/popup.html`.
    public let location: String
    public let message: String

    public init(kind: Kind, location: String, message: String) {
        self.kind = kind
        self.location = location
        self.message = message
    }
}

/// Browser-provided capabilities reached by `ExtensionHostBridge` for Chrome APIs that WebKit doesn't provide.
/// Every method has a default implementation that reports `.unsupported`, so hosts only implement what they support.
@MainActor
public protocol ExtensionHost: AnyObject {
    // MARK: Tab groups
    /// Every tab group in the browser, with its tabs in order.
    func tabGroups(for context: WKWebExtensionContext) async throws -> [(group: ExtensionTabGroup, tabs: [any WKWebExtensionTab])]
    /// Adds `tabs` to the group `groupID`, or to a new group in `window` (the first tab's window when nil). Returns
    /// the group's ID.
    func groupTabs(_ tabs: [any WKWebExtensionTab], into groupID: Int?, in window: (any WKWebExtensionWindow)?,
                   for context: WKWebExtensionContext) async throws -> Int
    func ungroupTabs(_ tabs: [any WKWebExtensionTab], for context: WKWebExtensionContext) async throws
    func updateTabGroup(id: Int, changes: ExtensionTabGroupChanges, for context: WKWebExtensionContext) async throws
    /// Moves group `id` to `index` (-1 for the end) in `window` (its own window when nil).
    func moveTabGroup(id: Int, to window: (any WKWebExtensionWindow)?, at index: Int,
                      for context: WKWebExtensionContext) async throws

    // MARK: Side panel
    /// Shows the extension page `url` as the side panel of `window`, for `tab` when the panel is tab-specific.
    func openSidePanel(_ url: URL, in window: any WKWebExtensionWindow, for tab: (any WKWebExtensionTab)?,
                       context: WKWebExtensionContext) async throws
    func closeSidePanel(in window: any WKWebExtensionWindow, context: WKWebExtensionContext) async throws

    // MARK: Notifications
    func createNotification(id: String, options: ExtensionNotificationOptions,
                            for context: WKWebExtensionContext) async throws -> String
    func updateNotification(id: String, options: ExtensionNotificationOptions,
                            for context: WKWebExtensionContext) async throws -> Bool
    func clearNotification(id: String, for context: WKWebExtensionContext) async throws -> Bool
    func allNotifications(for context: WKWebExtensionContext) async throws -> [String]
    func notificationPermissionLevel(for context: WKWebExtensionContext) async -> String

    // MARK: Identity
    func launchWebAuthFlow(url: URL, interactive: Bool, callbackURLPrefix: String,
                           for context: WKWebExtensionContext) async throws -> URL

    // MARK: Bookmarks
    func bookmarkTree(for context: WKWebExtensionContext) async throws -> [ExtensionBookmarkNode]
    func searchBookmarks(query: String, for context: WKWebExtensionContext) async throws -> [ExtensionBookmarkNode]
    func createBookmark(parentID: String?, title: String, url: String?,
                        for context: WKWebExtensionContext) async throws -> ExtensionBookmarkNode
    func updateBookmark(id: String, title: String?, url: String?,
                        for context: WKWebExtensionContext) async throws -> ExtensionBookmarkNode
    func removeBookmark(id: String, for context: WKWebExtensionContext) async throws
    /// Moves bookmark `id` under `parentID` (its own parent when nil) at `index` (the end when nil).
    func moveBookmark(id: String, parentID: String?, index: Int?, for context: WKWebExtensionContext) async throws -> ExtensionBookmarkNode

    // MARK: History & Top Sites
    func searchHistory(text: String, startTime: Date?, endTime: Date?, maxResults: Int,
                       for context: WKWebExtensionContext) async throws -> [ExtensionHistoryItem]
    func deleteHistoryURL(_ url: URL, for context: WKWebExtensionContext) async throws
    func deleteAllHistory(for context: WKWebExtensionContext) async throws
    func deleteHistory(from start: Date, to end: Date, for context: WKWebExtensionContext) async throws
    func topSites(for context: WKWebExtensionContext) async throws -> [ExtensionTopSite]

    // MARK: Downloads
    func downloads(query: String?, limit: Int, for context: WKWebExtensionContext) async throws -> [ExtensionDownloadItem]
    func startDownload(url: URL, filename: String?, for context: WKWebExtensionContext) async throws -> Int

    // MARK: Sessions
    func recentlyClosedSessions(maxResults: Int,
                                for context: WKWebExtensionContext) async throws -> [ExtensionClosedSession]
    func restoreSession(id: String?, for context: WKWebExtensionContext) async throws -> ExtensionClosedSession?

    // MARK: Browsing Data
    func removeBrowsingData(since: Date, types: Set<String>, for context: WKWebExtensionContext) async throws

    // MARK: Management
    func installedExtensions(for context: WKWebExtensionContext) async throws -> [ExtensionManagementInfo]
    func setExtensionEnabled(id: String, enabled: Bool, for context: WKWebExtensionContext) async throws
    func uninstallExtension(id: String, for context: WKWebExtensionContext) async throws

    // MARK: Diagnostics
    /// An extension reported a diagnostic, after the bridge logged it. Show it where developers look, such as the
    /// extension's error list.
    func extensionContext(_ context: WKWebExtensionContext, didReport diagnostic: ExtensionDiagnostic)
}

public extension ExtensionHost {
    func tabGroups(for context: WKWebExtensionContext) async throws -> [(group: ExtensionTabGroup, tabs: [any WKWebExtensionTab])] { [] }
    func groupTabs(_ tabs: [any WKWebExtensionTab], into groupID: Int?, in window: (any WKWebExtensionWindow)?,
                   for context: WKWebExtensionContext) async throws -> Int {
        throw ExtensionHostError.unsupported("tabs.group")
    }
    func ungroupTabs(_ tabs: [any WKWebExtensionTab], for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("tabs.ungroup")
    }
    func updateTabGroup(id: Int, changes: ExtensionTabGroupChanges, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("tabGroups.update")
    }
    func moveTabGroup(id: Int, to window: (any WKWebExtensionWindow)?, at index: Int,
                      for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("tabGroups.move")
    }

    func openSidePanel(_ url: URL, in window: any WKWebExtensionWindow, for tab: (any WKWebExtensionTab)?,
                       context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("sidePanel.open")
    }
    func closeSidePanel(in window: any WKWebExtensionWindow, context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("sidePanel.close")
    }

    func createNotification(id: String, options: ExtensionNotificationOptions,
                            for context: WKWebExtensionContext) async throws -> String {
        throw ExtensionHostError.unsupported("notifications.create")
    }
    func updateNotification(id: String, options: ExtensionNotificationOptions,
                            for context: WKWebExtensionContext) async throws -> Bool {
        throw ExtensionHostError.unsupported("notifications.update")
    }
    func clearNotification(id: String, for context: WKWebExtensionContext) async throws -> Bool { false }
    func allNotifications(for context: WKWebExtensionContext) async throws -> [String] { [] }
    func notificationPermissionLevel(for context: WKWebExtensionContext) async -> String { "denied" }

    func launchWebAuthFlow(url: URL, interactive: Bool, callbackURLPrefix: String,
                           for context: WKWebExtensionContext) async throws -> URL {
        throw ExtensionHostError.unsupported("identity.launchWebAuthFlow")
    }

    func bookmarkTree(for context: WKWebExtensionContext) async throws -> [ExtensionBookmarkNode] {
        throw ExtensionHostError.unsupported("bookmarks.getTree")
    }
    func searchBookmarks(query: String, for context: WKWebExtensionContext) async throws -> [ExtensionBookmarkNode] {
        throw ExtensionHostError.unsupported("bookmarks.search")
    }
    func createBookmark(parentID: String?, title: String, url: String?,
                        for context: WKWebExtensionContext) async throws -> ExtensionBookmarkNode {
        throw ExtensionHostError.unsupported("bookmarks.create")
    }
    func updateBookmark(id: String, title: String?, url: String?,
                        for context: WKWebExtensionContext) async throws -> ExtensionBookmarkNode {
        throw ExtensionHostError.unsupported("bookmarks.update")
    }
    func removeBookmark(id: String, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("bookmarks.remove")
    }
    func moveBookmark(id: String, parentID: String?, index: Int?, for context: WKWebExtensionContext) async throws -> ExtensionBookmarkNode {
        throw ExtensionHostError.unsupported("bookmarks.move")
    }

    func searchHistory(text: String, startTime: Date?, endTime: Date?, maxResults: Int,
                       for context: WKWebExtensionContext) async throws -> [ExtensionHistoryItem] {
        throw ExtensionHostError.unsupported("history.search")
    }
    func deleteHistoryURL(_ url: URL, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("history.deleteUrl")
    }
    func deleteAllHistory(for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("history.deleteAll")
    }
    func deleteHistory(from start: Date, to end: Date, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("history.deleteRange")
    }
    func topSites(for context: WKWebExtensionContext) async throws -> [ExtensionTopSite] {
        throw ExtensionHostError.unsupported("topSites.get")
    }

    func downloads(query: String?, limit: Int, for context: WKWebExtensionContext) async throws -> [ExtensionDownloadItem] {
        throw ExtensionHostError.unsupported("downloads.search")
    }
    func startDownload(url: URL, filename: String?, for context: WKWebExtensionContext) async throws -> Int {
        throw ExtensionHostError.unsupported("downloads.download")
    }

    func recentlyClosedSessions(maxResults: Int,
                                for context: WKWebExtensionContext) async throws -> [ExtensionClosedSession] {
        throw ExtensionHostError.unsupported("sessions.getRecentlyClosed")
    }
    func restoreSession(id: String?, for context: WKWebExtensionContext) async throws -> ExtensionClosedSession? {
        throw ExtensionHostError.unsupported("sessions.restore")
    }

    func removeBrowsingData(since: Date, types: Set<String>, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("browsingData.remove")
    }

    func installedExtensions(for context: WKWebExtensionContext) async throws -> [ExtensionManagementInfo] {
        throw ExtensionHostError.unsupported("management.getAll")
    }
    func setExtensionEnabled(id: String, enabled: Bool, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("management.setEnabled")
    }
    func uninstallExtension(id: String, for context: WKWebExtensionContext) async throws {
        throw ExtensionHostError.unsupported("management.uninstall")
    }

    func extensionContext(_ context: WKWebExtensionContext, didReport diagnostic: ExtensionDiagnostic) {}
}
