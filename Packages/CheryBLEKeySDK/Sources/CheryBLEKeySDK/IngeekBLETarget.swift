import Foundation
import CryptoKit

/// A validated target for the recovered Ingeek `bleNameType=2` scheme.
///
/// The vendor SDK receives `rawIdentifier` as `vehicle.bleId`; it derives the
/// advertised suffix from SHA-256 of the six original bytes. Passing the suffix
/// back as the original ID would hash it twice and also change passkey inputs.
/// This value performs no scanning, pairing, key issuance or cloud validation.
public struct IngeekBLETarget: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum ValidationError: Error, LocalizedError, Equatable, Sendable {
        case invalidIdentifier
        case advertisementMismatch

        public var errorDescription: String? {
            switch self {
            case .invalidIdentifier:
                return "原始蓝牙 ID 和广播后缀必须是 12 位十六进制；原始 ID 可使用 MAC 格式。"
            case .advertisementMismatch:
                return "原始蓝牙 ID 计算出的广播名与填写的广播后缀不一致，请核对同一辆车的云端 BLE MAC。"
            }
        }
    }

    /// Canonical twelve-digit uppercase hex, intended only for SDK configuration.
    public let rawIdentifier: String
    public let advertisedSuffix: String
    public var advertisedName: String { "CHR" + advertisedSuffix }

    public init(rawIdentifier: String, advertisedSuffix: String) throws {
        // Reject Unicode lookalikes before case conversion, which can expand
        // characters such as the ff ligature into otherwise valid ASCII hex.
        guard rawIdentifier.unicodeScalars.allSatisfy(\.isASCII),
              advertisedSuffix.unicodeScalars.allSatisfy(\.isASCII) else {
            throw ValidationError.invalidIdentifier
        }
        let input = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let advertised = advertisedSuffix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let suffix = advertised.hasPrefix("CHR") ? String(advertised.dropFirst(3)) : advertised
        let hex = Set("0123456789ABCDEF")
        let raw: String
        if input.contains(":") || input.contains("-") {
            let separator: Character = input.contains(":") ? ":" : "-"
            let octets = input.split(separator: separator, omittingEmptySubsequences: false)
            guard octets.count == 6,
                  octets.allSatisfy({ $0.count == 2 && $0.allSatisfy(hex.contains) }) else {
                throw ValidationError.invalidIdentifier
            }
            raw = octets.joined()
        } else {
            raw = input
        }
        guard raw.count == 12, raw.allSatisfy(hex.contains),
              suffix.count == 12, suffix.allSatisfy(hex.contains) else {
            throw ValidationError.invalidIdentifier
        }
        var bytes = Data()
        var index = raw.startIndex
        while index < raw.endIndex {
            let next = raw.index(index, offsetBy: 2)
            guard let byte = UInt8(raw[index..<next], radix: 16) else {
                throw ValidationError.invalidIdentifier
            }
            bytes.append(byte)
            index = next
        }
        let computed = SHA256.hash(data: bytes).prefix(6).map { String(format: "%02X", $0) }.joined()
        guard computed == suffix else { throw ValidationError.advertisementMismatch }
        self.rawIdentifier = raw
        self.advertisedSuffix = computed
    }

    /// Descriptions deliberately omit the original ID and advertised suffix.
    public var description: String { "IngeekBLETarget(validated,[redacted])" }
    public var debugDescription: String { description }
}
