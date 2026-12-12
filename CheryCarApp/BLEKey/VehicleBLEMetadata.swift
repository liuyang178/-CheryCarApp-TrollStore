//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
import CheryVehicleSDK
import Foundation

/// Read-only fields from a single car-manage/list record. This is metadata,
/// not proof of account authorization, an active key, or a supported algorithm.
public struct VehicleBLEMetadata: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let vin: String
    public let rawIdentifier: String?
    public let pairCodeType: Int?
    public let bleNameType: Int?
    public let modelCode: String?

    /// Accept only the selected vehicle's record and its optional customerData.
    /// Conflicting explicit values invalidate the whole metadata record; no
    /// preference rule may silently choose another vehicle or another address.
    public init?(_ json: JSON, expectedVIN: String) {
        guard let vin = Self.canonicalVIN(expectedVIN), let row = json.object,
              let rowVIN = Self.vin(in: row), rowVIN == vin else { return nil }
        var sources = [row]
        switch row["customerData"] ?? .null {
        case .null: break
        case .object(let customer): sources.append(customer)
        case .string(let text):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let customer = try? JSON.parse(text).object else { return nil }
                sources.append(customer)
            }
        default: return nil
        }
        for source in sources.dropFirst() {
            if let declared = source["vin"], declared != .null {
                guard let nestedVIN = Self.vin(in: source), nestedVIN == vin else { return nil }
            }
        }
        do {
            let raw = try Self.uniqueStrings(sources, keys: ["bleMac", "rawBLEIdentifier"], normalize: Self.identifier)
            let pairType = try Self.uniqueIntegers(sources, key: "pairCodeType")
            let nameType = try Self.uniqueIntegers(sources, key: "bleNameType")
            let model = try Self.uniqueStrings(sources, keys: ["modelCode", "vehicleModel"], normalize: Self.model)
            guard raw != nil || pairType != nil || nameType != nil || model != nil else { return nil }
            self.vin = vin
            rawIdentifier = raw
            pairCodeType = pairType
            bleNameType = nameType
            modelCode = model
        } catch {
            return nil
        }
    }

    public var description: String { "VehicleBLEMetadata([redacted])" }
    public var debugDescription: String { description }

    private enum Invalid: Error { case field, conflict }

    private static func uniqueStrings(_ sources: [[String: JSON]], keys: [String],
                                      normalize: (String) -> String?) throws -> String? {
        var result: String?
        for source in sources {
            for key in keys {
                guard let value = source[key], value != .null else { continue }
                guard case .string(let text) = value else { throw Invalid.field }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard let normalized = normalize(text) else { throw Invalid.field }
                if let result, result != normalized { throw Invalid.conflict }
                result = normalized
            }
        }
        return result
    }

    private static func uniqueIntegers(_ sources: [[String: JSON]], key: String) throws -> Int? {
        var result: Int?
        for source in sources {
            guard let value = source[key], value != .null else { continue }
            let integer: Int
            switch value {
            case .number(let number):
                guard number.isFinite, let exact = Int(exactly: number) else { throw Invalid.field }
                integer = exact
            case .string(let text):
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }
                guard text.utf8.allSatisfy({ (48...57).contains($0) }), let exact = Int(text) else { throw Invalid.field }
                integer = exact
            default: throw Invalid.field
            }
            if let result, result != integer { throw Invalid.conflict }
            result = integer
        }
        return result
    }

    private static func vin(in source: [String: JSON]) -> String? {
        guard case .string(let value) = source["vin"] else { return nil }
        return canonicalVIN(value)
    }

    private static func canonicalVIN(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard value.range(of: "^[A-HJ-NPR-Z0-9]{17}$", options: .regularExpression) != nil else { return nil }
        return value
    }

    private static func identifier(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.hasPrefix("0X") { value.removeFirst(2) }
        if value.contains(":") || value.contains("-") {
            let separator: Character = value.contains(":") ? ":" : "-"
            let octets = value.split(separator: separator, omittingEmptySubsequences: false)
            guard octets.count == 6, octets.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
            value = octets.joined()
        }
        guard value.count == 12, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }

    private static func model(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 256,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }
}
