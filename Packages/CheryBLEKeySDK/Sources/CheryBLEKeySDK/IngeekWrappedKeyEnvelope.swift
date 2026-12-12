import Foundation
import CryptoKit

/// Bounded DER carrier parser for the recovered software TA compatibility path.
/// Does not register a device, read another app's keys, or infer RSA-OAEP parameters.
public struct IngeekWrappedKeyEnvelope {
    public enum Failure: Error { case malformed, unsupported, authenticationFailed }
    public let encryptedTransportKey: Data
    public let nonce: Data
    public let keyDescriptionDER: Data
    public let encryptedKey: Data
    public let tag: Data

    public init(der: Data) throws {
        guard der.count <= 4096 else { throw Failure.malformed }
        var outer = Reader(bytes: [UInt8](der))
        let sequence = try outer.element(tag: 0x30)
        guard outer.atEnd else { throw Failure.malformed }
        var fields = Reader(bytes: sequence.value)
        let version = try fields.element(tag: 0x02)
        guard version.value == [0] else { throw Failure.unsupported }
        let transport = try fields.element(tag: 0x04)
        let iv = try fields.element(tag: 0x04)
        let description = try fields.element(tag: 0x30)
        let ciphertext = try fields.element(tag: 0x04)
        let mac = try fields.element(tag: 0x04)
        guard fields.atEnd else { throw Failure.malformed }
        var metadata = Reader(bytes: description.value)
        let format = try metadata.element(tag: 0x02)
        guard format.value == [3] else { throw Failure.unsupported } // Android key format RAW
        _ = try metadata.element(tag: 0x30) // Authorization list is preserved as authenticated opaque DER.
        guard metadata.atEnd, !transport.value.isEmpty, transport.value.count <= 1024,
              iv.value.count == 12, [16, 24, 32].contains(ciphertext.value.count), mac.value.count == 16 else {
            throw Failure.malformed
        }
        encryptedTransportKey = Data(transport.value)
        nonce = Data(iv.value)
        keyDescriptionDER = Data(description.encoded)
        encryptedKey = Data(ciphertext.value)
        tag = Data(mac.value)
    }

    /// Caller must decrypt encryptedTransportKey using its own legitimately enrolled wrapping key.
    /// RSA transformation/provider defaults and server acceptance remain separate unverified steps.
    /// This decodes key bytes only; Android authorization-list policy is not enforced by this helper.
    public func unwrap(transportKey: Data) throws -> Data {
        guard transportKey.count == 32 else { throw Failure.unsupported }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: encryptedKey, tag: tag)
            return try AES.GCM.open(box, using: SymmetricKey(data: transportKey), authenticating: keyDescriptionDER)
        } catch { throw Failure.authenticationFailed }
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0
        var atEnd: Bool { offset == bytes.count }
        mutating func element(tag: UInt8) throws -> (value: [UInt8], encoded: [UInt8]) {
            let start = offset
            guard offset < bytes.count, bytes[offset] == tag else { throw Failure.malformed }
            offset += 1
            guard offset < bytes.count else { throw Failure.malformed }
            let first = bytes[offset]; offset += 1
            var length = Int(first)
            if first & 0x80 != 0 {
                let count = Int(first & 0x7f)
                guard count > 0, count <= 2, count <= bytes.count - offset, bytes[offset] != 0 else {
                    throw Failure.malformed
                }
                length = 0
                for _ in 0..<count { length = (length << 8) | Int(bytes[offset]); offset += 1 }
                guard length >= 128, count == 1 || length >= 256 else { throw Failure.malformed }
            }
            guard length <= bytes.count - offset else { throw Failure.malformed }
            let value = Array(bytes[offset..<offset + length]); offset += length
            return (value, Array(bytes[start..<offset]))
        }
    }
}
