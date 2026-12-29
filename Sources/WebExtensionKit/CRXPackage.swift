// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import Security

/// A Chrome extension package (CRX3): a signed header followed by the extension's ZIP archive.
///
/// The header carries the developer's public key and a signature over the archive. An extension's ID is
/// derived from that key, so a package is accepted only if a key whose ID is the one asked for signed
/// both the header's ID and the archive — what Chrome checks before installing.
/// Format: https://chromium.googlesource.com/chromium/src/+/main/components/crx_file/crx3.proto
public enum CRXPackage {
    public enum Error: LocalizedError, Equatable, Sendable {
        case notAPackage
        case unsupportedVersion(UInt32)
        case malformedHeader
        case wrongExtension
        case badSignature

        public var errorDescription: String? {
            switch self {
            case .notAPackage: "The download isn’t a Chrome extension package."
            case .unsupportedVersion(let version): "The extension package uses format version \(version), which isn’t supported."
            case .malformedHeader: "The extension package is damaged."
            case .wrongExtension: "The package isn’t signed for the requested extension."
            case .badSignature: "The extension package’s signature is invalid."
            }
        }
    }

    /// Verifies `data` as a CRX3 package of the extension `id` and returns its ZIP archive.
    public static func archive(from data: Data, extensionID id: String) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0..<4].elementsEqual("Cr24".utf8) else { throw Error.notAPackage }
        let version = littleEndian(bytes, at: 4)
        guard version == 3 else { throw Error.unsupportedVersion(version) }
        let headerLength = Int(littleEndian(bytes, at: 8))
        guard bytes.count >= 12 + headerLength else { throw Error.malformedHeader }
        let header = Array(bytes[12..<(12 + headerLength)])
        let archive = Data(bytes[(12 + headerLength)...])

        // CrxFileHeader: 2 sha256_with_rsa, 3 sha256_with_ecdsa (AsymmetricKeyProof), 10000 signed_header_data.
        let fields = try Protobuf.fields(header)
        guard let signedHeader = fields.first(where: { $0.number == 10000 })?.value else { throw Error.malformedHeader }
        // SignedData: 1 crx_id, the first 16 bytes of the key's SHA-256.
        let crxID = try Protobuf.fields(signedHeader).first { $0.number == 1 }?.value
        guard crxID == idBytes(id) else { throw Error.wrongExtension }

        var message = Data("CRX3 SignedData\u{0}".utf8)
        withUnsafeBytes(of: UInt32(signedHeader.count).littleEndian) { message.append(contentsOf: $0) }
        message.append(contentsOf: signedHeader)
        message.append(archive)

        for field in fields where field.number == 2 || field.number == 3 {
            // AsymmetricKeyProof: 1 public_key (DER SubjectPublicKeyInfo), 2 signature.
            let proof = try Protobuf.fields(field.value)
            guard let publicKey = proof.first(where: { $0.number == 1 })?.value,
                  let signature = proof.first(where: { $0.number == 2 })?.value,
                  extensionID(forPublicKey: publicKey) == id else { continue }
            let isRSA = field.number == 2
            guard let key = try secKey(fromSubjectPublicKeyInfo: publicKey, rsa: isRSA) else { throw Error.badSignature }
            let algorithm: SecKeyAlgorithm = isRSA ? .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256
            guard SecKeyVerifySignature(key, algorithm, message as CFData, Data(signature) as CFData, nil) else {
                throw Error.badSignature
            }
            return archive
        }
        throw Error.wrongExtension
    }

    /// Chrome's extension ID: the first 16 bytes of the key's SHA-256, each nibble written as a letter a–p.
    public static func extensionID(forPublicKey key: [UInt8]) -> String {
        let digest = Array(SHA256.hash(data: key).prefix(16))
        return String(String.UnicodeScalarView(digest.flatMap { [$0 >> 4, $0 & 0xF] }.map { UnicodeScalar(0x61 + $0) }))
    }

    private static func idBytes(_ id: String) -> [UInt8]? {
        let nibbles = id.unicodeScalars.map { Int($0.value) - 0x61 }
        guard nibbles.count == 32, nibbles.allSatisfy((0..<16).contains) else { return nil }
        return stride(from: 0, to: 32, by: 2).map { UInt8(nibbles[$0] << 4 | nibbles[$0 + 1]) }
    }

    private static func littleEndian(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
    }

    /// The key inside a DER SubjectPublicKeyInfo: `SEQUENCE { AlgorithmIdentifier, BIT STRING key }`. Security
    /// wants the bare key (PKCS #1 for RSA, an X9.63 point for EC).
    private static func secKey(fromSubjectPublicKeyInfo der: [UInt8], rsa: Bool) throws -> SecKey? {
        var outer = DER(der)
        var info = DER(try outer.read(tag: 0x30))
        _ = try info.read(tag: 0x30)
        let bits = try info.read(tag: 0x03)
        guard bits.first == 0 else { throw Error.malformedHeader }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: rsa ? kSecAttrKeyTypeRSA : kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        return SecKeyCreateWithData(Data(bits.dropFirst()) as CFData, attributes as CFDictionary, nil)
    }

    /// The length-delimited fields of a protobuf message; the other wire types are skipped.
    private enum Protobuf {
        static func fields(_ bytes: [UInt8]) throws -> [(number: UInt64, value: [UInt8])] {
            var result: [(UInt64, [UInt8])] = []
            var index = 0
            func varint() throws -> UInt64 {
                var value: UInt64 = 0
                for shift in stride(from: 0, to: 64, by: 7) {
                    guard index < bytes.count else { throw Error.malformedHeader }
                    let byte = bytes[index]
                    index += 1
                    value |= UInt64(byte & 0x7F) << shift
                    if byte & 0x80 == 0 { return value }
                }
                throw Error.malformedHeader
            }
            while index < bytes.count {
                let key = try varint()
                switch key & 7 {
                case 0: _ = try varint()
                case 1: index += 8
                case 5: index += 4
                case 2:
                    let length = try varint()
                    guard length <= UInt64(bytes.count - index) else { throw Error.malformedHeader }
                    result.append((key >> 3, Array(bytes[index..<(index + Int(length))])))
                    index += Int(length)
                default: throw Error.malformedHeader
                }
                guard index <= bytes.count else { throw Error.malformedHeader }
            }
            return result
        }
    }

    /// Reads DER tag-length-value elements in order.
    private struct DER {
        private let bytes: [UInt8]
        private var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func read(tag: UInt8) throws -> [UInt8] {
            guard index + 2 <= bytes.count, bytes[index] == tag else { throw Error.malformedHeader }
            index += 1
            var length = Int(bytes[index])
            index += 1
            if length & 0x80 != 0 {
                let count = length & 0x7F
                guard (1...4).contains(count), index + count <= bytes.count else { throw Error.malformedHeader }
                length = bytes[index..<(index + count)].reduce(0) { $0 << 8 | Int($1) }
                index += count
            }
            guard length <= bytes.count - index else { throw Error.malformedHeader }
            defer { index += length }
            return Array(bytes[index..<(index + length)])
        }
    }
}
