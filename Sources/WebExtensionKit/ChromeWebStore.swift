// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The Chrome Web Store as Chrome uses it: extension pages name an extension by its ID, and Google's update
/// service hands out the current signed package (`CRXPackage`) for an ID and says when a newer one exists.
public enum ChromeWebStore {
    public enum Error: LocalizedError, Equatable, Sendable {
        case notAnExtension
        case unavailable(String)

        public var errorDescription: String? {
            switch self {
            case .notAnExtension: "That isn’t a Chrome Web Store extension link."
            case .unavailable(let id): "The Chrome Web Store has no package for extension \(id)."
            }
        }
    }

    /// The Chrome version the browser tells the store it is. Extensions declare a minimum Chrome version, and the
    /// store serves the newest build that version accepts.
    public static let chromeVersion = "143.0.0.0"
    /// The Chrome version store pages hear (`WebStorePage.js`). From 142.0.7430 the store offers installs only
    /// to a browser its server has validated as Chrome; to earlier versions it offers them by user agent.
    public static let storePageChromeVersion = "142.0.7429.0"
    public static let home = URL(string: "https://chromewebstore.google.com/")!
    private static let updateService = URL(string: "https://clients2.google.com/service/update2/crx")!

    /// Whether `string` is an extension ID: 32 letters a–p.
    public static func isExtensionID(_ string: String) -> Bool {
        string.count == 32 && string.unicodeScalars.allSatisfy { ("a"..."p").contains($0) }
    }

    /// The extension a store page shows: `chromewebstore.google.com/detail/<name>/<id>` (or the older
    /// `chrome.google.com/webstore/detail/…`).
    public static func extensionID(onPage url: URL) -> String? {
        guard url.scheme == "https", let host = url.host() else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        let detail: ArraySlice<String>
        switch host {
        case "chromewebstore.google.com": detail = path.drop { $0 != "detail" }.dropFirst()
        case "chrome.google.com" where path.first == "webstore": detail = path.dropFirst().drop { $0 != "detail" }.dropFirst()
        default: return nil
        }
        return detail.prefix(2).last.flatMap { isExtensionID($0) ? $0 : nil }
    }

    /// An extension ID typed or pasted: a store link or the bare ID.
    public static func extensionID(in input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isExtensionID(trimmed) { return trimmed }
        return URL(string: trimmed).flatMap(extensionID(onPage:))
    }

    /// The current package of extension `id`.
    public static func downloadURL(for id: String) -> URL {
        query(id: id, version: nil, redirect: true)
    }

    /// Asks whether a version newer than `version` of extension `id` exists.
    public static func updateCheckURL(for id: String, version: String) -> URL {
        query(id: id, version: version, redirect: false)
    }

    private static func query(id: String, version: String?, redirect: Bool) -> URL {
        // `x` is itself a query string, carried percent-encoded as one value of this one.
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let app = ["id=\(id)", version.map { "v=\($0)" }, "uc"].compactMap { $0 }.joined(separator: "&")
        let parameters = [redirect ? "response=redirect" : nil, "prodversion=\(chromeVersion)", "acceptformat=crx3",
                          "x=\(app.addingPercentEncoding(withAllowedCharacters: unreserved) ?? app)"]
        return URL(string: updateService.absoluteString + "?" + parameters.compactMap { $0 }.joined(separator: "&"))!
    }

    /// The version the update service offers for `id`, or nil when the installed one is current.
    public static func offeredVersion(in response: Data, for id: String) throws -> String? {
        let parser = UpdateResponseParser(id: id)
        let xml = XMLParser(data: response)
        xml.delegate = parser
        guard xml.parse(), let status = parser.status else { throw Error.unavailable(id) }
        switch status {
        case "ok": return parser.version
        case "noupdate": return nil
        default: throw Error.unavailable(id)
        }
    }

    /// Downloads and verifies the current package of extension `id`, returning its ZIP archive.
    public static func download(_ id: String, session: URLSession = .shared) async throws -> Data {
        let (data, response) = try await session.data(from: downloadURL(for: id))
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { throw Error.unavailable(id) }
        return try CRXPackage.archive(from: data, extensionID: id)
    }

    /// Asks the update service about extension `id` at `version`; nil means it's current.
    public static func availableUpdate(for id: String, version: String, session: URLSession = .shared) async throws -> String? {
        let (data, response) = try await session.data(from: updateCheckURL(for: id, version: version))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Error.unavailable(id) }
        return try offeredVersion(in: data, for: id)
    }

    /// Reads `<app appid="…"><updatecheck status="ok|noupdate" version="…"/></app>` from a gupdate response.
    private final class UpdateResponseParser: NSObject, XMLParserDelegate {
        let id: String
        private var inApp = false
        var status: String?
        var version: String?

        init(id: String) { self.id = id }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            switch element {
            case "app": inApp = attributes["appid"] == id
            case "updatecheck" where inApp:
                status = attributes["status"]
                version = attributes["version"]
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "app" { inApp = false }
        }
    }
}
