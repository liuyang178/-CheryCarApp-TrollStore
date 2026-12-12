//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
import Foundation
import CryptoKit

/// Pure implementation of the CHERY-3.0.11 type-2 branch. This does not load
/// the vendor framework, scan, pair, or write anything to a vehicle.
/// Source binary SHA256: 599aac7d07d461910e64c62d0d956ac70e195ce5b0db84f2badc56ca97b4cf7f.
/// Native entry 0x234c64: manufacturer[0..<4] (no reversal), XOR with the first
/// four bytes of SHA256(SHA256(raw six-byte bleId)); 0x1779a4 takes bytes 1...3.
/// encodeData:withKey: (0x2d675c) decodes its hex string key before XOR; it does
/// not use the UTF8 characters of that string. The old fixed key and four
/// guessed windows belong to another branch and must never be sent as type 2.
enum PairCode {
    enum Failure: LocalizedError, Equatable {
        case unsupportedType
        case shortAdvertisement
        case randomFallback
        var errorDescription: String? {
            switch self {
            case .unsupportedType: return "当前仅验证了配对类型 2，请先核对本车配对配置。"
            case .shortAdvertisement: return "本车广播数据不足，暂不能计算配对码。"
            case .randomFallback: return "当前广播落入原厂随机兜底分支，请重新获取本车广播，不发送猜测码。"
            }
        }
    }

    struct Configuration: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        let target: SelfKeyTarget
        let pairCodeType: Int
        init(rawIdentifier: String, advertisedSuffix: String, pairCodeType: Int) throws {
            guard pairCodeType == 2 else { throw Failure.unsupportedType }
            let advertised = advertisedSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = advertised.uppercased().hasPrefix("CHR") ? String(advertised.dropFirst(3)) : advertised
            target = try SelfKeyTarget(rawIdentifier: rawIdentifier, advertisedSuffix: suffix)
            self.pairCodeType = pairCodeType
        }
        var description: String { "PairCode.Configuration(type: \(pairCodeType),[redacted])" }
        var debugDescription: String { description }
    }

    struct Candidate: Identifiable {
        let id = UUID()
        let value: Int
        let label: String
        let block: String
        var text: String { String(format: "%06d", value) }
    }

    static func calculate(in data: Data, configuration: Configuration) throws -> Candidate {
        guard data.count >= 4 else { throw Failure.shortAdvertisement }
        let raw = configuration.target.rawIdentifier
        let rawBytes = stride(from: 0, to: raw.count, by: 2).map { offset -> UInt8 in
            let start = raw.index(raw.startIndex, offsetBy: offset)
            return UInt8(raw[start..<raw.index(start, offsetBy: 2)], radix: 16)!
        }
        let first = SHA256.hash(data: Data(rawBytes))
        let key = Array(SHA256.hash(data: Data(first)).prefix(4))
        let input = Array(data.prefix(4))
        let encoded = zip(input, key).map { $0 ^ $1 }
        let integer = (Int(encoded[1]) << 16) | (Int(encoded[2]) << 8) | Int(encoded[3])
        let remainder = integer % 1_000_000
        // The native zero-remainder branch creates a random string. It cannot
        // be reconstructed deterministically from the advertisement. Fail
        // explicitly instead of presenting 100000 as a verified passkey.
        guard remainder != 0 else { throw Failure.randomFallback }
        let value = remainder < 100_000 ? remainder + 100_000 : remainder
        return Candidate(value: value, label: "类型 2 · 本车原始 ID", block: nonce(in: data))
    }

    /// Exactly one configured result, never a list of guessed byte orders.
    /// Nil configuration gives no code; callers display the configuration error.
    static func candidates(in data: Data, configuration: Configuration? = nil) -> [Candidate] {
        guard let configuration, let result = try? calculate(in: data, configuration: configuration) else { return [] }
        return [result]
    }

    static func littleEndianBytes(_ value: Int) -> Data {
        guard (100_000...999_999).contains(value) else { return Data() }
        var v = UInt32(value).littleEndian
        return withUnsafeBytes(of: &v) { Data($0) }
    }
    static func littleEndianBytes(_ text: String) -> Data? {
        guard text.utf8.count == 6, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(text), (100_000...999_999).contains(value) else { return nil }
        return littleEndianBytes(value)
    }
    static func nonce(in data: Data) -> String {
        guard data.count >= 4 else { return "" }
        return data.prefix(4).map { String(format: "%02x", $0) }.joined(separator: " ")
    }
    static func summary(in data: Data, configuration: Configuration? = nil) -> String {
        candidates(in: data, configuration: configuration).map { "\($0.label) = \($0.text)" }.joined(separator: "；")
    }
}
