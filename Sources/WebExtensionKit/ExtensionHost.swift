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

public struct ExtensionNotificationOptions: Sendable {
    public let title: String
    public let message: String
    public let iconURL: String?

    public init(title: String, message: String, iconURL: String? = nil) {
        self.title = title
        self.message = message
        self.iconURL = iconURL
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

/// Browser-provided capabilities reached by `ExtensionHostBridge` for Chrome APIs that WebKit doesn't provide.
/// Every method has a default implementation that reports `.unsupported`, so hosts only implement what they support.
@MainActor
public protocol ExtensionHost: AnyObject {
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

    // MARK: History & Top Sites
    func searchHistory(text: String, startTime: Date?, endTime: Date?, maxResults: Int,
                       for context: WKWebExtensionContext) async throws -> [ExtensionHistoryItem]
    func deleteHistoryURL(_ url: URL, for context: WKWebExtensionContext) async throws
    func deleteAllHistory(for context: WKWebExtensionContext) async throws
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
}

public extension ExtensionHost {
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
}
