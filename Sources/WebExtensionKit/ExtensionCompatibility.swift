// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import WebKit

/// Makes an unpacked extension written for Chrome run on WebKit. `prepare(original:into:browserName:)` writes a
/// patched copy that a browser loads with `WKWebExtension(resourceBaseURL:)`, leaving the original as installed:
/// - `ExtensionGlobals.js` runs first in the background, every extension page and every content script, and
///   `ChromeCompatibility.js` follows it in the background and pages.
/// - The manifest loses what WebKit rejects but Chrome accepts: match patterns WebKit can't parse (which make WebKit
///   drop the whole entry), commands without a description, and the same content script file listed for one page
///   twice (Chrome injects it once).
/// - A classic service worker fails `importScripts` of a missing file before WebKit tries to load it, because
///   WebKit runs queued promise jobs during `importScripts`, which Chrome doesn't.
public enum ExtensionCompatibility {
    public enum Error: LocalizedError, Equatable, Sendable {
        case unreadableManifest
        case nameTaken(String)
        case unreadablePage(String)
        case pathOutsideExtension(String)

        public var errorDescription: String? {
            switch self {
            case .pathOutsideExtension(let path): "The extension names a file outside itself: \(path)."
            case .unreadableManifest: "The extension’s manifest.json couldn’t be read."
            case .nameTaken(let path): "The extension already has a file at \(path), which the browser needs."
            case .unreadablePage(let path): "The extension page \(path) isn’t UTF-8 text."
            }
        }
    }

    public static let folder = "_wek"
    public static let globalsPath = "\(folder)/globals.js"
    public static let scriptPath = "\(folder)/chrome-compat.js"
    public static let workerName = "wek-background.js"
    static let stampPath = "\(folder)/stamp"
    /// The manifest key that marks a patched copy and records what the patch added.
    static let markerKey = "webextensionkit"

