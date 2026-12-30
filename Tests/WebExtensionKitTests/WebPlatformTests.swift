// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
import WebExtensionHarness

/// Extensions get the web platform Chrome gives them, in every world their code runs in: each feature on
/// `WebPlatform.json` is there after WebExtensionKit's patch, or listed as a limitation with the reason.
@MainActor
final class WebPlatformTests: XCTestCase {
    func testEveryChromeWebFeatureIsThereOrAKnownLimitation() async throws {
        let missing = try await WebPlatformSurvey.run(in: .tests)
        XCTAssertEqual(Set(missing.keys), Set(WebPlatformSurvey.contexts), "Every context reported")
        XCTAssertEqual(WebPlatformSurvey.unexplained(in: missing), [:],
                       "Add these to the web platform layer, or to WebPlatform.json's limitations with the reason:\n"
                       + WebPlatformSurvey.table(missing))
        XCTAssertEqual(WebPlatformSurvey.stale(in: missing), [], "WebKit has these now; drop them from the limitations")
    }
}
