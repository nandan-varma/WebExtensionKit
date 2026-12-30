// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebExtensionHarness

/// `wek apis`: writes the survey extension, loads it with a web page open and its popup shown, and collects what
/// each of its contexts reported.
@MainActor
struct Apis {
    func run() async throws -> (report: [String: Any], table: String) {
        let folder = FileManager.default.temporaryDirectory.appending(component: "wek-survey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try ApiSurvey.write(to: folder)

        let harness = Harness(source: folder.path)
        try await harness.prepare()
        try await harness.load()
        await harness.open(URL(string: "https://example.com")!)
        try await harness.openPage("popup.html")
        // Every call has 4 seconds to answer, and the survey makes them one after another.
        try await harness.waitForEvents(of: "apis", count: 3, within: .seconds(150))
        let report = harness.report()
        try harness.unload()
        let platform = try await WebPlatformSurvey.run()
        var full = report
        full["webPlatformMissing"] = platform
        return (full, ApiSurvey.table(from: report["events"] as? [[String: Any]] ?? [])
            + "\n\nWEB PLATFORM (missing after WebExtensionKit's patch)\n" + WebPlatformSurvey.table(platform))
    }
}
