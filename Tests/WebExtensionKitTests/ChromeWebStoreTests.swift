// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Security
import XCTest
@testable import WebExtensionKit

final class ChromeWebStoreTests: XCTestCase {
    private let ubol = "ddkjiahejlhfcafbddmgiahcphecmpfh"

    func testFindsTheExtensionOnStorePages() {
        let pages = [
            "https://chromewebstore.google.com/detail/ublock-origin-lite/\(ubol)",
            "https://chromewebstore.google.com/detail/ublock-origin-lite/\(ubol)?hl=en&pli=1",
            "https://chromewebstore.google.com/detail/\(ubol)",
            "https://chrome.google.com/webstore/detail/ublock-origin-lite/\(ubol)",
        ]
        for page in pages {
            XCTAssertEqual(ChromeWebStore.extensionID(onPage: URL(string: page)!), ubol, page)
        }
        for page in ["https://chromewebstore.google.com/", "https://chromewebstore.google.com/category/extensions",
                     "https://example.com/detail/x/\(ubol)", "http://chromewebstore.google.com/detail/x/\(ubol)"] {
            XCTAssertNil(ChromeWebStore.extensionID(onPage: URL(string: page)!), page)
        }
    }

    func testReadsPastedLinksAndBareIDs() {
        XCTAssertEqual(ChromeWebStore.extensionID(in: "  \(ubol)\n"), ubol)
        XCTAssertEqual(ChromeWebStore.extensionID(in: "https://chromewebstore.google.com/detail/x/\(ubol)"), ubol)
        XCTAssertNil(ChromeWebStore.extensionID(in: "ublock origin"))
        XCTAssertNil(ChromeWebStore.extensionID(in: String(repeating: "z", count: 32)))
    }

    func testUpdateServiceQueriesCarryTheAppAsOneEncodedValue() {
        let download = ChromeWebStore.downloadURL(for: ubol).absoluteString
        XCTAssertTrue(download.hasPrefix("https://clients2.google.com/service/update2/crx?response=redirect&"), download)
        XCTAssertTrue(download.hasSuffix("&acceptformat=crx3&x=id%3D\(ubol)%26uc"), download)
        let check = ChromeWebStore.updateCheckURL(for: ubol, version: "1.2.3").absoluteString
        XCTAssertFalse(check.contains("response=redirect"))
        XCTAssertTrue(check.hasSuffix("x=id%3D\(ubol)%26v%3D1.2.3%26uc"), check)
    }

    func testReadsTheOfferedVersion() throws {
        func response(_ status: String, version: String = "") -> Data {
            Data("""
            <?xml version="1.0" encoding="UTF-8"?><gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">\
            <app appid="other" status="ok"><updatecheck status="ok" version="9.9"/></app>\
            <app appid="\(ubol)" status="ok"><updatecheck codebase="https://x" status="\(status)" version="\(version)"/></app></gupdate>
            """.utf8)
        }
        XCTAssertEqual(try ChromeWebStore.offeredVersion(in: response("ok", version: "2026.1228.1533"), for: ubol), "2026.1228.1533")
        XCTAssertNil(try ChromeWebStore.offeredVersion(in: response("noupdate"), for: ubol))
        XCTAssertThrowsError(try ChromeWebStore.offeredVersion(in: response("error-unknownApplication"), for: ubol))
        XCTAssertThrowsError(try ChromeWebStore.offeredVersion(in: Data("not xml".utf8), for: ubol))
    }
}

/// CRX3 packages built here with a fresh key, signed the way the Chrome Web Store signs them.
final class CRXPackageTests: XCTestCase {
    private struct Signer {
        let key: SecKey
        let spki: [UInt8]
        var id: String { CRXPackage.extensionID(forPublicKey: spki) }

