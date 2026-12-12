import Foundation
import Security

public protocol IngeekClassicHandshakeBackend: AnyObject {
    func makeSessionRequest(encryptedChallenge: Data) throws -> Data
    func verifySessionReply(_ encryptedReply: Data) throws -> IngeekSessionDerivation.Material
    func reset()
}

/// Bridges verified native derivation to a caller-supplied, legitimately provisioned TA.
/// TA transformation/IV, authorization policy and persistent key ownership are not inferred here.
public final class IngeekClassicSessionBackend: IngeekClassicHandshakeBackend {
    public enum Failure: Error { case invalidState, invalidInput, invalidTAOutput, entropyFailure }
    public typealias Transform = (Data) throws -> Data
    public typealias Entropy = (Int) throws -> Data
    private struct Pending { let challenge: Data; let nonce: Data; let local: Data }
    private let keyBytes: Int
    private let encrypt: Transform
    private let decrypt: Transform
    private let entropy: Entropy
    private var pending: Pending?

    public init(keyBytes: Int, encrypt: @escaping Transform, decrypt: @escaping Transform,
                entropy: @escaping Entropy = IngeekClassicSessionBackend.secureRandom) throws {
        guard keyBytes == 16 || keyBytes == 32 else { throw Failure.invalidInput }
        self.keyBytes = keyBytes; self.encrypt = encrypt; self.decrypt = decrypt; self.entropy = entropy
    }

    public func makeSessionRequest(encryptedChallenge: Data) throws -> Data {
        guard pending == nil else { throw Failure.invalidState }
        guard !encryptedChallenge.isEmpty, encryptedChallenge.count <= 512 else { throw Failure.invalidInput }
        do {
            let clear = try decrypt(encryptedChallenge)
            // Native requestSession reads its first24 bytes; no extra decrypted fields are interpreted.
            guard clear.count >= 24, clear.count <= 512 else { throw Failure.invalidTAOutput }
            let challenge = Data(clear.prefix(24))
            let nonce = try entropy(8), local = try entropy(32)
            guard nonce.count == 8, local.count == 32 else { throw Failure.entropyFailure }
            let plain = try IngeekSessionDerivation.requestPlaintext(challenge: challenge, localNonce: nonce, localMaterial: local)
            let packet = try encrypt(plain)
            guard packet.count == 80 else { throw Failure.invalidTAOutput }
            pending = Pending(challenge: challenge, nonce: nonce, local: local)
            return packet
        } catch { pending = nil; throw error }
    }

    public func verifySessionReply(_ encryptedReply: Data) throws -> IngeekSessionDerivation.Material {
        guard let saved = pending else { throw Failure.invalidState }
        pending = nil // Consume the exchange on either success or failure; no replay/retry with old material.
        guard encryptedReply.count == 80 else { throw Failure.invalidInput }
        let reply = try decrypt(encryptedReply)
        return try IngeekSessionDerivation.deriveSession(decryptedReply: reply, challenge: saved.challenge,
            localNonce: saved.nonce, localMaterial: saved.local, keyBytes: keyBytes)
    }

    /// Drops pending handshake values; does not erase keys held by the caller's TA closure.
    public func reset() { pending = nil }
    public static func secureRandom(count: Int) throws -> Data {
        guard (1...32).contains(count) else { throw Failure.entropyFailure }
        var data = Data(repeating: 0, count: count)
        let result = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard result == errSecSuccess else { throw Failure.entropyFailure }
        return data
    }
}
