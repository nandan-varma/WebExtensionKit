// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import WebExtensionHarness

extension HarnessBrowser {
    /// The browser every harness test runs in, one after another, so only the first waits out WebKit's launch window.
    @MainActor static let tests = HarnessBrowser()
}
