// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// The calls the browser answers through `ExtensionHost`: its notifications, sign-in, bookmarks, history,
/// downloads, sessions, browsing data and extensions.
extension ExtensionHostBridge {
    func browser(_ method: String, _ params: [String: Any], _ context: WKWebExtensionContext) async throws -> Any {
        let namespace = String(method.prefix(while: { $0 != "." }))
        let permission = namespace == "topSites" ? "topSites" : namespace
        try requirePermission(permission, in: context)
        switch method {
        // MARK: notifications
        case "notifications.create":
            let id = (params["notificationId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            return try await requireHost(method).createNotification(id: id, options: notificationOptions(params["options"]), for: context)
        case "notifications.update":
            guard let id = params["notificationId"] as? String, !id.isEmpty else {
                throw ExtensionHostError.invalidArguments("notifications.update() requires a notificationId.")
            }
            return try await requireHost(method).updateNotification(id: id, options: notificationOptions(params["options"]), for: context)
        case "notifications.clear":
            guard let host, let id = params["notificationId"] as? String else { return false }
            return try await host.clearNotification(id: id, for: context)
        case "notifications.getAll":
            guard let host else { return [String: Bool]() }
            return Dictionary(uniqueKeysWithValues: try await host.allNotifications(for: context).map { ($0, true) })
        case "notifications.getPermissionLevel":
            guard let host else { return "denied" }
            return await host.notificationPermissionLevel(for: context)

        // MARK: identity
        case "identity.launchWebAuthFlow":
            guard let raw = params["url"] as? String, let url = URL(string: raw) else {
                throw ExtensionHostError.invalidArguments("identity.launchWebAuthFlow() requires a valid url.")
            }
            let prefix = "https://\(context.uniqueIdentifier).chromiumapp.org/"
            return try await requireHost(method).launchWebAuthFlow(url: url, interactive: params["interactive"] as? Bool ?? false,
                                                                   callbackURLPrefix: prefix, for: context).absoluteString

        // MARK: bookmarks
        case "bookmarks.getTree":
            return try await requireHost(method).bookmarkTree(for: context).map(\.dictionary)
        case "bookmarks.get", "bookmarks.getSubTree":
            let ids = Set(params["ids"] as? [String] ?? [])
            let found = ExtensionBookmarkNode.find(ids, in: try await requireHost(method).bookmarkTree(for: context))
            guard found.count == ids.count else { throw ExtensionHostError.notFound("Can't find bookmark for id.") }
            return (method == "bookmarks.get" ? found.map(\.withoutChildren) : found).map(\.dictionary)
        case "bookmarks.getChildren":
            guard let id = params["id"] as? String,
                  let node = ExtensionBookmarkNode.find([id], in: try await requireHost(method).bookmarkTree(for: context)).first else {
                throw ExtensionHostError.notFound("Can't find bookmark for id.")
            }
            return (node.children ?? []).map(\.withoutChildren.dictionary)
        case "bookmarks.getRecent":
            let count = max(1, params["numberOfItems"] as? Int ?? 10)
            let all = ExtensionBookmarkNode.flatten(try await requireHost(method).bookmarkTree(for: context)).filter { $0.url != nil }
            return all.sorted { ($0.dateAdded ?? 0) > ($1.dateAdded ?? 0) }.prefix(count).map(\.withoutChildren.dictionary)
        case "bookmarks.search":
            return try await requireHost(method).searchBookmarks(query: params["query"] as? String ?? "", for: context).map(\.dictionary)
        case "bookmarks.create":
            return try await requireHost(method).createBookmark(parentID: params["parentId"] as? String, title: params["title"] as? String ?? "",
                                                                url: params["url"] as? String, for: context).dictionary
        case "bookmarks.update":
            guard let id = params["id"] as? String else { throw ExtensionHostError.invalidArguments("bookmarks.update() requires an id.") }
            return try await requireHost(method).updateBookmark(id: id, title: params["title"] as? String, url: params["url"] as? String,
                                                                for: context).dictionary
        case "bookmarks.move":
            guard let id = params["id"] as? String else { throw ExtensionHostError.invalidArguments("bookmarks.move() requires an id.") }
            return try await requireHost(method).moveBookmark(id: id, parentID: params["parentId"] as? String, index: params["index"] as? Int,
                                                              for: context).dictionary
        case "bookmarks.remove", "bookmarks.removeTree":
            guard let id = params["id"] as? String else { throw ExtensionHostError.invalidArguments("\(method)() requires an id.") }
            try await requireHost(method).removeBookmark(id: id, for: context)
            return NSNull()

        // MARK: history and top sites
        case "history.search":
            let start = (params["startTime"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            let end = (params["endTime"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            return try await requireHost(method).searchHistory(text: params["text"] as? String ?? "", startTime: start, endTime: end,
                                                               maxResults: max(1, min(1000, params["maxResults"] as? Int ?? 100)),
                                                               for: context).map(\.dictionary)
        case "history.deleteUrl":
            guard let raw = params["url"] as? String, let url = URL(string: raw) else {
                throw ExtensionHostError.invalidArguments("history.deleteUrl() requires a valid url.")
            }
            try await requireHost(method).deleteHistoryURL(url, for: context)
            return NSNull()
        case "history.deleteRange":
            guard let start = params["startTime"] as? Double, let end = params["endTime"] as? Double else {
                throw ExtensionHostError.invalidArguments("history.deleteRange() requires startTime and endTime.")
            }
            try await requireHost(method).deleteHistory(from: Date(timeIntervalSince1970: start / 1000),
                                                        to: Date(timeIntervalSince1970: end / 1000), for: context)
            return NSNull()
        case "history.deleteAll":
            try await requireHost(method).deleteAllHistory(for: context)
            return NSNull()
        case "topSites.get":
            return try await requireHost(method).topSites(for: context).map(\.dictionary)

        // MARK: downloads
        case "downloads.search":
            let query = (params["query"] as? [String])?.joined(separator: " ")
            return try await requireHost(method).downloads(query: query, limit: max(1, min(1000, params["limit"] as? Int ?? 100)),
                                                           for: context).map(\.dictionary)
        case "downloads.download":
            guard let raw = params["url"] as? String, let url = URL(string: raw) else {
                throw ExtensionHostError.invalidArguments("downloads.download() requires a valid url.")
            }
            return try await requireHost(method).startDownload(url: url, filename: params["filename"] as? String, for: context)

        // MARK: sessions
        case "sessions.getRecentlyClosed":
            return try await requireHost(method).recentlyClosedSessions(maxResults: max(1, min(25, params["maxResults"] as? Int ?? 25)),
                                                                        for: context).map(\.dictionary)
        case "sessions.restore":
            guard let restored = try await requireHost(method).restoreSession(id: params["sessionId"] as? String, for: context) else {
                throw ExtensionHostError.notFound("No recently closed session to restore.")
            }
            return restored.dictionary

        // MARK: browsingData
        case "browsingData.remove":
            let since = (params["since"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil } ?? .distantPast
            try await requireHost(method).removeBrowsingData(since: since, types: Set(params["types"] as? [String] ?? []), for: context)
            return NSNull()

        // MARK: management
        case "management.getAll":
            return try await requireHost(method).installedExtensions(for: context).map(\.dictionary)
        case "management.get":
            guard let id = params["id"] as? String else { throw ExtensionHostError.invalidArguments("management.get() requires an id.") }
            guard let found = try await requireHost(method).installedExtensions(for: context).first(where: { $0.id == id }) else {
                throw ExtensionHostError.notFound("No such extension.")
            }
            return found.dictionary
        case "management.setEnabled":
            guard let id = params["id"] as? String, let enabled = params["enabled"] as? Bool else {
                throw ExtensionHostError.invalidArguments("management.setEnabled() requires id and enabled.")
            }
            try await requireHost(method).setExtensionEnabled(id: id, enabled: enabled, for: context)
            return NSNull()
        case "management.uninstall":
            guard let id = params["id"] as? String else { throw ExtensionHostError.invalidArguments("management.uninstall() requires an id.") }
            try await requireHost(method).uninstallExtension(id: id, for: context)
            return NSNull()

        default:
            throw ExtensionHostError.unsupported(method)
        }
    }

    private func notificationOptions(_ value: Any?) -> ExtensionNotificationOptions {
        let options = value as? [String: Any] ?? [:]
        return ExtensionNotificationOptions(
            title: options["title"] as? String ?? "", message: options["message"] as? String ?? "", iconURL: options["iconUrl"] as? String,
            contextMessage: options["contextMessage"] as? String,
            buttons: (options["buttons"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String },
            requireInteraction: options["requireInteraction"] as? Bool ?? false, silent: options["silent"] as? Bool ?? false,
            progress: options["progress"] as? Int)
    }
}

extension ExtensionBookmarkNode {
    var withoutChildren: ExtensionBookmarkNode {
        ExtensionBookmarkNode(id: id, parentID: parentID, index: index, title: title, url: url, dateAdded: dateAdded, children: nil)
    }

    static func flatten(_ nodes: [ExtensionBookmarkNode]) -> [ExtensionBookmarkNode] {
        nodes.flatMap { [$0] + flatten($0.children ?? []) }
    }

    static func find(_ ids: Set<String>, in nodes: [ExtensionBookmarkNode]) -> [ExtensionBookmarkNode] {
        flatten(nodes).filter { ids.contains($0.id) }
    }
}