    /// Makes `destination` a patched copy of the unpatched extension at `original`. Call it each time the browser
    /// loads the extension and keep the original as installed, so every change to WebExtensionKit reaches
    /// extensions already installed. It does nothing when `destination` already holds the same extension patched by
    /// the same WebExtensionKit for the same browser; otherwise it replaces it with an APFS clone of `original`.
    public static func prepare(original: URL, into destination: URL, browserName: String) throws {
        let files = FileManager.default
        let stamp = try self.stamp(of: original, browserName: browserName)
        let stampURL = destination.appending(path: stampPath)
        if let existing = try? String(contentsOf: stampURL, encoding: .utf8), existing == stamp { return }
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: original, to: destination)
        try install(in: destination, browserName: browserName)
        try Data(stamp.utf8).write(to: stampURL)
    }

    /// Patches the unpacked extension at `root` (the folder holding manifest.json) in place. `browserName` is how
    /// the browser is named in the errors extensions see for APIs it doesn't support. Prefer `prepare`, which keeps
    /// the original untouched.
    public static func install(in root: URL, browserName: String) throws {
        let files = FileManager.default
        let manifestURL = root.appending(component: "manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL),
                                                              options: .json5Allowed) as? [String: Any] else {
            throw Error.unreadableManifest
        }
        let scriptFolder = root.appending(component: folder)
        guard !files.fileExists(atPath: scriptFolder.path) else { throw Error.nameTaken(folder) }
        try files.createDirectory(at: scriptFolder, withIntermediateDirectories: false)

        let permissions = Set((manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? []))
        try Data(globals.replacingOccurrences(of: "__CHROME_MEMBERS__", with: ChromeAPIs.membersJSON(for: permissions))
            .replacingOccurrences(of: "__HOST_APP_ID__", with: ExtensionHostBridge.applicationID).utf8)
            .write(to: root.appending(path: globalsPath))
        try Data(script
            .replacingOccurrences(of: "__BROWSER_NAME__", with: browserName.replacingOccurrences(of: "'", with: "’"))
            .replacingOccurrences(of: "__HOST_APP_ID__", with: ExtensionHostBridge.applicationID)
            .replacingOccurrences(of: "__GLOBALS_PATH__", with: globalsPath).utf8)
            .write(to: root.appending(path: scriptPath))

        // ChromeCompatibility.js reaches ExtensionHostBridge over native messaging. The marker records what the
        // patch added, so a browser shows the user only what the extension itself asks for.
        var declared = manifest["permissions"] as? [String] ?? []
        let added = declared.contains("nativeMessaging") ? [] : ["nativeMessaging"]
        declared += added
        manifest["permissions"] = declared
        manifest[markerKey] = ["addedPermissions": added]
        if var background = manifest["background"] as? [String: Any] {
            if let worker = background["service_worker"] as? String {
                background["service_worker"] = try wrapWorker(worker, isModule: background["type"] as? String == "module", in: root)
            }
            if let scripts = background["scripts"] as? [String] {
                background["scripts"] = [globalsPath, scriptPath] + scripts
            }
            manifest["background"] = background
        }
        ManifestFixes.dropInvalidMatchPatterns(in: &manifest)
        ManifestFixes.dropRepeatedContentScripts(in: &manifest)
        if let contentScripts = manifest["content_scripts"] as? [[String: Any]] {
            manifest["content_scripts"] = contentScripts.map { entry in
                guard let scripts = entry["js"] as? [String], !scripts.isEmpty, (entry["world"] as? String) != "MAIN" else { return entry }
                var entry = entry
                entry["js"] = [globalsPath] + scripts
                return entry
            }
        }
        ManifestFixes.describeCommands(in: &manifest)
        let sandboxed = Set(((manifest["sandbox"] as? [String: Any])?["pages"] as? [String] ?? []).map(normalized))
        try addScriptTags(toPagesIn: root, skipping: sandboxed)
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: manifestURL)
    }

    /// Whether `webExtension` was loaded from a copy `install` patched. Safari web extensions from app bundles aren't.
    public static func isPatched(_ webExtension: WKWebExtension) -> Bool {
        webExtension.manifest[markerKey] is [String: Any]
    }

    /// The permissions `webExtension` asks for, without those `install` added for WebExtensionKit's own use: what a
    /// browser shows the user and keeps grants for.
    @MainActor
    public static func requestedPermissions(of webExtension: WKWebExtension) -> Set<WKWebExtension.Permission> {
        let added = ((webExtension.manifest[markerKey] as? [String: Any])?["addedPermissions"] as? [String] ?? [])
            .map(WKWebExtension.Permission.init(rawValue:))
        return webExtension.requestedPermissions.subtracting(added)
    }

    /// `page` with WebExtensionKit's scripts as the first thing in its head, ahead of the page's own scripts.
    public static func withScriptTag(_ page: String) -> String {
        let tag = [globalsPath, scriptPath].map { "<script src=\"/\($0)\"></script>" }.joined()
        // After the doctype at the latest, so the page keeps standards mode.
        for opening in ["<head(\\s[^>]*)?>", "<html(\\s[^>]*)?>", "<!doctype[^>]*>"] {
            if let open = page.range(of: opening, options: [.regularExpression, .caseInsensitive]) {
                return page.replacingCharacters(in: open, with: page[open] + tag)
            }
        }
        return tag + page
    }

    // MARK: Stamp

    /// Names one patched copy: the original's files (paths, sizes and modification dates), this WebExtensionKit's
    /// scripts and the browser name. Any change to them makes `prepare` patch a fresh copy.
    static func stamp(of original: URL, browserName: String) throws -> String {
        var hash = SHA256()
        // The leading number stands for `install`'s Swift side: bump it whenever `install` writes something different.
        hash.update(data: Data("4|\(browserName)|".utf8))
        hash.update(data: Data(globals.utf8))
        hash.update(data: Data(script.utf8))
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let base = original.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(at: original, includingPropertiesForKeys: keys) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: original.path])
        }
        var lines: [String] = []
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(base.count))
            lines.append("\(path)|\(values.fileSize ?? 0)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)")
        }
        for line in lines.sorted() { hash.update(data: Data((line + "\n").utf8)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Background worker

    /// The loader that runs WebExtensionKit's scripts and then `worker`, placed beside `worker` so its relative
    /// URLs (`importScripts`, `fetch`, `self.location`) resolve as before. Returns the loader's path.
    private static func wrapWorker(_ worker: String, isModule: Bool, in root: URL) throws -> String {
        let path = normalized(worker)
        guard !path.split(separator: "/").contains("..") else { throw Error.pathOutsideExtension(worker) }
        let directory = (path as NSString).deletingLastPathComponent
        let loaderPath = directory.isEmpty ? workerName : "\(directory)/\(workerName)"
        guard !FileManager.default.fileExists(atPath: root.appending(path: loaderPath).path) else {
            throw Error.nameTaken(loaderPath)
        }
        let paths = try [globalsPath, scriptPath, path].map { try jsString("/\($0)") }
        let loader: String
        if isModule {
            loader = paths.map { "import \($0);\n" }.joined()
        } else {
            let scripts = try jsString(scriptFiles(in: root).sorted().joined(separator: "\n"))
            loader = """
                importScripts(\(paths[0]), \(paths[1]));
                // WebKit runs queued promise jobs inside importScripts; Chrome doesn't. A script that probes for an
                // optional file (Tampermonkey's importScripts("/test.js")) then sees its startup turn end early, so
                // a file the extension doesn't have fails here, as in Chrome, without reaching WebKit.
                (() => {
                  const files = new Set(\(scripts).split('\\n'));
                  const load = self.importScripts.bind(self);
                  self.importScripts = (...urls) => {
                    for (const url of urls) {
                      const resolved = new URL(url, self.location.href);
                      if (resolved.origin === self.location.origin && !files.has(decodeURIComponent(resolved.pathname.slice(1)))) {
                        throw new DOMException(`Failed to execute 'importScripts' on 'WorkerGlobalScope': The script at '${resolved.href}' failed to load.`, 'NetworkError');
                      }
                    }
                    return load(...urls);
                  };
                })();
                importScripts(\(paths[2]));

                """
        }
        try Data(loader.utf8).write(to: root.appending(path: loaderPath))
        return loaderPath
    }

    /// The extension's script files, relative to `root`.
    private static func scriptFiles(in root: URL) -> [String] {
        let base = root.standardizedFileURL.path + "/"
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { item in
            guard let url = item as? URL, ["js", "mjs", "cjs"].contains(url.pathExtension.lowercased()) else { return nil }
            return String(url.standardizedFileURL.path.dropFirst(base.count))
        }
    }

    // MARK: Pages

    private static func addScriptTags(toPagesIn root: URL, skipping sandboxed: Set<String>) throws {
        let base = root.standardizedFileURL.path + "/"
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walker where ["html", "htm"].contains(url.pathExtension.lowercased()) {
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count))
            guard !sandboxed.contains(relative) else { continue }
            guard let page = try? String(contentsOf: url, encoding: .utf8) else { throw Error.unreadablePage(relative) }
            try Data(withScriptTag(page).utf8).write(to: url)
        }
    }

    private static func jsString(_ text: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(text), as: UTF8.self)
    }

    static func normalized(_ path: String) -> String {
        var path = path
        while path.hasPrefix("/") || path.hasPrefix("./") { path.removeFirst(path.hasPrefix("/") ? 1 : 2) }
        return path
    }

    private static let script = resource("ChromeCompatibility")
        .replacingOccurrences(of: "__CHROME_VERSION__", with: ChromeWebStore.chromeVersion)
    private static let globals = resource("ExtensionGlobals")

    private static func resource(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            fatalError("\(name).js is missing from WebExtensionKit's bundle")
        }
        return source
    }
}
