// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Manifest entries Chrome accepts and WebKit rejects, rewritten so the extension loads as it does in Chrome.
enum ManifestFixes {
    // MARK: Match patterns

    /// A match pattern as WebKit's parser reads it (`WebExtensionMatchPattern`): `<all_urls>`, or a scheme WebKit
    /// knows, a host without a port, and a path.
    struct Pattern: Equatable {
        let scheme: String
        let host: String
        let path: String
        let all: Bool

        static let schemes: Set<String> = ["*", "http", "https", "file", "ftp"]

        /// Parses `text`, dropping a port WebKit can't parse (it then matches the host on any port). Nil when
        /// WebKit couldn't use the pattern at all.
        init?(_ text: String) {
            if text == "<all_urls>" { (scheme, host, path, all) = ("*", "*", "/*", true); return }
            guard let separator = text.range(of: "://") else { return nil }
            let scheme = String(text[..<separator.lowerBound]).lowercased()
            guard Self.schemes.contains(scheme) else { return nil }
            let rest = text[separator.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            var host = String(rest[..<slash]).lowercased()
            if let colon = host.lastIndex(of: ":"), !host.hasSuffix("]") { host = String(host[..<colon]) }
            if host.isEmpty, scheme != "file" { return nil }
            if host != "*" {
                let name = host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
                guard !name.contains("*"), !name.contains(":") || name.hasPrefix("[") else { return nil }
            }
            (self.scheme, self.host, self.path, all) = (scheme, host, String(rest[slash...]), false)
        }

        var text: String { all ? "<all_urls>" : "\(scheme)://\(host)\(path)" }

        /// Whether every URL `other` matches, this matches too.
        func covers(_ other: Pattern) -> Bool {
            if all { return true }
            if other.all { return false }
            let schemeCovers = scheme == other.scheme || (scheme == "*" && ["http", "https", "*"].contains(other.scheme))
            guard schemeCovers else { return false }
            let hostCovers: Bool = {
                if host == "*" { return true }
                if host == other.host { return true }
                guard host.hasPrefix("*.") else { return false }
                let suffix = String(host.dropFirst(2))
                let otherName = other.host.hasPrefix("*.") ? String(other.host.dropFirst(2)) : other.host
                return otherName == suffix || otherName.hasSuffix("." + suffix)
            }()
            guard hostCovers else { return false }
            if path == "/*" || path == other.path { return true }
            // A path ending in its only `*` covers every path that starts with what comes before it.
            guard let star = path.firstIndex(of: "*"), path.index(after: star) == path.endIndex else { return false }
            return other.path.hasPrefix(path[..<star])
        }
    }

    /// The patterns in `list` WebKit can use, rewritten where needed.
    static func usable(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.compactMap { Pattern($0)?.text }.filter { seen.insert($0).inserted }
    }

    /// Removes or rewrites match patterns WebKit rejects. WebKit drops a whole content script, web accessible
    /// resource or permission list for one pattern it can't parse; Chrome uses the rest.
    static func dropInvalidMatchPatterns(in manifest: inout [String: Any]) {
        for key in ["host_permissions", "optional_host_permissions"] {
            if let list = manifest[key] as? [String] { manifest[key] = usable(list) }
        }
        if (manifest["manifest_version"] as? Int ?? 2) < 3 {
            for key in ["permissions", "optional_permissions"] {
                guard let list = manifest[key] as? [String] else { continue }
                manifest[key] = list.compactMap { entry -> String? in
                    guard entry.contains("://") || entry == "<all_urls>" else { return entry }
                    return Pattern(entry)?.text
                }
            }
        }
        if let entries = manifest["content_scripts"] as? [[String: Any]] {
            manifest["content_scripts"] = entries.compactMap { entry -> [String: Any]? in
                var entry = entry
                let matches = usable(entry["matches"] as? [String] ?? [])
                guard !matches.isEmpty else { return nil }
                entry["matches"] = matches
                if let excluded = entry["exclude_matches"] as? [String] { entry["exclude_matches"] = usable(excluded) }
                return entry
            }
        }
        if let entries = manifest["web_accessible_resources"] as? [[String: Any]] {
            manifest["web_accessible_resources"] = entries.compactMap { entry -> [String: Any]? in
                var entry = entry
                if let resources = entry["resources"] as? [String] {
                    entry["resources"] = resources.map { $0.hasPrefix("/") ? String($0.drop { $0 == "/" }) : $0 }
                }
                if let matches = entry["matches"] as? [String] {
                    let usable = usable(matches)
                    if usable.isEmpty, entry["extension_ids"] == nil { return nil }
                    entry["matches"] = usable
                }
                return entry
            }
        }
        if var connectable = manifest["externally_connectable"] as? [String: Any], let matches = connectable["matches"] as? [String] {
            connectable["matches"] = usable(matches)
            manifest["externally_connectable"] = connectable
        }
    }

