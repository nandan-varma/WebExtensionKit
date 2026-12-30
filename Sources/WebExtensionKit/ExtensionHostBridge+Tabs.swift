// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// A side panel's options: the page it shows and whether it may show.
struct SidePanelOptions {
    var path: String?
    var enabled: Bool
}

/// What `chrome.sidePanel` set for one extension.
struct SidePanelState {
    var defaults: SidePanelOptions
    var tabs: [ObjectIdentifier: (tab: WeakTab, options: SidePanelOptions)] = [:]
    var opensOnActionClick = false
}

struct WeakTab {
    weak var tab: (any WKWebExtensionTab)?
}

/// Calls that name tabs and windows. JavaScript and the bridge share no tab or window IDs, so a call names a window
/// by its index in `windows.getAll()` (the order of `context.openWindows`) and a tab by its index in its window.
extension ExtensionHostBridge {
    func tabs(_ method: String, _ params: [String: Any], _ context: WKWebExtensionContext) async throws -> Any {
        switch method {
        // MARK: tabs
        case "tabs.group":
            let host = try requireHost(method)
            let tabs = try (params["tabs"] as? [Any] ?? []).map { try tab(at: $0, in: context) }
            guard !tabs.isEmpty else { throw ExtensionHostError.invalidArguments("tabs.group() requires at least one tab.") }
            return try await host.groupTabs(tabs, into: params["groupId"] as? Int, in: try window(at: params["window"], in: context), for: context)
        case "tabs.ungroup":
            let tabs = try (params["tabs"] as? [Any] ?? []).map { try tab(at: $0, in: context) }
            try await requireHost(method).ungroupTabs(tabs, for: context)
            return NSNull()

        // MARK: tabGroups
        case "tabGroups.get":
            try requirePermission("tabGroups", in: context)
            guard let id = params["groupId"] as? Int,
                  let group = try await requireHost(method).tabGroups(for: context).first(where: { $0.group.id == id })?.group else {
                throw ExtensionHostError.notFound("No group with id: \(params["groupId"] ?? "").")
            }
            return dictionary(for: group, in: context)
        case "tabGroups.query":
            try requirePermission("tabGroups", in: context)
            let window = try self.window(at: params["window"], in: context)
            let title = params["title"] as? String
            return try await requireHost(method).tabGroups(for: context).map(\.group).filter { group in
                (params["collapsed"] as? Bool).map { $0 == group.collapsed } ?? true
                    && (params["color"] as? String).map { $0 == group.color } ?? true
                    && title.map { matches(group.title, pattern: $0) } ?? true
                    && window.map { $0 === group.window } ?? true
            }.map { dictionary(for: $0, in: context) }
        case "tabGroups.update":
            try requirePermission("tabGroups", in: context)
            guard let id = params["groupId"] as? Int else { throw ExtensionHostError.invalidArguments("tabGroups.update() requires a groupId.") }
            let host = try requireHost(method)
            try await host.updateTabGroup(id: id, changes: ExtensionTabGroupChanges(title: params["title"] as? String, color: params["color"] as? String,
                                                                                     collapsed: params["collapsed"] as? Bool), for: context)
            return try await group(id, from: host, in: context)
        case "tabGroups.move":
            try requirePermission("tabGroups", in: context)
            guard let id = params["groupId"] as? Int else { throw ExtensionHostError.invalidArguments("tabGroups.move() requires a groupId.") }
            let host = try requireHost(method)
            try await host.moveTabGroup(id: id, to: try window(at: params["window"], in: context), at: params["index"] as? Int ?? -1, for: context)
            return try await group(id, from: host, in: context)

        // MARK: sidePanel
        case "sidePanel.setOptions":
            try requirePermission("sidePanel", in: context)
            var state = sidePanel(for: context)
            if let position = params["tab"] {
                let tab = try tab(at: position, in: context)
                var options = state.tabs[ObjectIdentifier(tab)]?.options ?? state.defaults
                if let path = params["path"] as? String { options.path = path }
                if let enabled = params["enabled"] as? Bool { options.enabled = enabled }
                state.tabs[ObjectIdentifier(tab)] = (WeakTab(tab: tab), options)
            } else {
                if let path = params["path"] as? String { state.defaults.path = path }
                if let enabled = params["enabled"] as? Bool { state.defaults.enabled = enabled }
            }
            sidePanels[ObjectIdentifier(context)] = state
            return NSNull()
        case "sidePanel.getOptions":
            try requirePermission("sidePanel", in: context)
            let tab = try params["tab"].map { try self.tab(at: $0, in: context) }
            let options = sidePanelOptions(for: tab, in: context)
            var result: [String: Any] = ["enabled": options.enabled]
            if let path = options.path { result["path"] = path }
            return result
        case "sidePanel.setPanelBehavior":
            try requirePermission("sidePanel", in: context)
            var state = sidePanel(for: context)
            if let opens = params["openPanelOnActionClick"] as? Bool { state.opensOnActionClick = opens }
            sidePanels[ObjectIdentifier(context)] = state
            return NSNull()
        case "sidePanel.getPanelBehavior":
            try requirePermission("sidePanel", in: context)
            return ["openPanelOnActionClick": sidePanel(for: context).opensOnActionClick]
        case "sidePanel.open":
            try requirePermission("sidePanel", in: context)
            let tab = try params["tab"].map { try self.tab(at: $0, in: context) }
            guard let window = try window(at: params["window"], in: context) ?? tab?.window?(for: context) ?? context.focusedWindow else {
                throw ExtensionHostError.notFound("No window to open the side panel in.")
            }
            try await openSidePanel(for: tab ?? window.activeTab?(for: context), in: window, context: context)
            return NSNull()
        case "sidePanel.close":
            try requirePermission("sidePanel", in: context)
            let tab = try params["tab"].map { try self.tab(at: $0, in: context) }
            guard let window = try window(at: params["window"], in: context) ?? tab?.window?(for: context) ?? context.focusedWindow else {
                throw ExtensionHostError.notFound("No window to close the side panel in.")
            }
            try await requireHost(method).closeSidePanel(in: window, context: context)
            send("sidePanel.onClosed", arguments: [["windowId": -1, "path": ""]], to: context)
            return NSNull()

        default:
            throw ExtensionHostError.unsupported(method)
        }
    }

