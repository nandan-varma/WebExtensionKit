// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
@testable import WebExtensionKit

final class ChromeExtensionIDTests: XCTestCase {
    /// Proton Pass's manifest key and the Chrome Web Store ID Chrome derives from it.
    func testDerivesTheStoreIDFromTheManifestKey() throws {
        let key = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAiZt8pKnvrDkvOuKzjfj1TtrPc0lwlUc/pvAOAoLmtQ9i5IdVisA7m4zqLKFONapyI3FWPsThpGRteYpLSgIf0LY8E2TGCHRDobYMLagS7OAbVySapvYCqj4LBQ7EOSYNVOEOUgyTAWqDB4udB6vgQXkRV6f2n2hAsAvrkutW1U4Unovg1zksp24bOTwyOxM5rJ6vbqGVzuhiblqaOpinmN+TQ53+8xCmVduWrQCMO3I+/hOPmw6S9nPMFj1Wsc+qIsNMCLT8kEGRGa51gw7ZK7TaYQ1MGB/O+lbUjcL5bjYYvcYXA7bL3Ol8vhSLN5yhhxox9w19O/+bwoyib4OAHQIDAQAB"
        XCTAssertEqual(try ChromeExtensionID.fromManifestKey(key), "ghmbeldphafepmbegfdlkpapadhbakde")
        XCTAssertNil(try ChromeExtensionID.fromManifestKey(nil))
        XCTAssertThrowsError(try ChromeExtensionID.fromManifestKey("not base64!"))
        XCTAssertThrowsError(try ChromeExtensionID.fromManifestKey(42))
    }
}
