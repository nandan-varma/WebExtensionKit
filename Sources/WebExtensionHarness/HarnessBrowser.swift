// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebKit

/// The WebKit controller harnesses load extensions into, one harness at a time. WebKit counts an extension loaded in
/// a controller's first 5 seconds as part of a browser launch, so a harness waits that out on a new browser; harnesses
/// that run one after another (tests) share a browser to wait once. Harnesses that run at once each need their own.
@MainActor
public final class HarnessBrowser {
    let controller = WKWebExtensionController(configuration: .nonPersistent())
    let created = ContinuousClock.now
    private weak var current: Harness?

    public init() {}

    /// Makes `harness` the one using the browser, closing the one before it.
    func adopt(_ harness: Harness) {
        if let current, current !== harness { current.close() }
        current = harness
    }
}
