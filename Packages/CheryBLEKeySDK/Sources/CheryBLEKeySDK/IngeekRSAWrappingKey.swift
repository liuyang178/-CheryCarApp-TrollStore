import Foundation
import Security

/// Local RSA adapter for testing the software TA path. No registration, persistence, or app-key access.
public final class IngeekRSAWrappingKey {
    public enum Failure: Error { case invalidKey, unsupportedAlgorithm, generation, export, unwrap }
    public enum OAEPProfile { case sha1MGF1SHA1 }
    private let privateKey: SecKey

    public init(privateKey: SecKey) throws {
        guard let attrs = SecKeyCopyAttributes(privateKey) as? [String: Any],
              attrs[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String,
              attrs[kSecAttrKeyClass as String] as? String == kSecAttrKeyClassPrivate as String,
              (2048...4096).contains((attrs[kSecAttrKeySizeInBits as String] as? Int) ?? 0) else {
            throw Failure.invalidKey
        }
        self.privateKey = privateKey
    }

    /// Never stores a key in Keychain. Persistent enrollment requires a separate user-enabled flow.
    public static func generateEphemeral() throws -> IngeekRSAWrappingKey {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                        kSecAttrKeySizeInBits as String: 2048,
                                        kSecAttrIsPermanent as String: false]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            _ = error?.takeRetainedValue()
            throw Failure.generation
        }
        return try IngeekRSAWrappingKey(privateKey: key)
    }

    /// Android PublicKey.getEncoded() uses SubjectPublicKeyInfo, not bare PKCS#1 RSAPublicKey.
    public func publicKeySPKI() throws -> Data {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else { throw Failure.export }
        var error: Unmanaged<CFError>?
        guard let representation = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            _ = error?.takeRetainedValue()
            throw Failure.export
        }
        let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
        return Self.der(tag: 0x30, payload: algorithm + Self.der(tag: 0x03, payload: Data([0]) + representation))
    }

    /// Explicit profile: measured on the isolated Android33 counterpart, not proven for a real download.
    /// No fallback to a weaker/other OAEP configuration is attempted.
    public func unwrap(_ envelope: IngeekWrappedKeyEnvelope, profile: OAEPProfile) throws -> Data {
        let algorithm: SecKeyAlgorithm
        switch profile { case .sha1MGF1SHA1: algorithm = .rsaEncryptionOAEPSHA1 }
        guard SecKeyIsAlgorithmSupported(privateKey, .decrypt, algorithm) else { throw Failure.unsupportedAlgorithm }
        guard envelope.encryptedTransportKey.count == SecKeyGetBlockSize(privateKey) else { throw Failure.unwrap }
        var error: Unmanaged<CFError>?
        guard let transport = SecKeyCreateDecryptedData(privateKey, algorithm,
                    envelope.encryptedTransportKey as CFData, &error) as Data? else {
            _ = error?.takeRetainedValue()
            throw Failure.unwrap
        }
        do { return try envelope.unwrap(transportKey: transport) } catch { throw Failure.unwrap }
    }

    private static func der(tag: UInt8, payload: Data) -> Data {
        let n = payload.count
        let length: [UInt8] = n < 128 ? [UInt8(n)] : n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)]
        return Data([tag] + length) + payload
    }
}