        init() throws {
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
            key = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
            let pkcs1 = try XCTUnwrap(SecKeyCopyExternalRepresentation(try XCTUnwrap(SecKeyCopyPublicKey(key)), nil) as Data?)
            // SubjectPublicKeyInfo for rsaEncryption around the PKCS #1 key.
            let algorithm: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]
            let bitString = Self.der(0x03, [0] + [UInt8](pkcs1))
            spki = Self.der(0x30, algorithm + bitString)
        }

        static func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
            let count = content.count
            let length: [UInt8] = count < 0x80 ? [UInt8(count)] : count < 0x100 ? [0x81, UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 0xFF)]
            return [tag] + length + content
        }

        func sign(_ message: Data) throws -> [UInt8] {
            [UInt8](try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil) as Data?))
        }
    }

    private static func field(_ number: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        varint(number << 3 | 2) + varint(UInt64(bytes.count)) + bytes
    }

    private static func varint(_ value: UInt64) -> [UInt8] {
        var value = value, out: [UInt8] = []
        repeat {
            out.append(UInt8(value & 0x7F) | (value >= 0x80 ? 0x80 : 0))
            value >>= 7
        } while value > 0
        return out
    }

    private static func idBytes(_ id: String) -> [UInt8] {
        let nibbles = id.unicodeScalars.map { UInt8($0.value - 0x61) }
        return stride(from: 0, to: 32, by: 2).map { nibbles[$0] << 4 | nibbles[$0 + 1] }
    }

    private func package(_ archive: Data, signer: Signer, claimedID: String? = nil, signedArchive: Data? = nil) throws -> Data {
        let signedHeader = Self.field(1, Self.idBytes(claimedID ?? signer.id))
        var message = Data("CRX3 SignedData\u{0}".utf8)
        withUnsafeBytes(of: UInt32(signedHeader.count).littleEndian) { message.append(contentsOf: $0) }
        message.append(contentsOf: signedHeader)
        message.append(signedArchive ?? archive)
        let proof = Self.field(1, signer.spki) + Self.field(2, try signer.sign(message))
        let header = Self.field(2, proof) + Self.field(10000, signedHeader)
        var data = Data("Cr24".utf8)
        for value in [UInt32(3), UInt32(header.count)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: header)
        data.append(archive)
        return data
    }

    private let archive = Data("PK\u{3}\u{4} pretend zip".utf8)

    func testAcceptsAPackageSignedByTheExtensionsKey() throws {
        let signer = try Signer()
        XCTAssertEqual(try CRXPackage.archive(from: package(archive, signer: signer), extensionID: signer.id), archive)
    }

    func testRejectsAnArchiveChangedAfterSigning() throws {
        let signer = try Signer()
        let data = try package(archive, signer: signer, signedArchive: Data("something else".utf8))
        XCTAssertThrowsError(try CRXPackage.archive(from: data, extensionID: signer.id)) {
            XCTAssertEqual($0 as? CRXPackage.Error, .badSignature)
        }
    }

    func testRejectsAnotherExtensionsPackage() throws {
        let signer = try Signer(), other = try Signer()
        XCTAssertThrowsError(try CRXPackage.archive(from: package(archive, signer: signer), extensionID: other.id)) {
            XCTAssertEqual($0 as? CRXPackage.Error, .wrongExtension)
        }
        // Signed by a key that isn't the claimed extension's.
        XCTAssertThrowsError(try CRXPackage.archive(from: package(archive, signer: signer, claimedID: other.id), extensionID: other.id)) {
            XCTAssertEqual($0 as? CRXPackage.Error, .wrongExtension)
        }
    }

    func testRejectsOtherFormats() throws {
        XCTAssertThrowsError(try CRXPackage.archive(from: archive, extensionID: "a")) {
            XCTAssertEqual($0 as? CRXPackage.Error, .notAPackage)
        }
        var crx2 = Data("Cr24".utf8)
        crx2.append(contentsOf: [2, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertThrowsError(try CRXPackage.archive(from: crx2, extensionID: "a")) {
            XCTAssertEqual($0 as? CRXPackage.Error, .unsupportedVersion(2))
        }
    }
}
