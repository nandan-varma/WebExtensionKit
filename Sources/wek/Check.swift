// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebExtensionHarness

/// `wek check`: loads one extension, drives it as asked, waits for it to settle and reports.
@MainActor
struct Check {
    var source: String
    var urls: [URL] = []
    var page: String?
    var popup = false
    var options = false
    var seconds = 8.0

    func run() async throws -> [String: Any] {
        let harness = Harness(source: source)
        try await harness.prepare()
        try await harness.load()
        if urls.isEmpty { await harness.openSamplePage() }
        for url in urls { await harness.open(url) }
        if let page { try await harness.openPage(page) }
        if popup { try harness.openPopup() }
        if options { try harness.openOptions() }
        // An extension has no "done": this is how long it gets to fail after everything above has loaded.
        try await Task.sleep(for: .seconds(seconds))
        try await harness.inspectPopup()
        let report = harness.report()
        try harness.unload()
        return report
    }
}
