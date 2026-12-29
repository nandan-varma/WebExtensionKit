// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A Safari Web Extension (`com.apple.Safari.web-extension`) bundled inside a Mac app.
public struct SafariExtensionApp: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let appName: String
    public let version: String
    public let appURL: URL
    public let appExtensionURL: URL

    public init(id: String, name: String, appName: String, version: String, appURL: URL, appExtensionURL: URL) {
        self.id = id
        self.name = name
        self.appName = appName
        self.version = version
        self.appURL = appURL
        self.appExtensionURL = appExtensionURL
    }
}

/// Discovers Safari Web Extension app bundles installed on the Mac.
public enum SafariExtensionApps {
    public static let extensionPointIdentifier = "com.apple.Safari.web-extension"

    public static var defaultDirectories: [URL] {
        [
            URL(filePath: "/Applications", directoryHint: .isDirectory),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory),
        ]
    }

    /// Lists Safari Web Extension apps found in `directories` (defaults to `/Applications` and `~/Applications`).
    public static func discover(in directories: [URL] = defaultDirectories) -> [SafariExtensionApp] {
        let files = FileManager.default
        var seen = Set<String>()
        var found: [SafariExtensionApp] = []

        for directory in directories {
            guard let items = try? files.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for appURL in items where appURL.pathExtension == "app" {
                for appexURL in appExtensions(inApp: appURL) {
                    guard let entry = makeEntry(appURL: appURL, appexURL: appexURL),
                          seen.insert(entry.id).inserted else { continue }
                    found.append(entry)
                }
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The first Safari Web Extension `.appex` at `url` (either the `.appex` itself or inside an `.app`'s PlugIns).
    public static func appExtensionURL(in url: URL) -> URL? {
        if url.pathExtension.lowercased() == "appex", isWebExtensionBundle(url) { return url }
        if url.pathExtension.lowercased() == "app" {
            let plugIns = url.appending(components: "Contents", "PlugIns")
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: plugIns, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { return nil }
            return items
                .filter { $0.pathExtension.lowercased() == "appex" && isWebExtensionBundle($0) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .first
        }
        return nil
    }

    private static func isWebExtensionBundle(_ appexURL: URL) -> Bool {
        if isSafariWebExtension(appexURL) { return true }
        return FileManager.default.fileExists(
            atPath: appexURL.appending(components: "Contents", "Resources", "manifest.json").path
        )
    }

    private static func appExtensions(inApp appURL: URL) -> [URL] {
        let plugIns = appURL.appending(components: "Contents", "PlugIns")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: plugIns,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items.filter { $0.pathExtension == "appex" && isSafariWebExtension($0) }
    }

    private static func isSafariWebExtension(_ appexURL: URL) -> Bool {
        guard let info = infoDictionary(of: appexURL),
              let ext = info["NSExtension"] as? [String: Any],
              let point = ext["NSExtensionPointIdentifier"] as? String else { return false }
        return point == extensionPointIdentifier
    }

    private static func makeEntry(appURL: URL, appexURL: URL) -> SafariExtensionApp? {
        guard let info = infoDictionary(of: appexURL) else { return nil }
        let appInfo = infoDictionary(of: appURL)
        let appName = (appInfo?["CFBundleDisplayName"] as? String)
            ?? (appInfo?["CFBundleName"] as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let name = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? appName
        let id = (info["CFBundleIdentifier"] as? String) ?? appexURL.path
        let version = (info["CFBundleShortVersionString"] as? String)
            ?? (info["CFBundleVersion"] as? String)
            ?? ""
        return SafariExtensionApp(id: id, name: name, appName: appName, version: version,
                                  appURL: appURL, appExtensionURL: appexURL)
    }

    private static func infoDictionary(of bundleURL: URL) -> [String: Any]? {
        let plistURL = bundleURL.appending(components: "Contents", "Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return dict
    }
}
