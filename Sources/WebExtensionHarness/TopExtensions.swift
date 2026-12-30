// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A fixed list of popular Chrome Web Store extensions that `wek top` runs, so a change to WebExtensionKit shows
/// what it does to the extensions people use most.
public enum TopExtensions {
    public struct Entry: Decodable, Sendable {
        public let name: String
        public let id: String
        /// Errors that come from the test setup rather than WebKit (see `Harness.expected`).
        public let expect: [String]?
    }

    public static let all: [Entry] = {
        guard let url = Bundle.module.url(forResource: "TopExtensions", withExtension: "json"),
              let entries = try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: url)) else {
            fatalError("TopExtensions.json is missing from the harness bundle")
        }
        return entries
    }()
}
