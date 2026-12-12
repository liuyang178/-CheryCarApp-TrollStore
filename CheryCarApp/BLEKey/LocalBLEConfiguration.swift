//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
#if BLUETOOTH_KEYS_ENABLED && canImport(UIKit)
import Foundation
import Security

public struct DKProfile: Codable, Sendable, Equatable {
    public var v: Int
    public var vin: String
    /// 车端广播名前缀，正常是 "CHR"。
    public var blePrefix: String
    /// 车端广播名后缀（12 位十六进制）——**这就是那把「名字」**。
    public var bleSuffix: String
    public var rssiThreshold: Int
    /// 状态帧里状态字的起始下标。
    public var statusOffset: Int
    public var statusLength: Int
    public var appId: String
    public var companyId: String
    public var apiBase: String
    public var apiPath: String
    public var model: String?
    public var keyId: String?
    /// 已核实的原始六字节 BLE ID；不是广播名后缀。旧配置缺失时保留 nil。
    public var rawBLEIdentifier: String?
    /// 原厂配对码算法类型；缺失不猜测为 2。
    public var pairCodeType: Int?
    /// 原厂广播名称派生类型；提供时必须与本机已支持的类型一致。
    public var bleNameType: Int?
    /// 领料服务（00/35/31）的两个凭据，12-05 起改为随配置下发：
    /// - `dkFingerprint`：请求头里的应用指纹
    /// - `dkParamKey`：请求体 AES 密钥的 base64（16 字节）
    ///
    /// 这两个值以前写死在 `DigitalKeyConstants` 里，`strings` 一眼可见。
    /// 可空是刻意的：老配置没有这两项时，领料会明确报「配置缺应用指纹」，
    /// 而不是悄悄回落到源码里的旧值。
    public var dkFingerprint: String?
    public var dkParamKey: String?
    /// 过期时间（Unix 秒）。本地配置的有效期，由使用者自行维护。
    public var exp: TimeInterval

    public var bleFullName: String { blePrefix + bleSuffix }

    public var isExpired: Bool { Date().timeIntervalSince1970 > exp }
    /// 提前一小时算「快过期」，避免正好在车边失效。
    public var needsRenew: Bool { Date().timeIntervalSince1970 > exp - 3600 }
    /// 领料要用的两个凭据齐不齐。老配置（12-05 之前下发的）没有这两项。
    public var hasProvisioningInterop: Bool {
        !(dkFingerprint ?? "").isEmpty && !(dkParamKey ?? "").isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case v, vin, blePrefix, bleSuffix, rssiThreshold, statusOffset, statusLength
        case appId, companyId, apiBase, apiPath, model, keyId, exp
        case dkFingerprint, dkParamKey
        case rawBLEIdentifier, pairCodeType, bleNameType
    }
}


/// Local configuration only. This does not grant vehicle-key authorization.
public enum DKProfileStore {
    private static let lock = NSLock()
    private static var current: DKProfile?
    public static var active: DKProfile? { lock.lock(); defer { lock.unlock() }; return current }
    public static var strictMode: Bool { true }
    public static var lastFailure: String? { "请先保存当前车辆的本地配置；官方钥匙授权另行校验。" }
    private static func query(_ vin: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "zhilian.ble.local-config.v1", kSecAttrAccount as String: vin]
    }
    public static func activate(_ profile: DKProfile?) { lock.lock(); current = profile; lock.unlock() }
    public static func cached(vin: String) -> DKProfile? {
        var q = query(vin); q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let profile = try? JSONDecoder().decode(DKProfile.self, from: data),
              profile.vin == vin, !profile.isExpired else { return nil }
        return profile
    }
    public static func authorizedProfile(vin: String) -> DKProfile? {
        // Compatibility name: local configuration is not an authorization receipt.
        if let p = active, p.vin == vin, !p.isExpired { return p }
        return cached(vin: vin)
    }
    public static func ensure(vin: String, force: Bool = false) async -> Bool {
        guard let profile = authorizedProfile(vin: vin) else { return false }
        activate(profile); return true
    }
    public static func saveLocal(_ profile: DKProfile, expectedVIN: String) throws {
        guard profile.vin == expectedVIN, profile.vin.range(of: "^[A-HJ-NPR-Z0-9]{17}$", options: .regularExpression) != nil,
              !profile.isExpired, profile.bleSuffix.count == 12,
              profile.bleSuffix.allSatisfy({ $0.isHexDigit }), !profile.blePrefix.isEmpty else {
            throw VehicleShortcutError("本地配置无效：检查 VIN、12 位广播名后缀和有效期。")
        }
        let data = try JSONEncoder().encode(profile)
        let q = query(profile.vin)
        let attrs: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var added = q; attrs.forEach { added[$0.key] = $0.value }
            guard SecItemAdd(added as CFDictionary, nil) == errSecSuccess else { throw VehicleShortcutError("无法保存本地配置。") }
        } else if status != errSecSuccess { throw VehicleShortcutError("无法更新本地配置。") }
        activate(profile)
    }
}
#endif
