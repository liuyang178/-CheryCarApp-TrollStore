import Foundation

/// Explicit candidate derived from the Android counterpart; never selected automatically.
/// The original Android TA's literal decoder and synthetic cipher operation have been
/// runtime-verified as CBC/NoPadding. Actual provisioned-key/vehicle use remains unverified.
public enum IngeekClassicTAProfile {
    case recoveredAndroidCBCNoPadding

    /// Android classic requestSession/verifySession construct a fresh 16-byte zero IV.
    /// Observed in bounded replay of original native instructions with modeled TA callbacks;
    /// production key provisioning and actual vehicle acceptance remain separate.
    public func makeBackend(rootKey: Data,
                            entropy: @escaping IngeekClassicSessionBackend.Entropy = IngeekClassicSessionBackend.secureRandom) throws -> IngeekClassicSessionBackend {
        try makeBackend(rootKey:rootKey,rootIV:Data(repeating:0,count:16),entropy:entropy)
    }

    /// Caller supplies its own legally provisioned key and the independently established TA IV.
    /// No registration, key persistence, fallback transformation, transport or vehicle control.
    public func makeBackend(rootKey: Data, rootIV: Data,
                            entropy: @escaping IngeekClassicSessionBackend.Entropy = IngeekClassicSessionBackend.secureRandom) throws -> IngeekClassicSessionBackend {
        guard (rootKey.count == 16 || rootKey.count == 32), rootIV.count == 16 else {
            throw IngeekClassicSessionBackend.Failure.invalidInput
        }
        func transform(_ input: Data, decrypt: Bool) throws -> Data {
            guard !input.isEmpty, input.count <= 512, input.count % 16 == 0 else {
                throw IngeekClassicSessionBackend.Failure.invalidInput
            }
            return try IngeekAES.crypt(key: rootKey, input: input, iv: rootIV, decrypt: decrypt)
        }
        switch self {
        case .recoveredAndroidCBCNoPadding:
            return try IngeekClassicSessionBackend(keyBytes: rootKey.count,
                encrypt: { try transform($0, decrypt: false) },
                decrypt: { try transform($0, decrypt: true) }, entropy: entropy)
        }
    }
}