    // MARK: Content scripts

    private static let runOrder = ["document_start": 0, "document_end": 1, "document_idle": 2]

    /// Removes a content script file from an entry when an earlier entry already injects it into every frame the
    /// later one would, no later and in the same world. Chrome injects a file once per frame however many entries
    /// list it; WebKit runs it again, which redeclares its top-level `const`s and throws (AdBlock).
    static func dropRepeatedContentScripts(in manifest: inout [String: Any]) {
        guard var entries = manifest["content_scripts"] as? [[String: Any]], entries.count > 1 else { return }
        for later in entries.indices {
            guard var scripts = entries[later]["js"] as? [String] else { continue }
            scripts.removeAll { file in
                entries[..<later].contains { earlier in
                    (earlier["js"] as? [String] ?? []).contains(file) && covers(earlier, entries[later])
                }
            }
            entries[later]["js"] = scripts
        }
        manifest["content_scripts"] = entries.filter { entry in
            !((entry["js"] as? [String] ?? []).isEmpty && (entry["css"] as? [String] ?? []).isEmpty)
        }
    }

    /// Whether content script entry `earlier` runs in every frame `later` does, no later and in the same world.
    private static func covers(_ earlier: [String: Any], _ later: [String: Any]) -> Bool {
        guard (earlier["world"] as? String ?? "ISOLATED") == (later["world"] as? String ?? "ISOLATED"),
              runOrder[earlier["run_at"] as? String ?? "document_idle"] ?? 2 <= runOrder[later["run_at"] as? String ?? "document_idle"] ?? 2,
              (earlier["all_frames"] as? Bool ?? false) || !(later["all_frames"] as? Bool ?? false),
              (earlier["match_about_blank"] as? Bool ?? false) || !(later["match_about_blank"] as? Bool ?? false),
              (earlier["match_origin_as_fallback"] as? Bool ?? false) || !(later["match_origin_as_fallback"] as? Bool ?? false),
              ["exclude_matches", "include_globs", "exclude_globs"].allSatisfy({ (earlier[$0] as? [String] ?? []).isEmpty }) else {
            return false
        }
        let wide = (earlier["matches"] as? [String] ?? []).compactMap(Pattern.init)
        let narrow = (later["matches"] as? [String] ?? []).compactMap(Pattern.init)
        return !narrow.isEmpty && narrow.allSatisfy { pattern in wide.contains { $0.covers(pattern) } }
    }

    // MARK: Commands

    /// Chrome accepts commands without a description (`"_execute_action": {}`); WebKit rejects the entry.
    static func describeCommands(in manifest: inout [String: Any]) {
        guard var commands = manifest["commands"] as? [String: Any] else { return }
        let name = (manifest["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Activate extension"
        for (command, value) in commands {
            guard var entry = value as? [String: Any] else { continue }
            let description = (entry["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard description.isEmpty else { continue }
            let isAction = ["_execute_action", "_execute_browser_action", "_execute_page_action"].contains(command)
            entry["description"] = isAction ? name : command
            commands[command] = entry
        }
        manifest["commands"] = commands
    }
}
