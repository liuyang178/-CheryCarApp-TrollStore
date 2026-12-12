import Foundation
import CryptoKit

/// Recovered classic security-engine reply verification and 68-byte SHA-256 input.
/// Requires already decrypted data and caller-owned session material. No TA/key provisioning.
public enum IngeekSessionDerivation {
    public enum Failure: Error { case invalidMaterial, invalidReply, nonceMismatch, invalidKeyWidth }

    public struct Material {
        public let key: Data
        /// Native verifier initializes both direction fields to localNonce || challenge[0:8].
        public let initialCounterSeed: Data
        /// Caller-supplied material is validated again by the handshake and data-channel constructors.
        public init(key: Data, initialCounterSeed: Data) {
            self.key = key; self.initialCounterSeed = initialCounterSeed
        }
    }

    public static func deriveSession(decryptedReply: Data, challenge: Data, localNonce: Data,
                                     localMaterial: Data, keyBytes: Int) throws -> Material {
        guard keyBytes == 16 || keyBytes == 32 else { throw Failure.invalidKeyWidth }
        guard challenge.count == 24, localNonce.count == 8 else { throw Failure.invalidMaterial }
        let digest = try verifyAndDerive(decryptedReply: decryptedReply,
            expectedFirstNonce: Data(challenge.prefix(8)), expectedBinding: Data(challenge.suffix(16)),
            expectedSecondNonce: localNonce, localMaterial: localMaterial)
        // Native 128-bit branch overwrites the first half with digest[16:32].
        return Material(key: keyBytes == 16 ? Data(digest.suffix(16)) : digest,
                        initialCounterSeed: localNonce + challenge.prefix(8))
    }

    /// Plaintext passed to TA operation 1001 after operation 1002 returns the challenge.
    /// Production callers must obtain nonce/material from a cryptographically secure RNG.
    public static func requestPlaintext(challenge: Data, localNonce: Data, localMaterial: Data) throws -> Data {
        guard challenge.count == 24, localNonce.count == 8, localMaterial.count == 32 else {
            throw Failure.invalidMaterial
        }
        return challenge + localNonce + localMaterial + Data([0x80]) + Data(repeating: 0, count: 15)
    }

    public static func verifyAndDerive(decryptedReply: Data, expectedFirstNonce: Data,
                                      expectedBinding: Data, expectedSecondNonce: Data,
                                      localMaterial: Data) throws -> Data {
        guard expectedFirstNonce.count == 8, expectedBinding.count == 16,
              expectedSecondNonce.count == 8, localMaterial.count == 32 else { throw Failure.invalidMaterial }
        guard decryptedReply.count == 80 else { throw Failure.invalidReply }
        // Compare all expected bytes before accepting a reply. Native code checks these three ranges.
        let expected = [UInt8](expectedFirstNonce + expectedBinding + expectedSecondNonce)
        let actual = [UInt8](decryptedReply.prefix(32))
        var difference: UInt8 = 0
        for i in 0..<32 { difference |= expected[i] ^ actual[i] }
        guard difference == 0 else { throw Failure.nonceMismatch }
        let material = Data(decryptedReply[32..<64]) + localMaterial + Data([0, 0, 0, 1])
        return Data(SHA256.hash(data: material))
    }
}
