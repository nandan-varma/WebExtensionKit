// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Adds WebExtensionKit's scripts to an unpacked extension so code written for Chrome runs on WebKit.
/// `ExtensionGlobals.js` loads first in the background, every extension page and every content script, and
/// `ChromeCompatibility.js` follows it in the background and pages. Run it on a copy of the extension that
/// the browser will load, never on the user's own folder.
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

    /// Patches the unpacked extension at `root` (the folder holding manifest.json). `browserName` is how the
    /// browser is named in the errors extensions see for APIs it doesn't support.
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
        try Data(script
            .replacingOccurrences(of: "__BROWSER_NAME__", with: browserName)
            .replacingOccurrences(of: "__HOST_APP_ID__", with: ExtensionHostBridge.applicationID).utf8)
            .write(to: root.appending(path: scriptPath))
        try Data(globals.utf8).write(to: root.appending(path: globalsPath))

        // Add nativeMessaging to the patched copy so ChromeCompatibility.js can reach ExtensionHostBridge (`wek.host`).
        var permissions = manifest["permissions"] as? [String] ?? []
        if !permissions.contains("nativeMessaging") {
            permissions.append("nativeMessaging")
            manifest["permissions"] = permissions
        }

        if var background = manifest["background"] as? [String: Any] {
            if let worker = background["service_worker"] as? String {
                background["service_worker"] = try wrapWorker(worker, isModule: background["type"] as? String == "module", in: root)
            }
            if let scripts = background["scripts"] as? [String] {
                background["scripts"] = [globalsPath, scriptPath] + scripts
            }
            manifest["background"] = background
        }
        if let contentScripts = manifest["content_scripts"] as? [[String: Any]] {
            manifest["content_scripts"] = contentScripts.map { entry in
                guard let scripts = entry["js"] as? [String] else { return entry }
                var entry = entry
                entry["js"] = [globalsPath] + scripts
                return entry
            }
        }
        // Chrome accepts commands entries without a description (such as `"_execute_action": {}`), while WebKit
        // rejects them as invalid manifest entries. Fill in a description so the extension loads cleanly.
        if var commands = manifest["commands"] as? [String: Any] {
            let defaultName = (manifest["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Activate extension"
            for (name, value) in commands {
                guard var entry = value as? [String: Any] else { continue }
                let description = (entry["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if description.isEmpty {
                    let isAction = name == "_execute_action" || name == "_execute_browser_action" || name == "_execute_page_action"
                    entry["description"] = isAction ? defaultName : name
                    commands[name] = entry
                }
            }
            manifest["commands"] = commands
        }
        let sandboxed = Set(((manifest["sandbox"] as? [String: Any])?["pages"] as? [String] ?? []).map(normalized))
        try addScriptTag(toPagesIn: root, skipping: sandboxed)
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: manifestURL)
    }

    /// The permissions declared in the unpatched manifest at `root` (before `install` adds `nativeMessaging` for the bridge).
    public static func declaredPermissions(in root: URL) -> Set<String> {
        let manifestURL = root.appending(component: "manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else {
            return []
        }
        let required = manifest["permissions"] as? [String] ?? []
        let optional = manifest["optional_permissions"] as? [String] ?? []
        return Set(required + optional)
    }

    /// Makes `destination` a patched copy of the unpatched extension at `original`, replacing what was there.
    /// Keep the original as installed and call this each time the browser loads the extension: every change to
    /// WebExtensionKit then reaches extensions already installed. The copy is an APFS clone, so it is cheap.
    public static func prepare(original: URL, into destination: URL, browserName: String) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: original, to: destination)
        try install(in: destination, browserName: browserName)
    }

    /// The loader that runs the compatibility script and then `worker`, placed beside `worker` so its relative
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
        let loader = isModule
            ? paths.map { "import \($0);\n" }.joined()
            : "importScripts(\(paths.joined(separator: ", ")));\n"
        try Data(loader.utf8).write(to: root.appending(path: loaderPath))
        return loaderPath
    }

    private static func addScriptTag(toPagesIn root: URL, skipping sandboxed: Set<String>) throws {
        let rootPath = root.standardizedFileURL.path + "/"
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walker where ["html", "htm"].contains(url.pathExtension.lowercased()) {
            let relative = String(url.standardizedFileURL.path.dropFirst(rootPath.count))
            guard !sandboxed.contains(relative) else { continue }
            guard let page = try? String(contentsOf: url, encoding: .utf8) else { throw Error.unreadablePage(relative) }
            try Data(withScriptTag(page).utf8).write(to: url)
        }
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

    private static func jsString(_ text: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(text), as: UTF8.self)
    }

    private static func normalized(_ path: String) -> String {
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
