//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
#if BLUETOOTH_KEYS_ENABLED
import Foundation
import Security

/// 「把本机这把蓝牙钥匙彻底擦掉」——纯排障用。
///
/// 为什么需要它：钥匙材料分散在四个地方，人手删不干净，少删一处就会出现
/// 「删了还是连不上」的假象。这四层是：
///
/// 1. Keychain：rootKey 缓存、本机身份私钥、授权材料、开通会话
/// 2. `Documents/ta/`：`*_key`（封装的 rootKey）、`*_edf`、`*_info`
/// 3. UserDefaults：常驻开关、记住的车机 UUID、材料时间戳记录、SDK 各种开关
/// 4. 运行态：常驻循环、已建立的 BLE 链路
///
/// 刻意不动的东西：登录态（`session` / ticket）、车辆列表缓存、SDK 的封装私钥
/// （`com.ingeek.wrapping.key`，删了会让已下发的材料再也解不开）。
enum KeyMaterialReset {

    /// 本 App 自己写的四个 Keychain 命名空间。
    private static let keychainServices = [
        "cn.local.CheryControl.digitalkey.rootkey.v1",
        "cn.local.CheryControl.digitalkey.identity.v1",
        "cn.local.CheryControl.digitalkey.authorized.v1",
        "cn.local.CheryControl.digitalkey.provisioning.v1",
    ]

    /// 需要一并清掉的偏好项。VIN 保留（它不是密钥，重开一次总要填）。
    private static let defaultsKeys = [
        "dkSelfKeyDaemon",
        "dkSelfKeyPeripheralID",
        "dkKeyTimeCandidates",
        "dkKeyTimeCandidatesRaw",
        "dkKeyMaterialFirstSeen",
        "dkAutoConnect",
        "dkTakeOverLink",
        "dkTrafficTap",
    ]

    /// 本机身份私钥单独存在 `kSecClassKey` 里（applicationTag = 身份命名空间 + ".rsa-wrapping"），
    /// 不在上面那批 generic password 中。只删记录不删私钥，下一次初始化就会读到
    /// 「没记录、有私钥」而报"私钥与记录不一致，已停止以免覆盖"——SDK 的自我保护，
    /// 但表现就是配对不了。所以这里必须两边一起删。
    private static let identityNamespace = "cn.local.CheryControl.digitalkey.identity.v1"

    /// 删除本机身份的 RSA 私钥，返回 OSStatus（`errSecItemNotFound` = 本来就没有）。
    ///
    /// 记录被清掉、私钥还留着的时候，这把私钥已经关联不到任何绑定——deviceID 存在记录里——
    /// 留着只会让每次初始化都失败。所以初始化遇到"不一致"时也调它自愈。
    @discardableResult
    static func deleteIdentityPrivateKey() -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data((identityNamespace + ".rsa-wrapping").utf8),
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        return SecItemDelete(query as CFDictionary)
    }

    /// 清空并返回逐条结果，直接塞进日志里给人看。
    @MainActor
    static func wipe() -> [String] {
        var report: [String] = []

        // ① 先停常驻：否则下一轮循环会把刚删的材料再读一遍、又写回 Keychain。
        SelfKeyChannel.shared.stopDaemon(releaseToSdk: true)
        report.append("· 常驻已停，链路已还给 SDK")

        // ② Keychain
        var keychainHits = 0
        for service in keychainServices {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
            ]
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecSuccess {
                keychainHits += 1
                report.append("· 已删 Keychain：\(service.split(separator: ".").suffix(2).joined(separator: "."))")
            } else if status != errSecItemNotFound {
                report.append("✗ Keychain 删除失败 \(service)（OSStatus \(status)）")
            }
        }
        if keychainHits == 0 { report.append("· Keychain 里本来就没有钥匙材料") }

        // ②' 本机身份 RSA 私钥（kSecClassKey）。漏了这一步就会留下孤儿私钥，
        //     下一次 ② 必然报"私钥与记录不一致"。
        let keyStatus = deleteIdentityPrivateKey()
        if keyStatus == errSecSuccess {
            report.append("· 已删本机身份 RSA 私钥")
        } else if keyStatus != errSecItemNotFound {
            report.append("✗ 身份私钥删除失败（OSStatus \(keyStatus)）")
        }

        // ③ Documents/ta
        let fm = FileManager.default
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let dir = docs.appendingPathComponent("ta")
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            if files.isEmpty {
                report.append("· Documents/ta 是空的")
            } else {
                for f in files {
                    if (try? fm.removeItem(at: f)) != nil {
                        report.append("· 已删文件：\(f.lastPathComponent)")
                    } else {
                        report.append("✗ 删不掉：\(f.lastPathComponent)")
                    }
                }
            }
        }

        // ④ 偏好项
        let d = UserDefaults.standard
        let cleared = defaultsKeys.filter { d.object(forKey: $0) != nil }
        for key in defaultsKeys { d.removeObject(forKey: key) }
        if !cleared.isEmpty {
            report.append("· 已清偏好：\(cleared.joined(separator: ", "))")
        }

        report.append("✓ 本机钥匙材料已清空。下一步：重启 App → 走一次开通（00 → 35 → 31）→ 再用自研通道连一次。")
        return report
    }
}
#endif