    // MARK: Side panel for the browser

    /// The page the extension's side panel shows for `tab` (its default page when nil), or nil when it has none or
    /// turned it off. Use it to show the panel, and `opensSidePanelOnActionClick(for:)` to know whether a click on
    /// the extension's toolbar button should open it.
    public func sidePanelURL(for tab: (any WKWebExtensionTab)?, in context: WKWebExtensionContext) -> URL? {
        let options = sidePanelOptions(for: tab, in: context)
        guard options.enabled, let path = options.path, !path.isEmpty else { return nil }
        return context.baseURL.appending(path: ExtensionCompatibility.normalized(path))
    }

    /// Whether the extension asked (`sidePanel.setPanelBehavior`) for its toolbar button to open its side panel.
    public func opensSidePanelOnActionClick(for context: WKWebExtensionContext) -> Bool {
        sidePanel(for: context).opensOnActionClick
    }

    /// Opens the extension's side panel for `tab` in `window` through the browser and tells the extension.
    public func openSidePanel(for tab: (any WKWebExtensionTab)?, in window: any WKWebExtensionWindow,
                              context: WKWebExtensionContext) async throws {
        guard let url = sidePanelURL(for: tab, in: context) else {
            throw ExtensionHostError.failed("No active side panel for the tab.")
        }
        try await requireHost("sidePanel.open").openSidePanel(url, in: window, for: tab, context: context)
        let path = String(url.path().drop { $0 == "/" })
        send("sidePanel.onOpened", arguments: [["windowId": -1, "path": path]], to: context)
    }

    private func sidePanel(for context: WKWebExtensionContext) -> SidePanelState {
        if let state = sidePanels[ObjectIdentifier(context)] { return state }
        let path = (context.webExtension.manifest["side_panel"] as? [String: Any])?["default_path"] as? String
        return SidePanelState(defaults: SidePanelOptions(path: path, enabled: true))
    }

    private func sidePanelOptions(for tab: (any WKWebExtensionTab)?, in context: WKWebExtensionContext) -> SidePanelOptions {
        let state = sidePanel(for: context)
        guard let tab, let entry = state.tabs[ObjectIdentifier(tab)], entry.tab.tab != nil else { return state.defaults }
        return entry.options
    }

    // MARK: Positions

    /// The tab at `position` (`{ window, index, url }` from `Resources/Chrome/positions.js`).
    func tab(at position: Any, in context: WKWebExtensionContext) throws -> any WKWebExtensionTab {
        guard let position = position as? [String: Any], let windowIndex = position["window"] as? Int, let index = position["index"] as? Int else {
            throw ExtensionHostError.invalidArguments("Invalid tab.")
        }
        let windows = context.openWindows
        guard windows.indices.contains(windowIndex) else { throw ExtensionHostError.notFound("No tab with that id.") }
        let tabs = windows[windowIndex].tabs?(for: context) ?? []
        guard tabs.indices.contains(index) else { throw ExtensionHostError.notFound("No tab with that id.") }
        let tab = tabs[index]
        if let url = position["url"] as? String, !url.isEmpty, let actual = tab.url?(for: context)?.absoluteString, actual != url {
            throw ExtensionHostError.failed("The tab moved while the call was made.")
        }
        return tab
    }

    /// The window at index `value` in `context.openWindows`, or nil when `value` names none.
    func window(at value: Any?, in context: WKWebExtensionContext) throws -> (any WKWebExtensionWindow)? {
        guard let index = value as? Int else { return nil }
        let windows = context.openWindows
        guard windows.indices.contains(index) else { throw ExtensionHostError.notFound("No window with that id.") }
        return windows[index]
    }

    func windowIndex(of window: (any WKWebExtensionWindow)?, in context: WKWebExtensionContext) -> Int {
        guard let window else { return -1 }
        return context.openWindows.firstIndex { $0 === window } ?? -1
    }

    // MARK: Groups

    private func group(_ id: Int, from host: any ExtensionHost, in context: WKWebExtensionContext) async throws -> [String: Any] {
        guard let group = try await host.tabGroups(for: context).first(where: { $0.group.id == id })?.group else {
            throw ExtensionHostError.notFound("No group with id: \(id).")
        }
        return dictionary(for: group, in: context)
    }

    private func dictionary(for group: ExtensionTabGroup, in context: WKWebExtensionContext) -> [String: Any] {
        ["id": group.id, "title": group.title, "color": group.color, "collapsed": group.collapsed,
         "window": windowIndex(of: group.window, in: context)]
    }

    /// Chrome's title patterns: `*` matches any run of characters.
    private func matches(_ title: String, pattern: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*", with: ".*")
        return title.range(of: "^\(escaped)$", options: [.regularExpression, .caseInsensitive]) != nil
    }
}
