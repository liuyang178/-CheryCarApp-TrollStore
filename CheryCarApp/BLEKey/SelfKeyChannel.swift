//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
#if BLUETOOTH_KEYS_ENABLED
import Foundation
import CoreBluetooth
import ObjectiveC
import CommonCrypto
import CryptoKit
import Security
#if canImport(CheryBLEKeySDK)
import CheryBLEKeySDK
#endif

// MARK: - 错误

/// 自研通道里所有会失败的地方都收敛到这一个枚举，消息直接给人看：
/// 哪里断了、下一步该干嘛。不打英文缩写，也不抛裸 NSError。
enum SelfKeyError: LocalizedError {
    case bluetooth(String)
    case material(String)
    case noDevice
    case connectTimeout
    case gatt(String)
    case writeFailed(String)
    case noResponse(String)
    case crypto(String)
    case disconnected
    case sessionExpired
    /// 车端要求加密链路，而本机没有可用的配对记录 —— 只能在车机上取码配对一次。
    case pairingRequired

    var errorDescription: String? {
        #if DIST_BUILD
        // 发行版只说人话，不回显帧类型、字段名、算法步骤。
        switch self {
        case .noDevice: return "附近没找到这台车，站到车边 2–3 米再试。"
        case .connectTimeout: return "连接超时，稍后会自动重试。"
        case .disconnected, .sessionExpired: return "连接已断开，正在重连。"
        case .pairingRequired: return SelfKeyChannel.pairingGuidance
        default: return "这次没有连上，请重试。"
        }
        #else
        switch self {
        case let .bluetooth(t): return t
        case let .material(t): return t
        case .noDevice: return "附近没扫到 CHR 开头的车。站到车边 2–3 米再试。"
        case .connectTimeout: return "连接超时。请靠近车辆后重试；仍未完成时导出本次连接记录核对。"
        case let .gatt(t): return "GATT 不符合预期：\(t)"
        case let .writeFailed(t): return "写入 FFF1 失败：\(t)"
        case let .noResponse(t): return "车端没回应：\(t)"
        case let .crypto(t): return "密码学步骤失败：\(t)"
        case .disconnected: return "链路断开"
        case .sessionExpired: return "会话超时"
        case .pairingRequired: return "车端要求加密链路，本机没有有效配对记录（insufficient authentication / encryption 或 peerRemovedPairingInformation）。\n" + SelfKeyChannel.pairingGuidance
        }
        #endif
    }
}

// MARK: - 加解密

/// 车端用的全是 CommonCrypto 里那几样老东西：AES-CBC（无填充）、AES-ECB、CMAC。
/// 这里只做最薄的一层包装，参数一个都不改写。
enum DKCrypto {

    static let zeroIV = Data(repeating: 0, count: 16)

    static func aesCBC(_ input: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        try aes(input, key: key, iv: iv, encrypt: encrypt, ecb: false)
    }

    static func aesECB(_ input: Data, key: Data, encrypt: Bool = true) throws -> Data {
        try aes(input, key: key, iv: zeroIV, encrypt: encrypt, ecb: true)
    }

    private static func aes(_ input: Data, key: Data, iv: Data,
                            encrypt: Bool, ecb: Bool) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var out = Data(count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBuf -> CCCryptorStatus in
            input.withUnsafeBytes { inBuf -> CCCryptorStatus in
                key.withUnsafeBytes { keyBuf -> CCCryptorStatus in
                    iv.withUnsafeBytes { ivBuf -> CCCryptorStatus in
                        CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(ecb ? kCCOptionECBMode : 0),
                                keyBuf.baseAddress, key.count,
                                ecb ? nil : ivBuf.baseAddress,
                                inBuf.baseAddress, input.count,
                                outBuf.baseAddress, outBuf.count, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw SelfKeyError.crypto("AES 返回 \(status)") }
        out.removeSubrange(moved..<out.count)
        return out
    }

    /// 车端的填充是 `0x80` + 若干 `0x00`，补到 16 的整数倍，不是 PKCS#7。
    static func pad80(_ data: Data) -> Data {
        var out = data
        out.append(0x80)
        while out.count % 16 != 0 { out.append(0) }
        return out
    }

    static func stripPad80(_ data: Data) -> Data? {
        guard let last = data.lastIndex(where: { $0 != 0 }), data[last] == 0x80 else { return nil }
        return data.prefix(upTo: last)
    }

    /// RFC 4493 CMAC。下行状态帧带 16 字节标签；
    /// 现在只解密不上行，先留着给第二段（发控车指令）用。
    static func cmac(key: Data, message: Data) throws -> Data {
        let zero = Data(repeating: 0, count: 16)
        let l = try aesECB(zero, key: key)

        func shift(_ input: Data) -> Data {
            var out = Data(repeating: 0, count: input.count)
            var carry: UInt8 = 0
            for i in stride(from: input.count - 1, through: 0, by: -1) {
                let v = input[i]
                out[i] = (v << 1) | carry
                carry = (v & 0x80) != 0 ? 1 : 0
            }
            if carry == 1 { out[out.count - 1] ^= 0x87 }
            return out
        }
        let k1 = shift(l)
        let k2 = shift(k1)

        var blocks = [Data]()
        var offset = 0
        let base = message.startIndex
        while offset < message.count {
            let end = min(offset + 16, message.count)
            blocks.append(Data(message[(base + offset)..<(base + end)]))
            offset = end
        }
        var last: Data
        if !message.isEmpty && message.count % 16 == 0 {
            last = blocks.removeLast()
            last = Data(zip(last, k1).map { $0 ^ $1 })
        } else {
            last = blocks.popLast() ?? Data()
            last.append(0x80)
            while last.count < 16 { last.append(0) }
            last = Data(zip(last, k2).map { $0 ^ $1 })
        }

        var state = zero
        for block in blocks + [last] {
            state = try aesECB(Data(zip(state, block).map { $0 ^ $1 }), key: key)
        }
        return state
    }
}

// MARK: - 帧

/// BLE 上跑的是自有帧格式：`[type][cmd][len BE][id BE][payload]`。
/// `len` 对单帧消息等于 payload 长度；对分片首帧等于整条消息总长
/// （218 字节的认证载荷首片就写 0x00da），后续分片写本片长度。
struct DKFrame {
    let type: UInt8
    let cmd: UInt8
    let messageId: UInt16
    let payload: Data

    static func encode(type: UInt8, cmd: UInt8, messageId: UInt16,
                       payload: Data, declaredLength: Int? = nil) -> Data {
        let len = UInt16(clamping: declaredLength ?? payload.count)
        var out = Data([type, cmd,
                        UInt8(len >> 8), UInt8(len & 0xff),
                        UInt8(messageId >> 8), UInt8(messageId & 0xff)])
        out.append(payload)
        return out
    }

    static func parse(_ data: Data) -> DKFrame? {
        guard data.count >= 6 else { return nil }
        let base = data.startIndex
        let id = UInt16(data[base + 4]) << 8 | UInt16(data[base + 5])
        return DKFrame(type: data[base], cmd: data[base + 1], messageId: id,
                       payload: Data(data[(base + 6)...]))
    }

    /// 应答帧 payload 前 4 字节是 `[序号2][回显 type][状态]`，状态 0xfa / 0xfb 都算成功。
    var responseStatus: UInt8? {
        payload.count >= 4 ? payload[3] : nil
    }

    var hexBrief: String {
        let head = payload.prefix(24).dkHex
        return String(format: "%02x %02x len=%d id=%04x %@%@",
                      type, cmd, payload.count, messageId, head,
                      payload.count > 24 ? " …" : "")
    }
}

// MARK: - 钥匙材料

// MARK: - 领料桥（本机 op31 → 自研通道）

#if canImport(CheryBLEKeySDK)
/// 把「我们自己 ④ 领到的材料」翻译成自研通道要的两样东西：rootKey 和认证载荷（info 147 + df，df 可变）。
///
/// 断点在哪：自研通道只认 `Documents/ta/` 下的 `_key|_edf|_info`，而那是官方 App 走
/// SDK 的 `downloadSharedSecureKey:` 写下的。我们自己的 op31 只把材料存进 Keychain
/// （`authorized.v1`），两边没有交集——于是云端开通能跑完，自研通道却报"没找到钥匙材料"。
///
/// 这里按 op31 的原始字段复原同一份东西，不碰 SDK 运行时、不碰 Documents/ta：
///   encKey（INGEEK 容器）→ 本机身份 RSA-OAEP 解包 → rootKey
///   df(可变) ‖ vckInfo(147B)                    → 认证载荷（df 实测有 70 / 71 两种）
enum SelfKeyMaterialBridge {
    private static let authorizedService = "cn.local.CheryControl.digitalkey.authorized.v1"
    private static let identityService = "cn.local.CheryControl.digitalkey.identity.v1"

    struct Material {
        let rootKey: Data
        let payload: Data
    }

    static func load() throws -> Material {
        guard let raw = try readKeychain(authorizedService, account: "classic-key-v1") else {
            throw SelfKeyError.material("本机还没领到钥匙材料：先去「蓝牙钥匙」页把 ②③④ 走完。")
        }
        guard let object = try? JSONSerialization.jsonObject(with: raw),
              let root = object as? [String: Any],
              let fields = root["payload"] as? [String: Any],
              let vckInfoHex = fields["vckInfo"] as? String,
              let dfHex = fields["df"] as? String,
              let encKeyHex = fields["encKey"] as? String,
              let vckInfo = Data(dkHex: vckInfoHex),
              let df = Data(dkHex: dfHex),
              let encKey = Data(dkHex: encKeyHex) else {
            #if DIST_BUILD
            throw SelfKeyError.material("这份钥匙不完整，需要重新领取。")
            #else
            throw SelfKeyError.material("钥匙材料结构不认识（不是 op31 的 vckInfo/df/encKey）。")
            #endif
        }
        // SDK 只约束 info 必须 147B、两段合计不超过 508B；df 是可变的
        // （实际见过 70 和 71 两种）。之前把 71 写死，导致领到的料被判成"长度不对"。
        guard vckInfo.count == 147 else {
            throw SelfKeyError.material("认证材料里 info 应为 147B，实际 \(vckInfo.count)B。")
        }
        guard !df.isEmpty, df.count + vckInfo.count <= 508 else {
            throw SelfKeyError.material("认证材料长度不对（df \(df.count)B / info \(vckInfo.count)B，合计应 ≤ 508B）。")
        }
        guard encKey.count > 15, encKey.prefix(6) == Data("INGEEK".utf8) else {
            throw SelfKeyError.material("钥匙包不是 INGEEK 容器。")
        }
        let storage = try IngeekTargetIdentityKeychain(namespace: identityService)
        guard let identity = try? IngeekTargetDeviceIdentity.loadExisting(
            backend: .recoveredAndroidSoftwareClassic, storage: storage) else {
            throw SelfKeyError.material("本机身份不在了：先去「蓝牙钥匙」页点 ② 重新注册。")
        }
        let envelope = try IngeekWrappedKeyEnvelope(der: encKey.subdata(in: 15..<encKey.count))
        do {
            let rootKey = try identity.unwrapTargetBoundMaterial(envelope, profile: .sha1MGF1SHA1)
            guard rootKey.count == 16 || rootKey.count == 32 else {
                #if DIST_BUILD
                throw SelfKeyError.material("这份钥匙不完整，需要重新领取。")
                #else
                throw SelfKeyError.material("材料长度 \(rootKey.count)B，不符合预期。")
                #endif
            }
            return Material(rootKey: rootKey, payload: df + vckInfo)
        } catch let error as SelfKeyError {
            throw error
        } catch {
            #if DIST_BUILD
            throw SelfKeyError.material("这份钥匙用不了，需要重新领取。")
            #else
            throw SelfKeyError.material("材料与本机身份对不上（多半是领料之后又重置过身份），回第 1 步重走 ②③④。原始错误：\(error)")
            #endif
        }
    }

    /// 钥匙串里有没有那份授权材料（④ 领回来的原始密文包）。
    static func credentialPresent() -> Bool {
        (try? readKeychain(authorizedService, account: "classic-key-v1")) != nil
    }

    private static func readKeychain(_ service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw SelfKeyError.material("读钥匙串失败（OSStatus \(status)），确认设备已解锁。")
        }
        return result as? Data
    }
}
#endif

/// All App BLE entry points require a successful, unexpired server receipt.
/// Neither a typed code nor a configuration from an internal test grants access.
enum KeyAccessGate {
    static func unlocked(vin: String) -> Bool {
        DKProfileStore.authorizedProfile(vin: vin) != nil
    }
}


/// rootKey 的两个来源，互为备份：
/// 1. `Documents/ta/<设备号><VIN>_key`（官方 App 走 SDK 写下的）；
/// 2. 本机 ④ 领到、存在 Keychain `authorized.v1` 里的那份现解。
///
/// 两者都要**逐个试**：先有的那个可能是上一次身份留下的旧文件，解不开不能就此判死刑。
///
/// 解包这条路完全不经过 IngeekDK：RSA 私钥就在 Keychain 里（tag `com.ingeek.wrapping.key`），
/// 用 Security 解出 32 字节 transportKey，再用 CryptoKit 的 AES-GCM 开 16 字节 rootKey。
struct VehicleKeyMaterial {
    let rootKey: Data
    let source: String

    private static let wrappingTag = "com.ingeek.wrapping.key"

    static func load() throws -> VehicleKeyMaterial {
        // 刻意不缓存 rootKey：解出来只活在本次连接的内存里，随对象一起释放。
        // 每次连接重解一次（RSA-OAEP 约 1–3 ms），换来的是设备上不额外多留一份钥匙。
        //
        // 顺序有讲究：**本机领料优先**。它和 218B 载荷出自同一次 op31、同一把身份，
        // 两者必然配套；而 Documents/ta 里的文件可能是上一次身份留下的，rootKey 和
        // 载荷会来自不同批次。只有本机没领过料（纯官方 App 用户）才回落到 ta。
        var reasons: [String] = []

        #if canImport(CheryBLEKeySDK)
        do {
            let bridged = try SelfKeyMaterialBridge.load()
            return VehicleKeyMaterial(rootKey: bridged.rootKey, source: "本机")
        } catch {
            reasons.append("本机领料：\(Self.describe(error))")
        }
        #endif

        if let keyURL = locateKeyFile() {
            do {
                let rootKey = try unwrap(try Data(contentsOf: keyURL))
                return VehicleKeyMaterial(rootKey: rootKey, source: keyURL.lastPathComponent)
            } catch {
                reasons.append("ta/\(keyURL.lastPathComponent)：\(Self.describe(error))")
            }
        } else {
            reasons.append("Documents/ta 下没有 *_key 文件")
        }

        throw SelfKeyError.material(reasons.joined(separator: "；"))
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }

    /// 只读判断：本机现在有没有能解开、能用的材料。界面用它决定走「开通」还是「连接」。
    /// `hasCredential` 区分「压根没领过」和「领过但解不开」——后者不该再催人去领。
    static func status() -> (ready: Bool, source: String, hasCredential: Bool) {
        let present = credentialPresent()
        do {
            let material = try load()
            return (true, material.source, present)
        } catch {
            return (false, (error as? LocalizedError)?.errorDescription ?? "本机没有可用的钥匙材料", present)
        }
    }

    /// 钥匙串里有没有 ④ 领回来的那份（不管能不能解开）。
    static func credentialPresent() -> Bool {
        #if canImport(CheryBLEKeySDK)
        return SelfKeyMaterialBridge.credentialPresent()
        #else
        return false
        #endif
    }

    static func locateKeyFile() -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("ta")
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
        return files.filter { $0.lastPathComponent.hasSuffix("_key") }.sorted { a, b in
            modified(a) > modified(b)
        }.first
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// INGEEK 容器：`"INGEEK"` + 版本 + 位宽 + 长度 + DER。
    /// DER 是一个 SEQUENCE，6 个字段：版本、RSA 密文、GCM nonce、
    /// keyDescription（tag 0x30，56 字节，就是 GCM 的 AAD，必须原样带上）、密文、标签。
    static func unwrap(_ container: Data) throws -> Data {
        guard container.count > 15, container.prefix(6) == Data("INGEEK".utf8) else {
            throw SelfKeyError.material("钥匙材料不是 INGEEK 容器。")
        }
        let bytes = [UInt8](container.prefix(16))
        let bodyLength = Int(bytes[13]) << 8 | Int(bytes[14])
        guard bodyLength > 0, container.count >= 15 + bodyLength else {
            throw SelfKeyError.material("钥匙材料长度字段不对。")
        }
        let der = container.subdata(in: 15..<(15 + bodyLength))
        let fields = try parseSequence(der)
        guard fields.count >= 6 else {
            throw SelfKeyError.material("钥匙材料字段不足（\(fields.count) 个）。")
        }
        let ciphertext = fields[1].value
        let nonce = fields[2].value
        let keyDescription = fields[3].encoded
        let encryptedKey = fields[4].value
        let tag = fields[5].value

        guard let wrappingKey = loadWrappingKey() else {
            #if DIST_BUILD
            throw SelfKeyError.material("本机的钥匙不完整，需要重新领取。")
            #else
            throw SelfKeyError.material("Keychain 里没有包装私钥（com.ingeek.wrapping.key）。它由官方 SDK 创建，重装 App 不会丢；真没了只能重新领料。")
            #endif
        }
        var error: Unmanaged<CFError>?
        guard let plain = SecKeyCreateDecryptedData(
            wrappingKey, .rsaEncryptionOAEPSHA1, ciphertext as CFData, &error) as Data? else {
            throw SelfKeyError.material("RSA-OAEP 解不开包装密钥：\(error?.takeRetainedValue().localizedDescription ?? "未知")")
        }
        guard plain.count >= 32 else {
            throw SelfKeyError.material("transportKey 长度异常（\(plain.count) 字节）。")
        }

        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: encryptedKey, tag: tag)
            let opened = try AES.GCM.open(box, using: SymmetricKey(data: plain.prefix(32)),
                                          authenticating: keyDescription)
            guard opened.count == 16 else {
                throw SelfKeyError.material("材料长度异常（\(opened.count) 字节）。")
            }
            return opened
        } catch let error as SelfKeyError {
            throw error
        } catch {
            throw SelfKeyError.material("AES-GCM 校验失败（AAD 或 transportKey 不对）。")
        }
    }

    struct TLVField {
        let tag: UInt8
        let value: Data
        let encoded: Data
    }

    static func parseSequence(_ der: Data) throws -> [TLVField] {
        func readTLV(_ data: Data, _ index: inout Data.Index) -> (UInt8, Data, Data)? {
            guard index < data.endIndex else { return nil }
            let start = index
            let tag = data[index]
            index = data.index(after: index)
            guard index < data.endIndex else { return nil }
            var length = Int(data[index])
            index = data.index(after: index)
            if length & 0x80 != 0 {
                let n = length & 0x7f
                guard n > 0, n <= 4, data.distance(from: index, to: data.endIndex) >= n else { return nil }
                var value = 0
                for _ in 0..<n {
                    value = value << 8 | Int(data[index])
                    index = data.index(after: index)
                }
                length = value
            }
            guard data.distance(from: index, to: data.endIndex) >= length else { return nil }
            let end = data.index(index, offsetBy: length)
            let value = data[index..<end]
            index = end
            return (tag, Data(value), data[start..<end])
        }

        var cursor = der.startIndex
        guard let (tag, body, _) = readTLV(der, &cursor), tag == 0x30 else {
            throw SelfKeyError.material("钥匙材料不是 DER SEQUENCE。")
        }
        var fields = [TLVField]()
        var index = body.startIndex
        while index < body.endIndex {
            guard let (t, v, e) = readTLV(body, &index) else {
                throw SelfKeyError.material("钥匙材料 TLV 截断。")
            }
            fields.append(TLVField(tag: t, value: v, encoded: Data(e)))
        }
        return fields
    }

    private static func loadWrappingKey() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(wrappingTag.utf8),
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return (item as! SecKey)
    }

    // 曾经把 rootKey 缓存进钥匙串，换启动速度。现在不做了：
    // 钥匙在设备上只该有「加密后的那一份」，解出来的明文不留第二份。
    // service / account 仍保留，只用于清理历史版本留下的缓存。
    private static let legacyCacheService = "cn.local.CheryControl.digitalkey.rootkey.v1"

    /// 删掉旧版本可能还留着的 rootKey 缓存。
    static func purgeLegacyCache() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyCacheService,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 认证载荷

/// `ta_edf.bin` ‖ `ta_info.bin`(147)，逐字节等于官方 SDK 写出去的东西；edf 长度可变（见过 70 / 71）。
/// 这两个文件在 `Documents/ta/<设备号><VIN>_edf|_info`，跟 rootKey 同源：
/// 不需要联网、不消耗额度、更不需要 SDK。
enum AuthorizationPayload {
    static func load() throws -> Data {
        // 和 rootKey 同一优先级：本机领料优先，避免 rootKey 来自 op31、载荷却来自旧 ta 批次。
        #if canImport(CheryBLEKeySDK)
        if let bridged = try? SelfKeyMaterialBridge.load() { return bridged.payload }
        #endif
        return try loadFromTA()
    }

    private static func loadFromTA() throws -> Data {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw SelfKeyError.material("拿不到沙盒目录。")
        }
        let dir = docs.appendingPathComponent("ta")
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            throw SelfKeyError.material("Documents/ta 不存在，先让官方 App 领一次料。")
        }
        func newest(_ suffix: String) -> URL? {
            files.filter { $0.lastPathComponent.hasSuffix(suffix) }.sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da > db
            }.first
        }
        guard let edfURL = newest("_edf"), let infoURL = newest("_info") else {
            throw SelfKeyError.material("缺 ta_edf / ta_info 文件。")
        }
        let edf = try Data(contentsOf: edfURL)
        let info = try Data(contentsOf: infoURL)
        guard !edf.isEmpty, info.count == 147, edf.count + info.count <= 508 else {
            throw SelfKeyError.material("认证材料长度不对（edf \(edf.count)B / info \(info.count)B；info 应 147B，合计 ≤ 508B）。")
        }
        return edf + info
    }
}

// MARK: - 材料时间戳（隐蔽记录，不展示）

/// 只在日志里留一行、并存进 UserDefaults，界面上不显示。
/// 目的：将来材料真过期时，能立刻拿这段记录去核对是哪个字段、什么时候失效。
/// 现在不做字段语义假设，只把「像时间戳的东西」找出来，标清楚位置与大端/小端。
enum KeyMaterialValidity {

    /// 2024-01-01 … 2036-01-01，落在这个区间的 uint32 才当候选。
    private static func plausible(_ t: Int) -> Bool {
        t > 1_704_067_200 && t < 2_082_758_400
    }

    private static func stamp(_ t: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }

    static func inspect() -> String {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return "拿不到沙盒目录"
        }
        let dir = docs.appendingPathComponent("ta")
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return "Documents/ta 不存在（还没领过料）" }

        let infos = files.filter { $0.lastPathComponent.hasSuffix("_info") }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return da > db
        }
        guard let url = infos.first, let info = try? Data(contentsOf: url) else {
            return "没有可读的 _info 文件"
        }
        let bytes = [UInt8](info)
        var hits: [String] = []
        var raw: [String] = []
        if bytes.count >= 4 {
            for i in 0...(bytes.count - 4) {
                let be = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
                let le = Int(bytes[i + 3]) << 24 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 1]) << 8 | Int(bytes[i])
                if plausible(be) {
                    hits.append("\(stamp(be))@\(i)BE")
                    raw.append("\(i):BE:\(be)")
                }
                if plausible(le), le != be {
                    hits.append("\(stamp(le))@\(i)LE")
                    raw.append("\(i):LE:\(le)")
                }
            }
        }

        // 材料落盘时间当「首次见到」，以后再算用了多久。
        let firstSeenKey = "dkKeyMaterialFirstSeen"
        var firstSeen = UserDefaults.standard.object(forKey: firstSeenKey) as? Date
        if firstSeen == nil,
           let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
            firstSeen = mod
            UserDefaults.standard.set(mod, forKey: firstSeenKey)
        }
        UserDefaults.standard.set(hits, forKey: "dkKeyTimeCandidates")
        UserDefaults.standard.set(raw, forKey: "dkKeyTimeCandidatesRaw")

        let head = "info \(bytes.count)B"
        let seen = firstSeen.map { "，落盘 \(stamp(Int($0.timeIntervalSince1970)))" } ?? ""
        if hits.isEmpty {
            return "\(head)\(seen)，材料里没有像时间的字段（可能由车端按会话判有效期）"
        }
        let uniq = Array(NSOrderedSet(array: hits)) as? [String] ?? hits
        return "\(head)\(seen)，时间候选 \(uniq.prefix(6).joined(separator: " / "))"
    }
}

// MARK: - 自研通道

/**
 完全不走 IngeekDK 的一条链路：扫描 → 连接 → 订 FFE1/FFF2 → 能力查询 → 认证 → 会话 → 收状态帧。

 为什么这件事有意义：SDK 那 8.5MB 里真正跟车端相关的只有三层——
 GATT 参数（可缓存）、密钥开通（rootKey）、会话（AES-CBC）。
 前两层已经落在我们手里，第三层的握手只用到 rootKey 和两个本地文件，
 所以整条链路可以在没有任何 SDK 代码参与的情况下重建。

 成功判据：日志出现「会话建立」，之后每 10 秒收到一帧 144B 的 `0x10/a1`。
 这一步不发任何控车指令，车不会动。
 */
@MainActor
final class SelfKeyChannel: NSObject, ObservableObject {

    enum Phase: String {
        case idle, preparing, scanning, connecting, discovering, handshaking, session, finished, failed
        /// 车端要求先做一次系统配对，配对码只在车机上显示。此时不应再自动重连。
        case pairing

        var title: String {
            switch self {
            case .pairing: return "等待配对"
            case .idle: return "待机"
            case .preparing: return "准备材料"
            case .scanning: return "扫描广播"
            case .connecting: return "连接中"
            case .discovering: return "枚举 GATT"
            case .handshaking: return "握手中"
            case .session: return "会话已建立"
            case .finished: return "结束"
            case .failed: return "失败"
            }
        }
    }

    static let shared = SelfKeyChannel()

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var detail = "还没跑过。"
    @Published private(set) var sessionEstablished = false
    @Published private(set) var frameCount = 0
    /// Only status frames whose CMAC was verified; diagnostic fallback decodes
    /// must not make the user-facing connection appear confirmed.
    @Published private(set) var verifiedFrameCount = 0
    @Published private(set) var lines: [String] = []
    @Published private(set) var running = false

    var isConnectionVerified: Bool {
        running && linkAlive && sessionEstablished && verifiedFrameCount > 0
    }

    /// Lets the user page avoid presenting another vehicle's live connection.
    var vehicleVIN: String { pairingVIN }

    var userStatusTitle: String {
        if isConnectionVerified { return "已连接车辆" }
        if needsPairing || phase == .pairing { return "等待系统配对" }
        switch phase {
        case .idle: return sessionEstablished ? "已断开" : "未连接"
        case .preparing: return "正在准备钥匙"
        case .scanning: return "正在查找车辆"
        case .connecting: return "正在连接车辆"
        case .discovering, .handshaking: return "正在验证钥匙"
        case .session: return running && linkAlive ? "等待车辆确认" : "已断开"
        case .finished: return "已断开"
        case .failed: return "连接未完成"
        case .pairing: return "等待系统配对"
        }
    }

    var userStatusMessage: String {
        if isConnectionVerified {
            return "钥匙验证通过，已收到车辆状态。车门是否解锁请以实车反馈为准。"
        }
        if needsPairing || phase == .pairing {
            return "系统弹出配对请求时，输入本页当次显示的六位配对码。已配对的设备可能无需再次输入。"
        }
        switch phase {
        case .idle, .finished:
            return "靠近车辆后点击连接。"
        case .preparing, .scanning, .connecting, .discovering, .handshaking:
            return "请靠近车辆，并保持手机蓝牙开启。"
        case .session:
            return running && linkAlive ? "钥匙会话已建立，正在等待车辆状态，请稍候。" : "连接已断开，可重新连接。"
        case .failed:
            return "请靠近车辆并确认蓝牙已开启，再重试连接。仍未完成时可分享连接记录。"
        case .pairing:
            return "请按系统提示完成配对。"
        }
    }

    /// 车端要求先做一次系统配对。置位后不再自动重连，界面负责把做法讲清楚。
    @Published private(set) var needsPairing: Bool = UserDefaults.standard.bool(forKey: SelfKeyChannel.pairingKey)

    /// 连接前从广播里算出来的配对码。车端一旦被连上就停止广播，所以码只能提前取；
    /// 系统配对框弹出时没法切页面，码必须已经在屏幕最上面挂住。
    @Published private(set) var pairingCode: String?
    /// 同一条广播的四种取法，主候选不对时人工再试。
    @Published private(set) var pairingAlternatives: [PairCode.Candidate] = []
    /// 这一次会话的新鲜数原文，报告和界面都要用。
    @Published private(set) var pairingNonce = ""
    /// 这个码是从哪一段广播算出来的：连接前扫到的，还是连上之后车端新公布的那条。
    /// 界面要写出来，因为只有后者才可能是这次配对真正在用的种子。
    @Published private(set) var pairingSource = ""

    /// 这一轮实际用哪一条候选去写码。0 = 主候选，1… = 备选。
    /// 官方那条分支由车端的 `pairCodeType` 决定，本机预判不了，所以留成人可选。
    @Published var preferredCodeIndex: Int = 0

    /// 这一轮真正写回车端的码：主候选不对时换成用户在界面上选中的那条。
    /// 官方通道连车之前，把「我们自己从广播算出来的码」交给界面展示。
    ///
    /// 为什么需要：SDK 的 `pairCode` 挂在 `VCKPeripheral` 上，我们在
    /// `IngeekDigitalKeyKit` 那一层读不到；可系统配对框一旦弹出来，用户必须
    /// 马上有个数字可填。算法已经用真机验证过（框里的数字 = 候选0），所以
    /// 自己算的这一份就是当前最可靠的真值。
    func adoptAdvertisedCode(_ code: String, nonce: String) {
        pairingCode = code
        pairingNonce = nonce
        pairingSource = "官方通道连车前扫到的"
    }

    var outgoingPairCode: String? {
        guard let primary = pairingCode else { return nil }
        if preferredCodeIndex <= 0 { return primary }
        let index = preferredCodeIndex - 1
        guard pairingAlternatives.indices.contains(index) else { return primary }
        return pairingAlternatives[index].text
    }

    /// 广播采样里的最优一帧：iOS 对同一条广播会交替上报「精简包」和「完整包」，
    /// 只留信息量最大的那条，不然会拿 `59 07 00 00` 这种空包算出垃圾码。
    private var advScore = -1

    /// 上行原始计数（**不看帧类型**）。
    ///
    /// `frameCount` 只数 `0x10`，所以「已收 0 帧」有两种解释：车端一个字都没发，
    /// 或者发了但类型不是 0x10。这两个结论指向完全不同的排查方向，必须分开看。
    private var rxNotifyCount = 0
    private var rxNotifyBytes = 0
    /// 会话建立后收到的第一条上行内容，前 4 字节就够定性（是帧头还是别的）。
    private var rxFirstBytes = ""
    /// 每种 messageType 各收到几帧。
    private var frameTypes: [UInt8: Int] = [:]

    /// 会话建立的时刻，看门狗按它算「过了几秒还是没动静」。
    private var sessionOpenedAt: Date?
    /// 会话建立那一刻的上行累计值。之后的「车端有没有说话」一律按差值算：
    /// 握手那 3 包（180 字节）要是算进去，就会把一次彻底的静默误读成有数据。
    private var rxNotifyCountAtOpen = 0
    private var rxNotifyBytesAtOpen = 0

    private let serviceUUID = CBUUID(string: "FFF0")
    private let txUUID = CBUUID(string: "FFF1")
    private let rxUUID = CBUUID(string: "FFF2")
    private let sideUUID = CBUUID(string: "FFE1")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var rxChar: CBCharacteristic?

    private var candidates: [UUID: (peripheral: CBPeripheral, name: String, rssi: Int)] = [:]
    private var candidateAdvertisements: [UUID: Data] = [:]
    private var expectedName = ""

    // 等待点。全部在主线程上读写，不需要锁。
    private var scanWaiter: CheckedContinuation<Void, Never>?
    private var connectWaiter: CheckedContinuation<Bool, Never>?
    private var discoverWaiter: CheckedContinuation<Bool, Never>?
    private var notifyWaiter: CheckedContinuation<Void, Never>?
    private var writeWaiter: CheckedContinuation<Bool, Never>?
    private var writeReceipts = SelfKeyWriteReceiptTracker()
    private var deferredPairCodeReason: String?
    private var stateWaiter: CheckedContinuation<Void, Never>?
    private var frameWaiter: (match: (DKFrame) -> Bool, cont: CheckedContinuation<DKFrame?, Never>)?

    /// 扫描期间反复踢 SDK 的重连，避免拉锯。
    private var evictTimer: Timer?
    private var evictRounds = 0

    /// 没人等的帧先存这里，避免"车端回得比我们挂等待更快"导致丢帧。
    private var pendingFrames: [DKFrame] = []

    /// 三段观察期间：把车端每一个上行字节都单独记一行（不建会话也要看得见）。
    private var pairProbeRunning = false

    /// 链路建立的时刻。断开时按它算「活了多久」——车端在 5~8 秒就踢，
    /// 基本就是 SMP 配对失败（旧绑定不一致），不是协议问题。
    private var linkOpenedAt: Date?

    private var buffer = Data()

    /// 车上除 FFF0 之外的服务与特征（只读收集，用于在日志里写出全貌）。
    /// 目的只有一个：找出「写下去会要求加密/鉴权」的特征 —— 那是 iOS 唯一肯弹
    /// 系统配对框的入口（CoreBluetooth 没有「请配对」这种 API）。
    private var otherChars: [String: [CBCharacteristic]] = [:]
    /// 还有几个服务的特征没发现完。全量发现是异步的，要等齐了再放行，
    /// 否则 FFE1 还没被发现就去 setNotifyValue，等于没订。
    private var awaitingChars = 0

    /// 官方那条路的「把配对码写回车端」只做一次：写第二遍等于把车端的等待状态重置。
    private var didWritePairCode = false
    /// 配对期间是否在持续收广播。
    ///
    /// 官方 `startReceivePairCodeAdvertisement` 起的扫描是不停的：每来一条广播就重算一次码
    /// 覆盖掉旧的，等到 `0x40` 那一刻才写——写的是**当时最新**那条。我们原来是连车前扫 12 秒
    /// 挑一帧、之后一直沿用，车端要是中途换数，我们就永远在写一条过期的码。
    private var pairingWatchActive = false
    /// 本轮已经写了几次码、最后一次写的值。中途换数允许再写一次，但不许无限写。
    private var pairCodeWriteCount = 0
    private var lastWrittenCode: String?
    /// Retain the exact current-round write value through session establishment;
    /// the visible value stays in sync until pairing completes or the link ends.
    @Published private var pendingPairCode: String?

    /// The display and the next write use the same current-round value.
    var displayedPairingCode: String? {
        guard running,
              SelfKeyFlowPolicy.shouldObservePairing(pairedStatusReceived: receivedPairedStatus,
                                                     verifiedFrameCount: verifiedFrameCount) else { return nil }
        return pendingPairCode ?? outgoingPairCode
    }
    /// 这条 `pendingPairCode` 是从哪个新鲜数算出来的。车端连上后换数时用它判断
    /// 「是不是真的换了」，避免同一条广播把码反复刷成一样又写一遍。
    private var pendingPairNonce = ""
    /// 连上之后车端有没有重新公布过新鲜数。只有这一条成立，才说明它真进了配对窗口。
    private var pairCodeConfiguration: PairCode.Configuration?
    private var postConnectNonceSeen = false
    /// 本轮观察记录（车端吐了哪些状态字节、写码有没有被拒），全诊断汇总用。
    private var roundStatus: [String] = []
    private var receivedPairedStatus = false
    private var roundWriteError: String?
    /// 裸写（4 字节，没有帧头）正在飞，`didWriteValueFor` 回来时要认领，别错当成 send() 的回执。
    private var bareWriteInFlight = false
    /// 车端这次有没有主动开口要码（状态字节高半字节 4）。
    private var sawPairRequest = false

    /// ④ 加密权限扫描：正在扫、每个特征的结果（键是特征 UUID 字符串）。
    private var sweepActive = false
    private var sweepResults: [String: String] = [:]
    private var sweepOrder: [String] = []
    /// 扫描时把每个特征**读到的内容**也留一份：光有「明文可读 92 字节」没用，
    /// 92 字节本身才是线索（FFF2 可读这件事此前从没被利用过）。
    private var sweepBodies: [String: Data] = [:]
    /// 我们自己 cancel 掉连接时置位。否则「本轮跑完主动断开」会被记成
    /// 「车端断开」，看起来像被踢，误导判断。
    private var intentionalShutdown = false

    /// 自研配对状态机（等价 IngeekPairingState），按 VIN 隔离。
    private(set) var pairingState = SelfPairingState()
    private var pairingVIN = ""

    private var sessionKey: Data?
    private var sessionCounter: Data?
    private var cracker: DataFrameCracker?
    /// 自研指令的消息序号。车端只要求同一会话内不重复，从 0x0100 起就够。
    private var nextCommandId: UInt16 = 0x0100

    /// 本次会话要握在手里的时长（秒）。用于在日志里告诉用户「还能去拉门」有多久。
    private var sessionHoldSeconds: Double = 0

    // MARK: 常驻模式（后台保持会话 = 走近自动解锁）

    /// 常驻开关持久化在 UserDefaults，App 被杀后重新拉起也能自己恢复。
    static let daemonKey = "dkSelfKeyDaemon"
    /// 系统级 central 恢复标识：后台被回收后，iOS 会用这个 key 把 manager 还给我们。
    static let restoreKey = "cn.local.CheryControl.selfkey.central"

    /// 「车端要求先配对」的持久化标记。
    ///
    /// 这台车的蓝牙要求加密链路。手机这边一旦在系统设置里「忽略此设备」，
    /// 配对记录就被删了，而车端仍然记着这台手机 —— 再次连接时车端会用旧密钥
    /// 发起加密，iOS 发现钥匙对不上，就弹出配对框要求输入「显示在车上的代码」。
    /// 这套流程 App 无法代劳（CoreBluetooth 没有提供输入配对码的接口），
    /// 只能由用户去车机屏幕取码完成一次。所以这里只负责「发现 + 停手 + 说清楚」。
    static let pairingKey = "dkSelfKeyNeedsPairing"

    /// 给界面和错误提示共用的一段说明，避免两处文案跑偏。
    static let pairingGuidance = """
    当前链路要求系统配对。请先确认本车配对参数，使用本页当次显示的六位码填写系统弹窗。没有显示码时不要反复尝试旧码，请导出本次日志核对。系统是否沿用配对记录由手机和车端共同决定。
    """

    @Published private(set) var daemonRunning = false
    private var daemonTask: Task<Void, Never>?
    /// 链路是否活着。判断靠 CB 回调，不靠 `running`（后者是 UI 语义）。
    private var linkAlive = false
    /// 最近一次收到状态帧的时间。超过 35 秒没帧就认为会话已死。
    private var lastFrameAt: Date?
    /// 常驻循环的轮次，只用于日志与界面。
    @Published private(set) var cycleIndex = 0

    /// 上次连成功的车机 UUID。常驻模式靠它「直连」，不再依赖扫到广播。
    /// 这是 App 在后台被挂起后还能连上的关键：对一个已知外设发起 connect 后，
    /// 系统会在它重新出现时替我们完成连接并唤醒进程，不需要扫描回调。
    private static let periphKey = "dkSelfKeyPeripheralID"
    private static let periphNameKey = "dkSelfKeyPeripheralName"

    /// 「完整日志」：开着就不过滤任何一行（含车端上行、帧字节）。
    /// 默认开——排查期的日志只有自己看，看不懂等于没有。
    static var fullLogEnabled: Bool {
        UserDefaults.standard.object(forKey: "dkFullLog") as? Bool ?? true
    }
    /// 最近一次看到本车的信号强度，用来判断"是不是走近了"。
    @Published private(set) var lastRSSI: Int?
    /// 已经打过广播日志的车机，避免每 100ms 刷屏。
    private var advLogged: Set<UUID> = []
    /// 材料时间戳只查一次，避免每轮握手都刷日志。
    private var materialInspected = false
    /// 已经挂了一条 pending connect。常驻断线后立刻挂上，之后由系统替我们等车，
    /// 不要再重复 connect、也不要再扫描——后台扫描会被系统直接停掉。
    private var pendingReconnect = false

    private var logURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("selfkey.log")
    }

    /// 日志同时写一份文件：App 被系统杀掉、后台跑了一夜之后，
    /// 内存里的 `lines` 已经没了，只有文件还能复盘。
    private func persist(_ line: String) {
        guard let url = logURL else { return }
        let data = (line + "\n").data(using: .utf8) ?? Data()
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > 400_000 {
            try? data.write(to: url)          // 超了就直接重开一份，不做轮转
            return
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// 启动时把上次的日志捞回来，方便对照「上一轮是怎么断的」。
    func restoreLog() {
        guard lines.isEmpty, let url = logURL,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let tail = text.split(separator: "\n").suffix(300)
        lines = ["—— 以下为上次运行的日志（最后 \(tail.count) 行）——"] + tail.map(String.init)
    }

    /// 给外部工具（例如清理器）回填几行日志。`log` 是 private，这里开一个窄口。
    func appendExternalLog(_ rows: [String]) {
        for row in rows { log(row) }
    }

    /// 导出当前日志（优先用落盘的那份，能覆盖到被杀之前的记录）。
    func exportLogURL() -> URL? {
        #if DIST_BUILD
        let name = "蓝牙钥匙记录.txt"
        #else
        let name = "selfkey-log.txt"
        #endif
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let header = "本机蓝牙钥匙连接记录 · 由 CheryControl \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") 导出\n"
        // 闪退之后内存里的东西就没了，但 ingeek-probe.log 是逐行 fsync 落盘的。
        // 把它的尾巴附在后面，用户点一次导出就等于把崩溃现场一起发回来。
        let crashTail = IngeekVendorBridge.traceTail(4000)
        var body = header + lines.joined(separator: "\n")
        if !crashTail.isEmpty {
            body += "\n\n=== 取证尾部（官方通道步骤 / 崩溃栈） ===\n" + crashTail
        }
        // SDK 自己写的 VCKLog 落在 Documents/VCKLog 下。发行版不加载 SDK，但同一个
        // 沙盒里上次「官方通道配对成功」留下的日志还在——那里面有它算出的码、写码的
        // 时刻、车端回的每一个字节。取这一段不需要连车、不需要跑任何流程，点一次导出
        // 就有。之前所有对照都是拿我们自己算的码去猜，这里能直接拿到官方那次的真值。
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let vck = docs.appendingPathComponent("VCKLog")
            if let files = try? FileManager.default.contentsOfDirectory(at: vck, includingPropertiesForKeys: [.fileSizeKey]) {
                var block = ""
                for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(4) {
                    guard let data = try? Data(contentsOf: f), !data.isEmpty else { continue }
                    let slice = data.count > 24_000 ? data.suffix(24_000) : data[...]
                    block += "\n--- \(f.lastPathComponent)（共 \(data.count) 字节，取尾部）---\n"
                    block += String(decoding: slice, as: UTF8.self)
                    block += "\n"
                    if block.count > 90_000 { break }
                }
                if !block.isEmpty {
                    body += "\n\n=== SDK 历史日志（VCKLog，官方通道那次）===\n" + block
                }
            }
            let cache = docs.appendingPathComponent("VCKCache")
            if let items = try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.fileSizeKey]),
               !items.isEmpty {
                var list = ""
                for it in items.prefix(30) {
                    let size = (try? it.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    list += "  \(it.lastPathComponent)  \(size) 字节\n"
                }
                body += "\n\n=== VCKCache 清单（官方 SDK 留下的缓存）===\n" + list
            }
        }
        try? body.data(using: .utf8)?.write(to: tmp)
        return FileManager.default.fileExists(atPath: tmp.path) ? tmp : nil
    }

    // MARK: 对外入口

    /// - Parameters:
    ///   - expectedName: 服务端下发的完整广播名（CHR + 12 位）。为空时按 VIN 恢复本车目标；缺少资料时停止。
    ///   - vin: 只用于日志和材料选择，协议里不出现。
    ///   - monitorSeconds: 会话建立后继续监听多久（看有没有 10 秒一帧的状态上报）。
    func start(expectedName: String, vin: String, monitorSeconds: Double = 240) {
        guard KeyAccessGate.unlocked(vin: vin) else {
            fail("请先在「蓝牙钥匙本地配置」保存当前车辆的配置。")
            return
        }
        if daemonRunning {
            log("✗ 常驻正在跑，先关掉「后台常驻」再手测，否则两条路径会抢同一条链路")
            return
        }
        guard !running else { return }
        reset()
        running = true
        log("—————— 新一轮连接 ——————")
        sessionHoldSeconds = monitorSeconds
        self.expectedName = expectedName.uppercased()
        phase = .preparing
        detail = "读取本机钥匙材料…"

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.performHandshake(vin: vin, banner: "=== 自研通道（不加载 IngeekDK）===")
                await self.monitor(seconds: monitorSeconds)

                self.phase = .finished
                self.detail = "本次结束：会话\(self.sessionEstablished ? "已建立" : "未建立")，收到 \(self.frameCount) 个状态帧。"
                self.shutdown()
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                self.log("✗ \(message)")
                // 配对没做完时，别用「这次没有连上」盖掉真正的做法。
                self.phase = self.needsPairing ? .pairing : .failed
                self.detail = self.needsPairing ? SelfKeyChannel.pairingGuidance : message
                self.shutdown()
            }
        }
    }

    /// 一趟完整握手：读材料 → 抢链路 → 扫描连接 → 认证 → 建会话。
    /// 一次性跑和常驻循环共用这一段，避免两条路径慢慢跑偏。
    private func performHandshake(vin: String, banner: String) async throws {
        guard KeyAccessGate.unlocked(vin: vin) else {
            throw SelfKeyError.material("请先完成本机与当前车辆的钥匙授权。")
        }
        prepareForCycle()
        pairingVIN = vin
        let configuration = try SelfPairingConfigurationStore.resolve(vin: vin, expectedName: expectedName)
        pairCodeConfiguration = configuration
        expectedName = configuration.target.advertisedName
        pairingState.begin(vin: vin)
        // 解包是 RSA + AES-GCM，毫秒级，直接在主线程做完，省一层并发。
        let material = try VehicleKeyMaterial.load()
        let auth = try AuthorizationPayload.load()

        log(banner)
        #if !DIST_BUILD
        // 下面几条都带材料字节数、载荷构成或系统栈细节，发行版不编进来：
        // log() 里虽有过滤器，但字面量本身仍会留在二进制里，所以直接在源码层排除。
        log("VIN \(vin.isEmpty ? "(未填)" : Self.mask(vin))  期望广播名 \(expectedName.isEmpty ? "(未配置，取最强 CHR)" : expectedName)")
        log("✓ 材料已就绪（16B，标识 \(material.rootKey.prefix(4).dkHex)…）  来源 \(material.source)")
        log("✓ 握手数据 \(auth.count)B（info 147 + df \(auth.count - 147)）")
        log("· 离线自检：材料取自\(material.source)，本次认证与会话不访问网络；是否放行需以车辆反馈为准")
        if !materialInspected {
            materialInspected = true
            log("· 材料时间戳（隐蔽记录）：\(KeyMaterialValidity.inspect())")
        }
        #endif
        log("✓ 本机钥匙材料已读取，等待车辆验证")

        // 关键：SDK 跟我们同一个进程时，它的 autoLoop 会一直重连、它的 CBCentralManager
        // 也不会因为「关掉自动重连」就消失。而 takeOverLink / disconnectSession 这些调用
        // 本身就会把厂商框架 dlopen 进来——一旦装进来就撤不掉，两条路会抢同一条链路。
        //
        // 所以这里只做「框架已经在了」的补救，绝不主动把它拉进来。
        // 12-05 21:19 那次就是反例：进这里之前刚从官方通道扫过车，SDK 已经初始化，
        // 会话建完 3.3 秒车端把链路踢掉、一个状态帧都没发。
        if IngeekVendorBridge.frameworkLoaded {
            log("· 停 SDK 自动重连")
            log("⚠️ 本次启动已经加载过官方 SDK：两条路抢同一条链路，结果不作数")
            log("   杀掉 App 重开，直接进这里再连一次，才是干净的一轮")
            IngeekVendorBridge.shared.takeOverLink()
            IngeekVendorBridge.shared.stopAutoConnect()
        } else {
            log("· 本进程没有加载官方 SDK，链路只归本通道")
        }

        try await scanAndConnect()
        try await discoverAndSubscribe()
        let challenge = try await authenticate(payload: auth, rootKey: material.rootKey)
        try await openSession(challenge: challenge, rootKey: material.rootKey)
    }

    // MARK: 常驻模式

    /// 后台常驻：连上就不断，断了自己重连，会话死了重新握手。
    ///
    /// 为什么这样就等于「走近自动解锁」：车端只看会话在不在（`0x10=04`），
    /// 所以只要进程活着、链路活着，人走到车边拉门就是开的，不用点任何按钮。
    /// 21:45 的实测已经验证：会话建立 240 秒内开门、点火全部正常。
    func startDaemon(expectedName: String, vin: String) {
        guard KeyAccessGate.unlocked(vin: vin) else {
            fail("请先在「蓝牙钥匙本地配置」保存当前车辆的配置。")
            return
        }
        guard !daemonRunning else {
            log("· 常驻已在运行")
            return
        }
        guard vin.count >= 11 else {
            log("✗ VIN 不完整，常驻不启动")
            return
        }
        // 配对没做完之前不常驻：否则每一轮重连都会把系统的配对框再弹一次，
        // 用户看到的就是「框不停弹、钥匙就是不开」。
        guard !needsPairing else {
            phase = .pairing
            detail = SelfKeyChannel.pairingGuidance
            log("✗ 这台车还没完成系统配对，常驻先不开（避免反复弹配对框）")
            return
        }
        daemonRunning = true
        running = true
        cycleIndex = 0
        reset()
        self.expectedName = expectedName.uppercased()
        UserDefaults.standard.set(true, forKey: Self.daemonKey)
        phase = .preparing
        detail = "常驻启动中…"
        log("===== 自动连接已开启 =====")
        log("· 规则：连上就保持会话；断线或 35 秒没帧 → 自动重连；连续 5 次失败 → 把链路还给 SDK")

        daemonTask = Task { [weak self] in
            guard let self else { return }
            var failures = 0
            var idleRounds = 0
            while self.daemonRunning {
                self.cycleIndex += 1
                do {
                    try await self.performHandshake(
                        vin: vin,
                        banner: "--- 第 \(self.cycleIndex) 轮 ---"
                    )
                    failures = 0
                    idleRounds = 0
                    try await self.holdUntilBroken()
                } catch is CancellationError {
                    break
                } catch SelfKeyError.noDevice {
                    // 人在家里、车在楼下时这是常态，不能算失败，更不能因此关掉常驻。
                    // 用递增退避把扫描间隔拉长到 45 秒，省电。
                    if !self.daemonRunning { break }
                    idleRounds += 1
                    let idle = min(10 + Double(idleRounds) * 5, 45)
                    self.log("· 附近没扫到车，\(Int(idle)) 秒后再扫（第 \(idleRounds) 次空扫）")
                    try? await Task.sleep(nanoseconds: UInt64(idle * 1_000_000_000))
                    continue
                } catch {
                    if self.needsPairing {
                        self.log("· 需要先完成配对，常驻循环停下")
                        break
                    }
                    if !self.daemonRunning { break }
                    failures += 1
                    let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    self.log("✗ 本轮失败（第 \(failures) 次）：\(message)")
                    if failures >= 5 {
                        self.log("⚠️ 连续 5 次连不上，把链路还给 SDK，避免钥匙彻底失效")
                        self.stopDaemon(releaseToSdk: true)
                        return
                    }
                }
                if !self.daemonRunning { break }
                // 断线时已经挂了 pending connect，这里只留一点点喘息，
                // 后台每一秒都可能是最后能执行的一秒。
                let backoff = failures == 0 ? 1.0 : min(3 + Double(failures) * 3, 15)
                self.log("· \(Int(backoff)) 秒后重连")
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            }
            self.log("· 常驻循环已退出")
        }
    }

    func stopDaemon(releaseToSdk: Bool = true) {
        daemonRunning = false
        daemonTask?.cancel()
        daemonTask = nil
        UserDefaults.standard.set(false, forKey: Self.daemonKey)
        log("===== 常驻钥匙已关闭 =====")
        phase = .idle
        detail = "常驻已关闭。"
        shutdown(releaseToSdk: releaseToSdk)
    }

    /// 会话建好后就守在这里，直到断线 / 长时间没帧 / 用户关闭。
    private func holdUntilBroken() async throws {
        phase = .session
        detail = "会话保持中（常驻）"
        lastFrameAt = Date()
        log("✓ 常驻会话已建立，现在可以离开本页，把 App 丢到后台")
        var tick = 0
        while daemonRunning {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { throw CancellationError() }
            if !linkAlive {
                log("· 链路已断，准备重连")
                throw SelfKeyError.disconnected
            }
            if let last = lastFrameAt, Date().timeIntervalSince(last) > 35 {
                log("· 35 秒没收到状态帧，会话视为失效，重连")
                throw SelfKeyError.sessionExpired
            }
            tick += 1
            if tick % 60 == 0 {
                log("· 常驻存活 \(tick / 60) 分钟，已收 \(frameCount) 帧")
            }
        }
        throw CancellationError()
    }

    func stop() {
        if daemonRunning {
            log("· 手动停止（常驻）")
            stopDaemon(releaseToSdk: true)
            return
        }
        log("· 手动停止")
        phase = .idle
        detail = "已停止。"
        shutdown()
    }

    /// 每轮开始前把上一轮的链路、缓冲、等待点全部清干净。
    /// 和 `shutdown` 的区别：不归还链路、不动 `running`，因为常驻循环马上还要用。
    private func prepareForCycle() {
        pairCodeConfiguration = nil
        stopEvictLoop()
        central?.stopScan()
        // `.connecting` 是我们自己挂的 pending connect，取消它等于把后台唯一的
        // 唤醒入口掐掉；只有真正连上的链路才需要先断开重来。
        if let p = peripheral, p.state == .connected {
            central?.cancelPeripheralConnection(p)
        }
        // 注意：这里**不能**把 central 置空。带恢复标识的 CBCentralManager 在一个进程里
        // 只能有一个实例，重建第二个会被系统直接抛异常；而且重建会丢掉"已连接"的上下文。
        peripheral = nil
        txChar = nil
        rxChar = nil
        linkOpenedAt = nil
        intentionalShutdown = false
        linkAlive = false
        buffer = Data()
        otherChars = [:]
        awaitingChars = 0
        pendingFrames = []
        candidates = [:]
        candidateAdvertisements = [:]
        sessionEstablished = false
        verifiedFrameCount = 0
        sessionKey = nil
        sessionCounter = nil
        cracker = nil
        didWritePairCode = false
        pairingWatchActive = false
        pairCodeWriteCount = 0
        lastWrittenCode = nil
        bareWriteInFlight = false
        sawPairRequest = false
        pendingPairCode = nil
        pendingPairNonce = ""
        postConnectNonceSeen = false
        roundStatus = []
        receivedPairedStatus = false
        roundWriteError = nil
        deferredPairCodeReason = nil
        writeReceipts.reset()
        clearPairCode()
        if let w = scanWaiter { scanWaiter = nil; w.resume() }
        if let w = stateWaiter { stateWaiter = nil; w.resume() }
        if let w = connectWaiter { connectWaiter = nil; w.resume(returning: false) }
        if let w = discoverWaiter { discoverWaiter = nil; w.resume(returning: false) }
        if let w = notifyWaiter { notifyWaiter = nil; w.resume() }
        if let w = writeWaiter { writeWaiter = nil; w.resume(returning: false) }
        if let w = frameWaiter { frameWaiter = nil; w.cont.resume(returning: nil) }
    }

    private func shutdown(releaseToSdk: Bool = true) {
        running = false
        linkAlive = false
        intentionalShutdown = true
        // 链路还给 SDK：否则这一趟跑完，钥匙要到下次冷启动才能自己连车。
        // 常驻模式下轮次之间不能还，否则 SDK 会立刻抢回去，形成拉锯。
        if releaseToSdk { IngeekVendorBridge.shared.releaseLink() }
        stopEvictLoop()
        central?.stopScan()
        clearPairCode()
        pendingPairCode = nil
        pendingPairNonce = ""
        postConnectNonceSeen = false
        deferredPairCodeReason = nil
        if let p = peripheral, p.state == .connected {
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        // 把还挂着的等待点都放掉，避免协程永远卡住
        if let w = scanWaiter { scanWaiter = nil; w.resume() }
        if let w = stateWaiter { stateWaiter = nil; w.resume() }
        if let w = connectWaiter { connectWaiter = nil; w.resume(returning: false) }
        if let w = discoverWaiter { discoverWaiter = nil; w.resume(returning: false) }
        if let w = notifyWaiter { notifyWaiter = nil; w.resume() }
        if let w = writeWaiter { writeWaiter = nil; w.resume(returning: false) }
        if let w = frameWaiter { frameWaiter = nil; w.cont.resume(returning: nil) }
    }

    private func reset() {
        pairCodeConfiguration = nil
        // `lines` 不再清空：以前每轮开连前都置空，导致「连接记录」页面在
        // 开始连接的那一刻变成空白，看起来像日志没记录。文件一直是追加的，
        // 只有内存被清了。现在保留上一轮，靠 400 行上限自然滚动。
        frameCount = 0
        verifiedFrameCount = 0
        sessionEstablished = false
        buffer = Data()
        candidates = [:]
        candidateAdvertisements = [:]
        pendingFrames = []
        sessionKey = nil
        sessionCounter = nil
        cracker = nil
        phase = .idle
        rxNotifyCount = 0
        rxNotifyBytes = 0
        rxFirstBytes = ""
        frameTypes = [:]
        sessionOpenedAt = nil
        rxNotifyCountAtOpen = 0
        rxNotifyBytesAtOpen = 0
        sweepActive = false
        sweepResults = [:]
        sweepOrder = []
        sweepBodies = [:]
        pairingWatchActive = false
        pairCodeWriteCount = 0
        lastWrittenCode = nil
        didWritePairCode = false
        bareWriteInFlight = false
        pendingPairCode = nil
        pendingPairNonce = ""
        postConnectNonceSeen = false
        sawPairRequest = false
        roundStatus = []
        receivedPairedStatus = false
        roundWriteError = nil
        deferredPairCodeReason = nil
        if !linkAlive { writeReceipts.reset() }
        clearPairCode()
    }

    // MARK: 日志

    /// CoreBluetooth 是用 `queue: nil` 建的，回调本来就落在主线程，
    /// 所以这里优先走 `assumeIsolated` 同步进入；万一哪天换了队列也不会崩。
    private nonisolated func onMain(_ work: @escaping @MainActor (SelfKeyChannel) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work(self) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { work(self) }
            }
        }
    }

    private func log(_ line: String) {
        #if DIST_BUILD
        // 「完整日志」开着的时候不过滤。
        // 之前的过滤规则会把车端的每一句话（状态字节、FFE1 推送、能力应答）
        // 整行丢掉，导致日志里只有我们自己的动作，看起来像车端一言不发。
        // 现在默认全留：这是本机自己的诊断文件，用户自己要能看懂。
        if Self.fullLogEnabled {
            let full = "[\(Self.clock())] \(line)"
            lines.append(full)
            if lines.count > 400 { lines.removeFirst(lines.count - 400) }
            persist(full)
            return
        }
        guard let safe = DistSelfKeyLog.project(line) else { return }
        let full = "[\(Self.clock())] \(safe)"
        lines.append(full)
        if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        persist(full)
        #else
        let full = "[\(Self.clock())] \(line)"
        lines.append(full)
        persist(full)
        IngeekVendorBridge.appendTrace("自研 | \(line)")
        guard let url = logURL else { return }
        let text = full + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
        #endif
    }

    private static func clock() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    private static func mask(_ vin: String) -> String {
        guard vin.count > 8 else { return vin }
        return String(vin.prefix(3)) + "…" + String(vin.suffix(4))
    }

    // MARK: 扫描 / 连接

    /// 连接前的一次短扫，只为把配对码取到手：不发起连接，也不踢任何链路。
    /// 连上之后的一小段观察窗：只看广播，不读写任何特征。
    ///
    /// 目的只有一个——等车端换发新的新鲜数。实测有两种表现：多数时候连上就停播，
    /// 少数时候（13:13 那次）连上 3.5 秒后换发一条新数并持续推送。后者才是配对窗口
    /// 的种子，用它算出来的码才可能对。一旦看到新数就提前结束，不必等满。
    private func observePairingWindow(seconds: Double) async {
        guard seconds > 0 else { return }
        let baseline = pairingNonce
        let started = Date()
        #if DIST_BUILD
        detail = "正在等车端公布配对信息…"
        #else
        detail = "观察配对窗口（\(Int(seconds))s）…"
        #endif
        central?.scanForPeripherals(withServices: nil,
                                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if !pairingNonce.isEmpty, pairingNonce != baseline {
                let elapse = Date().timeIntervalSince(started)
                log(String(format: "· 配对窗口内拿到新新鲜数 %@，配对码 %@（连接后 %.1fs）",
                           pairingNonce, pairingCode ?? "-", elapse))
                break
            }
        }
        central?.stopScan()
        if pairingNonce == baseline {
            log("· 配对窗口内车端没有换数，暂时沿用连接前那条（\(baseline.isEmpty ? "无" : baseline)）")
        }
        // 官方的扫描一直开到写码那一刻，中途换数就换码。这里不关扫描，只把窗口拉长：
        // 车端要是在连上之后公布新数，我们才可能听见。
        if pairingCode != nil || needsPairing {
            startPairingWatch()
        }
        if let code = pairingCode { detail = "配对码 \(code) —— 等系统框弹出来输进去" }
    }

    /// 配对期间保持扫描：官方 `startReceivePairCodeAdvertisement` 就是一直开着，
    /// 每来一条广播重算一次码，等 `0x40` 才写。我们以前扫完就关，等于只听开头三秒。
    private func startPairingWatch() {
        guard !pairingWatchActive else { return }
        pairingWatchActive = true
        advScore = -1
        log("· 配对期间保持收广播（车端连上后若换数，自动换码）")
        central?.scanForPeripherals(withServices: nil,
                                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func stopPairingWatch() {
        guard pairingWatchActive else { return }
        pairingWatchActive = false
        central?.stopScan()
    }

    private func prefetchAdvertisement(seconds: Double) async {
        phase = .scanning
        #if DIST_BUILD
        detail = "正在读车端广播…"
        #else
        detail = "读广播（取配对码）…"
        #endif
        central?.scanForPeripherals(withServices: nil,
                                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        central?.stopScan()
        if expectedName.isEmpty, let target = pickTarget(),
           let data = candidateAdvertisements[target.peripheral.identifier] {
            absorbAdvertisement(data)
        }
        if let code = pairingCode {
            if pairingSource.isEmpty { pairingSource = "连接前扫到的" }
            log("· 广播里取到配对码 \(code)（新鲜数 \(pairingNonce)）")
            detail = "配对码 \(code) —— 等系统框弹出来输进去"
        } else {
            log("· 这段广播里没取到配对码，按常态继续")
        }
    }

    private func scanAndConnect() async throws {
        expectedName = try SelfPairingConfigurationStore.expectedName(vin: pairingVIN, explicitName: expectedName)
        phase = .preparing
        detail = "建立 BLE 中心…"
        ensureCentral()
        try await waitPoweredOn()

        // 配对码只存在于「还没被连上」的广播里，连上就停了，所以要在连接之前取。
        // 只有确实可能需要配对时才多花这两秒半，常态连接不受影响。
        if needsPairing || pairingCode == nil {
            await prefetchAdvertisement(seconds: 2.5)
        }

        // 优先沿用断线时挂给系统的那条请求：它可能已经在路上，
        // 这时重新扫描/踢链路反而会把它打断。
        if pendingReconnect, let p = peripheral ?? knownPeripheral(), matchesExpectedPeripheral(p) {
            peripheral = p
            p.delegate = self
            if p.state == .connected {
                pendingReconnect = false
                linkAlive = true
                log("✓ 系统已替我们连上（恢复的连接），直接进服务发现")
                return
            }
            phase = .connecting
            detail = "等车机出现（重连请求已挂起）…"
            log("· 沿用上次挂起的重连请求，等车机出现（最多 25 秒）")
            let ok = await connectOnce(p, timeout: 25)
            pendingReconnect = false
            if ok {
                log("✓ 系统替我们连上了（pending connect）")
                return
            }
            log("· 25 秒没等到车，转扫描")
        }

        // 抢占第一步：常驻模式先试「直连上次的车机」，成功就不用扫广播了。
        // 这一步是后台能生效的前提：App 被挂起时，扫描回调不一定来，但 pending connect 会。
        if await connectKnown() {
            return
        }

        // 把本 App（含 SDK）残留的连接全部踢掉。
        // retrieveConnectedPeripherals 拿到的是系统级已连接对象，cancel 会真正断链路。
        let evicted = evictLinks(reason: "启动前")
        if evicted > 0 {
            log("· 已请求断开 \(evicted) 个残留连接，等 2 秒让车端释放")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        } else {
            log("· 系统里没有指向本车服务的已连接外设")
        }

        phase = .scanning
        // 一律扫全量。之前常驻模式按 FFF0 过滤，结果一帧都扫不到——这台车的广播包里
        // 并没有带 FFF0（FFF0 只是连接后才有的 GATT 服务）。过滤掉等于把车过滤没了。
        let window: Double = daemonRunning ? 20 : 12
        detail = daemonRunning
            ? "常驻扫描中（全量）…"
            : "扫 CHR 广播…车边 2–3 米，最多 12 秒"
        log("· 开始扫描（\(Int(window)) 秒窗口，全量）")
        central?.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])

        // 一次性手测时持续踢：SDK 可能在我们扫描的同时又连回去，形成拉锯。
        // 常驻模式不踢：takeOverLink 已经把 SDK 的自动重连关掉了，反复踢只会打断自己。
        if !daemonRunning { startEvictLoop() }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            scanWaiter = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + window) { [weak self] in
                self?.finishScan()
            }
        }
        if !daemonRunning { stopEvictLoop() }

        guard let target = pickTarget() else { throw SelfKeyError.noDevice }
        log("· 选取 \(target.name)（\(target.rssi) dBm，state=\(Self.stateLabel(target.peripheral.state))）")
        phase = .connecting
        detail = "连接 \(target.name)…"

        peripheral = target.peripheral
        if let data = candidateAdvertisements[target.peripheral.identifier] { absorbAdvertisement(data) }
        target.peripheral.delegate = self
        central?.stopScan()

        // 目标自己已经处在 connected，说明有 central 还挂着它，先断再说。
        if target.peripheral.state == .connected {
            log("· 目标当前 state=connected，先主动断开")
            central?.cancelPeripheralConnection(target.peripheral)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }

        var ok = await connectOnce(target.peripheral)
        if !ok {
            // 重试前再清一次，并等回调落地，避免上一次 pending 的 connect 干扰。
            central?.cancelPeripheralConnection(target.peripheral)
            let n = evictLinks(reason: "重试前")
            log("· 首次连接失败（清掉 \(n) 个占用），1.5 秒后重试")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            ok = await connectOnce(target.peripheral)
        }
        guard ok else { throw SelfKeyError.connectTimeout }
        linkOpenedAt = Date()
        log("✓ 已连接 \(target.name)")
    }

    /// 整个进程只建一个 central。带恢复标识的 manager 不允许有第二个实例，
    /// 而且重建会丢掉系统层面对"这台车"的连接上下文。
    private func ensureCentral() {
        if central != nil { return }
        log("· 新建 CBCentralManager（恢复标识 …\(Self.restoreKey.suffix(12))）")
        central = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreKey]
        )
    }

    /// 上次连成功过的车机。系统记得这个外设，即使 App 重启、没扫到广播也能拿到它。
    private func knownPeripheral() -> CBPeripheral? {
        if let p = peripheral, matchesExpectedPeripheral(p) { return p }
        if let raw = UserDefaults.standard.string(forKey: Self.periphKey),
           let id = UUID(uuidString: raw),
           let p = central?.retrievePeripherals(withIdentifiers: [id]).first, matchesExpectedPeripheral(p) {
            return p
        }
        return nil
    }

    private func matchesExpectedPeripheral(_ p: CBPeripheral) -> Bool {
        guard !expectedName.isEmpty else { return true }
        if let seen = candidates[p.identifier] { return seen.name == expectedName }
        let savedID = UserDefaults.standard.string(forKey: Self.periphKey)
        let savedName = UserDefaults.standard.string(forKey: Self.periphNameKey)
        return (p.name ?? "").uppercased() == expectedName
            || (savedID == p.identifier.uuidString && savedName == expectedName)
    }

    /// 直连已知外设：不扫描，直接把 connect 挂上去。
    /// 后台被挂起时也能用——车出现时系统会完成连接并把 App 唤醒。
    private func connectKnown() async -> Bool {
        guard daemonRunning, let p = knownPeripheral() else { return false }
        let name = (p.name ?? "已知车机").uppercased()
        phase = .connecting
        detail = "直连 \(name)…"
        log("· 直连上次连过的车机 \(name)（\(Self.stateLabel(p.state))，不扫描）")
        peripheral = p
        p.delegate = self
        lastRSSI = nil
        if p.state == .disconnecting {
            // 上一轮刚 cancel 掉，链路还没真正释放；这时候 connect 会被直接拒。
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        if p.state == .connected {
            log("· 它已经是连接态，直接进入服务发现")
            linkAlive = true
            return true
        }
        // 窗口给足：后台唤醒 + 车机广播间隔，25 秒内通常都能连上。
        let ok = await connectOnce(p, timeout: daemonRunning ? 25 : 10)
        if ok {
            log("✓ 直连成功 \(name)")
            return true
        }
        log("· 直连没成功，退回扫描")
        peripheral = nil
        return false
    }

    private func connectOnce(_ p: CBPeripheral, timeout: Double = 10) async -> Bool {
        // 已经挂着连接请求时不要再发一次：重复 connect 会让系统重置等待计时。
        let alreadyPending = (p.state == .connecting)
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            connectWaiter = cont
            if !alreadyPending { central?.connect(p, options: nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let w = self.connectWaiter else { return }
                self.connectWaiter = nil
                w.resume(returning: false)
            }
        }
    }

    /// 等到 `poweredOn`。冷启动时 CBCentralManager 要 1–2 秒才就绪，
    /// 不等的话扫描窗口会被白白吃掉一半。
    private func waitPoweredOn(timeout: Double = 8) async throws {
        if central?.state == .poweredOn { return }
        if let s = central?.state, s == .unauthorized {
            throw SelfKeyError.bluetooth("蓝牙权限被拒绝，去「设置 → 隐私与安全性 → 蓝牙」打开。")
        }
        if let s = central?.state, s == .poweredOff {
            throw SelfKeyError.bluetooth("蓝牙没开。")
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            stateWaiter = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let w = self.stateWaiter else { return }
                self.stateWaiter = nil
                w.resume()
            }
        }
        guard let s = central?.state, s == .poweredOn else {
            throw SelfKeyError.bluetooth("蓝牙状态 \(central.map { Self.managerLabel($0.state) } ?? "nil")，无法继续。")
        }
    }

    /// 踢掉系统层面挂在本车服务上的连接，返回踢了几个。
    /// 只处理名字像本车的，避免误伤车里其他设备。
    @discardableResult
    private func evictLinks(reason: String) -> Int {
        guard let c = central else { return 0 }
        let list = c.retrieveConnectedPeripherals(withServices: [serviceUUID, CBUUID(string: "FFE0")])
        let ours = list.filter { p in
            let n = (p.name ?? "").uppercased()
            return expectedName.isEmpty ? n.hasPrefix("CHR") : n == expectedName
        }
        guard !ours.isEmpty else { return 0 }
        for p in ours {
            let n = p.name ?? p.identifier.uuidString.prefix(8).description
            log("· [\(reason)] 断开残留连接 \(n)（state=\(Self.stateLabel(p.state))）")
            c.cancelPeripheralConnection(p)
        }
        return ours.count
    }

    private func startEvictLoop() {
        stopEvictLoop()
        evictRounds = 0
        evictTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.evictRounds += 1
                let n = self.evictLinks(reason: "扫描第\(self.evictRounds)轮")
                if n > 0 {
                    self.log("· 第 \(self.evictRounds) 轮又发现 \(n) 个连接，已踢")
                }
                if self.evictRounds >= 10 { self.stopEvictLoop() }
            }
        }
    }

    private func stopEvictLoop() {
        evictTimer?.invalidate()
        evictTimer = nil
    }

    static func stateLabel(_ s: CBPeripheralState) -> String {
        switch s {
        case .connected: return "connected"
        case .connecting: return "connecting"
        case .disconnected: return "disconnected"
        case .disconnecting: return "disconnecting"
        @unknown default: return "unknown"
        }
    }

    static func managerLabel(_ s: CBManagerState) -> String {
        switch s {
        case .poweredOn: return "poweredOn"
        case .poweredOff: return "poweredOff"
        case .unauthorized: return "unauthorized"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    private func finishScan() {
        guard let w = scanWaiter else { return }
        scanWaiter = nil
        w.resume()
    }

    private func pickTarget() -> (peripheral: CBPeripheral, name: String, rssi: Int)? {
        let hit: (peripheral: CBPeripheral, name: String, rssi: Int)?
        if !expectedName.isEmpty {
            hit = candidates.values.first(where: { $0.name == expectedName })
        } else {
            hit = candidates.values.max(by: { $0.rssi < $1.rssi })
        }
        // 常驻模式加一道距离门限：人在家里、车在楼下时扫到 -95 dBm 也去连，
        // 只会连上又断、反复耗电。等走近到 -85 以内再连。
        guard let target = hit else { return nil }
        if daemonRunning, target.rssi < -85 {
            log("· 本车信号 \(target.rssi) dBm，还太远（门限 -85），继续等")
            return nil
        }
        return target
    }

    // MARK: GATT

    private func discoverAndSubscribe() async throws {
        phase = .discovering
        #if DIST_BUILD
        detail = "正在识别车机…"
        #else
        detail = "找 FFF0 / FFF1 / FFF2 / FFE1…"
        #endif
        guard let peripheral else { throw SelfKeyError.gatt("外设已断开") }
        // 全量发现：只按 FFF0 过滤会漏掉车上别的服务，而「哪个特征要求加密」
        // 恰恰是这条链路能不能进系统配对的关键线索。
        peripheral.discoverServices(nil)

        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            discoverWaiter = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, let w = self.discoverWaiter else { return }
                self.discoverWaiter = nil
                w.resume(returning: false)
            }
        }
        guard ok else { throw SelfKeyError.gatt("8 秒内没枚举完") }

        for uuid in [sideUUID, rxUUID] {
            if let c = characteristic(uuid) {
                peripheral.setNotifyValue(true, for: c)
            } else {
                log("· 没找到 \(uuid.uuidString.prefix(4))，这一路订阅跳过")
            }
        }
        // FFE1 的 0x81 是车端"链路就绪"（FFE0/FFE1 那一对是控制通道，FFF0 是业务通道）。
        // 以前 FFE1 从来没被发现，这段等待其实一直是空转 2 秒。现在真订上了，给 3 秒。
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            notifyWaiter = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let w = self.notifyWaiter else { return }
                self.notifyWaiter = nil
                w.resume()
            }
        }
        log("· GATT 就绪：TX=\(txChar?.uuid.uuidString ?? "缺") RX=\(rxChar?.uuid.uuidString ?? "缺")")

        // 注意顺序：这里**不写**配对码。
        // 640/0x40 那是车端会话建好之后才发的状态字节，连接刚建好就把 4 字节裸数据
        // （没有帧头、不是合法帧）塞进 FFF1，车端帧解析器会把它当成半截帧，之后真正的
        // 握手帧被顶错位——表现就是「写完 4 秒被踢、能力查询一帧不回」。
        // 官方也是先握手、会话通了，收到 0x4X 才回码。
    }

    private func characteristic(_ uuid: CBUUID) -> CBCharacteristic? {
        guard let services = peripheral?.services else { return nil }
        for service in services {
            if let hit = service.characteristics?.first(where: { $0.uuid == uuid }) { return hit }
        }
        return nil
    }

    // MARK: 握手

    /// 前三步：能力查询 → 认证两片 → 拿 challenge。
    private func authenticate(payload: Data, rootKey: Data) async throws -> Data {
        phase = .handshaking
        #if DIST_BUILD
        detail = "正在与车机确认…"
        #else
        detail = "发能力查询…"
        #endif

        // 车端被连上之后，往往会在几秒内换发一条新的新鲜数广播——那才是它准备配对时
        // 用的种子；连接前扫到的那条很可能已经过期。先把它等出来，再去碰需要加密的
        // 特征：一碰就会把系统配对框顶到前台，那一刻再回头等广播已经来不及了。
        await observePairingWindow(seconds: (pairingCode != nil || needsPairing) ? 2.5 : 0)

        // ① 能力查询：19 字节，照抄实测报文
        let capability = Data(dkHex: "011101000fff0000000f010001000101000000")!
        try await send(DKFrame.encode(type: 0xff, cmd: 0xa1, messageId: 0x0000, payload: capability))
        // 配对窗口里车端要等人输码，回帧会拖到几十秒后，不能按常态的 4 秒判死。
        let helloWait: Double = pairingCode != nil ? 120 : 4
        if pairingCode != nil {
            detail = "车端要求配对：把屏幕顶部的数字输进系统对话框"
        }
        guard let hello = await awaitFrame(timeout: helloWait, matching: { $0.type == 0x90 }) else {
            throw SelfKeyError.noResponse("能力查询（ff/a1）没有回 90/a1")
        }
        log("← 能力应答 \(hello.hexBrief)")
        guard let status = hello.responseStatus, status == 0xfa || status == 0xfb else {
            throw SelfKeyError.noResponse("能力应答状态位 0x\(String(format: "%02x", hello.responseStatus ?? 0))")
        }

        // ② 认证：载荷按 122B 一片切（首片 len 写总长，后续片写本片长度）。
        // 总长不是固定的：info 恒 147，df 可变，所以整条可能 217 / 218 …，分片数按实际算。
        let capacity = 122
        let pieces = (payload.count + capacity - 1) / capacity
        #if DIST_BUILD
        detail = "正在认证…"
        #else
        detail = "发送握手数据（\(payload.count)B 分 \(pieces) 片）…"
        #endif
        if payload.count <= capacity {
            try await send(DKFrame.encode(type: 0x02, cmd: 0xf2, messageId: 0x0001,
                                          payload: payload, declaredLength: payload.count))
        } else {
            for index in 0..<pieces {
                let start = index * capacity
                let slice = payload.subdata(in: start..<min(start + capacity, payload.count))
                try await send(DKFrame.encode(type: 0x02,
                                              cmd: index == 0 ? 0xf2 : UInt8(pieces - index),
                                              messageId: 0x0001,
                                              payload: slice,
                                              declaredLength: index == 0 ? payload.count : slice.count))
            }
        }
        #if !DIST_BUILD
        log("→ 握手数据已发（\(payload.count)B / \(pieces) 片）")
        #endif

        // ③ 车端给 32 字节加密 challenge
        guard let reply = await awaitFrame(timeout: 6, matching: { $0.type == 0x64 && $0.payload.count >= 38 }) else {
            throw SelfKeyError.noResponse("认证后没收到应答")
        }
        let enc = reply.payload.subdata(in: 6..<reply.payload.count)
        guard enc.count == 32 else { throw SelfKeyError.crypto("应答长度 \(enc.count)B，不符合预期") }
        let plain = try DKCrypto.aesCBC(enc, key: rootKey, iv: DKCrypto.zeroIV, encrypt: false)
        guard let challenge = DKCrypto.stripPad80(plain), challenge.count == 24 else {
            throw SelfKeyError.crypto("应答解出来长度不对（材料可能不属于这台车）")
        }
        log("← 应答 \(challenge.dkHex)")
        log("✓ 材料校验通过")
        return challenge
    }

    /// 后两步：会话请求 → 会话应答 → 派生会话密钥。
    private func openSession(challenge: Data, rootKey: Data) async throws {
        #if DIST_BUILD
        detail = "正在建立会话…"
        #else
        detail = "发会话请求…"
        #endif
        var nonce = Data(count: 8)
        var localRandom = Data(count: 32)
        _ = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        _ = localRandom.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }

        let plain = DKCrypto.pad80(challenge + nonce + localRandom)
        let cipher = try DKCrypto.aesCBC(plain, key: rootKey, iv: DKCrypto.zeroIV, encrypt: true)
        try await send(DKFrame.encode(type: 0x03, cmd: 0xa1, messageId: 0x0002, payload: cipher))
        log("→ 会话请求 80B（随机数 \(nonce.dkHex)）")

        guard let reply = await awaitFrame(timeout: 6, matching: { $0.type == 0x64 && $0.payload.count >= 86 }) else {
            throw SelfKeyError.noResponse("会话请求没有回应")
        }
        let enc = reply.payload.subdata(in: 6..<reply.payload.count)
        let opened = try DKCrypto.aesCBC(enc, key: rootKey, iv: DKCrypto.zeroIV, encrypt: false)
        guard let body = DKCrypto.stripPad80(opened), body.count == 64 else {
            throw SelfKeyError.crypto("会话应答解不出 64 字节")
        }
        guard body.prefix(24) == challenge.prefix(24) else {
            throw SelfKeyError.crypto("会话应答与本地记录不一致")
        }

        let serverRandom = body.subdata(in: 32..<64)
        var seed = serverRandom + localRandom
        seed.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        let digest = Data(SHA256.hash(data: seed))
        let key = digest.subdata(in: 16..<32)
        let counter = nonce + challenge.prefix(8)
        sessionKey = key
        sessionCounter = counter
        cracker = DataFrameCracker(sessionKey: key, counter: counter,
                                   serverRandom: serverRandom, localRandom: localRandom,
                                   rootKey: rootKey)

        phase = .session
        sessionEstablished = true
        if !pairingVIN.isEmpty { pairingState.connected(vin: pairingVIN) }
        sessionOpenedAt = Date()
        rxNotifyCountAtOpen = rxNotifyCount
        rxNotifyBytesAtOpen = rxNotifyBytes
        // 这一步之后车端才可能发 0x4X 要码，所以先把这一轮的码留一份再清。
        if pendingPairCode == nil {
            pendingPairCode = outgoingPairCode
            pendingPairNonce = pairingNonce
        }
        let wasPairingBlocked = needsPairing
        // 会话都能建起来，说明加密链路已经通了（配对早就完成过），把拦截清掉。
        if needsPairing { clearPairingBlock() }
        detail = "会话已建立，听状态帧…"
        log("✓ 会话建立")
        // 日志会被导出分享，密钥只留指纹，不留原文。
        log("  会话值标识 \(key.prefix(8).dkHex)…   序号标识 \(counter.prefix(8).dkHex)…")
        log("  从现在起不发指令，只收状态帧；连接正常时车端会周期性推送。")
        log("  ")
        log("  ⚠️ 现在去拉驾驶侧门把手（或按后备箱开关）。")
        log("     如果车端放行的是「会话存在」而不是某条指令，门会直接开——这一步就能证明解锁不需要指令。")
        log("     会话已锁住 \(Int(sessionHoldSeconds)) 秒，期间别退出本页、别点停止。")
        if pendingPairCode != nil || wasPairingBlocked {
            Task { await postSessionPairing() }
        }
    }

    // MARK: 收帧

    private func awaitFrame(timeout: Double, matching: @escaping (DKFrame) -> Bool) async -> DKFrame? {
        if let index = pendingFrames.firstIndex(where: matching) {
            return pendingFrames.remove(at: index)
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<DKFrame?, Never>) in
            frameWaiter = (matching, cont)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let w = self.frameWaiter else { return }
                self.frameWaiter = nil
                w.cont.resume(returning: nil)
            }
        }
    }

    private func send(_ data: Data) async throws {
        guard let peripheral, let tx = txChar else { throw SelfKeyError.writeFailed("特征还没就绪") }
        let limit = peripheral.maximumWriteValueLength(for: .withResponse)
        guard data.count <= limit else {
            throw SelfKeyError.writeFailed("单帧 \(data.count)B 超过 MTU 允许的 \(limit)B")
        }
        // A pairing write and a framed write share FFF1 and its untagged receipt.
        // Never overlap them, even when a 0x40 arrives during an ordinary write.
        let slotDeadline = Date().addingTimeInterval(120)
        while writeReceipts.active != nil, running, linkAlive, Date() < slotDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard running, linkAlive, let ticket = writeReceipts.begin(.frame) else {
            throw SelfKeyError.writeFailed("上一条写入尚未确认，需要断开后重新连接")
        }
        let waitingForPairing = displayedPairingCode != nil && sessionKey == nil
        let wait: Double = waitingForPairing ? 120 : 3
        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            // Register the owner before issuing the write, including synchronous fake callbacks.
            writeWaiter = cont
            log("→ \(data.dkHexBrief)")
            peripheral.writeValue(data, for: tx, type: .withResponse)
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.writeReceipts.expire(ticket) else { return }
                self.deferredPairCodeReason = nil
                if let w = self.writeWaiter { self.writeWaiter = nil; w.resume(returning: false) }
                self.log("· 写回执超时，本轮不再写入，等待重新连接")
                self.central?.cancelPeripheralConnection(peripheral)
            }
        }
        guard ok else {
            if needsPairing { throw SelfKeyError.pairingRequired }
            throw SelfKeyError.writeFailed("车端没确认写入")
        }
    }

    private func flushDeferredPairCode() {
        guard let reason = deferredPairCodeReason, writeReceipts.active == nil,
              !writeReceipts.blocked, running, linkAlive else { return }
        deferredPairCodeReason = nil
        writePairCodeBare(reason: reason)
    }

    /// 会话建立后只监听：不主动要数据，也不发心跳。
    ///
    /// 前几秒只记录观察结果。车端状态通常约 10 秒一帧，短暂静默不能据此
    /// 判断钥匙被拒绝，也不能判断系统蓝牙链路是否加密。
    private func monitor(seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        var lastTick = 0
        var reported3s = false
        var triedResubscribe = false
        var reportedAfterResub = false
        while Date() < deadline, running {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let remain = Int(deadline.timeIntervalSinceNow.rounded())
            let elapsed = sessionOpenedAt.map { Date().timeIntervalSince($0) } ?? 0

            // ① 3 秒：只记录会话建立后收到的数据，不据此判失败。
            //
            // 注意口径：握手的四步本身就有 3 包上行（能力应答 44B + challenge 44B +
            // 会话应答 92B = 180B，正好对上 21:58 那次的「3 次 / 180 字节」）。
            // 那些是握手帧，不是会话数据，必须减掉，否则会把「0 帧」讲成「有 180 字节」。
            if !reported3s, elapsed >= 3 {
                reported3s = true
                let after = rxNotifyBytes - rxNotifyBytesAtOpen
                log("· 会话后 3 秒：车端上行 \(rxNotifyCount - rxNotifyCountAtOpen) 次 / \(after) 字节"
                    + "（握手期另有 \(rxNotifyCountAtOpen) 次 / \(rxNotifyBytesAtOpen) 字节）"
                    + "，链路\(linkAlive ? "在" : "已断")，FFF2 订阅\(rxChar?.isNotifying == true ? "开" : "关")")
                if after == 0 {
                    log("  · 正在等待车辆状态；首次上报可能晚于 3 秒，暂不判定配对或钥匙失败。")
                }
            }

            // ② 5 秒还静默：试一次重订 FFF2（重连后 CCCD 有可能被车端清掉）。
            if !triedResubscribe, rxNotifyBytes - rxNotifyBytesAtOpen == 0, elapsed >= 5 {
                triedResubscribe = true
                await resubscribeRx()
            }
            if triedResubscribe, !reportedAfterResub, elapsed >= 8 {
                reportedAfterResub = true
                log("· 重订后 3 秒：会话后上行 \(rxNotifyBytes - rxNotifyBytesAtOpen) 字节"
                    + "（记录当前观察结果，仍需等待车辆反馈）")
            }

            // ③ 每 10 秒报一次剩余，用户才知道「现在还可以去拉门」。
            if remain / 10 != lastTick, remain >= 0 {
                lastTick = remain / 10
                log("· 会话保持中 剩余 \(remain)s  已收 \(frameCount) 帧")
            }
        }
        if running {
            log("· 保持窗口结束（链路即将还给 SDK）")
        }
    }

    /// 把 FFF2 的订阅重开一次。只在「会话建完但一个字都没收到」时用，
    /// 目的是区分「车端不发」和「订阅被清了」——后者重订完立刻会有字节进来。
    private func resubscribeRx() async {
        guard let p = peripheral, let rx = rxChar else { return }
        log("· 试一次重订 FFF2（会话后 \(Int(Date().timeIntervalSince(sessionOpenedAt ?? Date())))s 仍无上行）")
        p.setNotifyValue(false, for: rx)
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard linkAlive else {
            log("  · 链路已断，重订跳过")
            return
        }
        p.setNotifyValue(true, for: rx)
        log("  · 重订已发，看 3 秒内有没有上行")
    }

    // MARK: 指令实验

    /// 用会话密钥封一帧上行发出去，然后等车端回什么。
    ///
    /// 明文由调用方给：这里不猜业务语义，只负责「加密 → 写出 → 收起应答」。
    /// 数据通道规则已按原生实现对齐：counter **先加 1** 再当 IV 的种子，
    /// 尾巴 16 字节是 `CMAC(key, counter ‖ 密文)`。
    public func sendDataFrame(type: UInt8, cmd: UInt8, plaintext: Data, counterOffset: Int = 1) async {
        guard let cracker, sessionEstablished else {
            log("✗ 还没建立会话：先点上面的「自研握手」跑通一遍")
            return
        }
        do {
            let sealed = try cracker.seal(plaintext, counterOffset: counterOffset)
            log("→ 指令 \(String(format: "%02x %02x", type, cmd))  counter+\(counterOffset)  明文 \(plaintext.dkHex)")
            log("  封包 \(sealed.count)B  密文 \(sealed.dkHex)")
            log("  发送计数器指纹 \(cracker.txCounterFingerprint)…")
            let frame = DKFrame.encode(type: type, cmd: cmd, messageId: nextCommandId, payload: sealed)
            nextCommandId = nextCommandId &+ 1
            try await send(frame)
            if let reply = await awaitFrame(timeout: 6, matching: { $0.type != 0x10 }) {
                log("← 应答 \(reply.hexBrief)")
                if let plain = cracker.open(reply.payload) {
                    log("  应答明文 \(plain.dkHex)")
                }
            } else {
                log("· 6 秒没有应答：车端可能不认这个帧类型，或明文格式不对")
            }
        } catch {
            log("✗ 发送失败：\(error.localizedDescription)")
        }
    }

    private func deliver(_ frame: DKFrame) {
        frameTypes[frame.type, default: 0] += 1
        if let waiter = frameWaiter, waiter.match(frame) {
            frameWaiter = nil
            waiter.cont.resume(returning: frame)
            return
        }
        // 没人等：状态帧直接处理，其他留着给下一次 awaitFrame
        if frame.type == 0x10 {
            handleStatusFrame(frame)
            return
        }
        // 非 0x10 的帧在发行版里原来的 "← …" 那一行会被整行丢掉，等于看不见。
        // 单独留一行「类型 + 第几次」，既能分辨帧类型又不泄露内容。
        log("· 收到帧 类型 \(String(format: "%02x", frame.type)) 第 \(frameTypes[frame.type] ?? 0) 次")
        log("← \(frame.hexBrief)")
        pendingFrames.append(frame)
        if pendingFrames.count > 16 { pendingFrames.removeFirst() }
    }

    private func handleStatusFrame(_ frame: DKFrame) {
        frameCount += 1
        lastFrameAt = Date()
        var note = "← 状态帧 #\(frameCount)  \(frame.payload.count)B"
        // 完整密文必须打出来：日志是唯一的样本来源，截断就再也解不了。
        note += "\n    密文 \(frame.payload.dkHex)"
        if let cracker {
            if let plain = cracker.open(frame.payload) {
                if cracker.lastFrameVerified { verifiedFrameCount += 1 }
                note += "\n    ✓ 命中算法 \(cracker.winner ?? "?")"
                note += "\n    明文 \(plain.dkHex)"
                if let described = cracker.describe(plain) { note += "\n    \(described)" }
            } else {
                note += "\n    候选解 " + cracker.probe(frame.payload)
            }
        }
        log(note)
    }
}

// MARK: - CBC 委托

extension SelfKeyChannel: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        onMain { $0.handleCentralState(state) }
    }

    /// App 在后台被系统回收后又被广播唤醒时，iOS 会先把 manager 还回来。
    /// 我们只需要记一笔并确认状态，后续由常驻循环自己接着扫。
    nonisolated func centralManager(_ central: CBCentralManager,
                                    willRestoreState dict: [String: Any]) {
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let connectedCount = peripherals.filter { $0.state == .connected }.count
        onMain { channel in
            channel.log("· 系统恢复了 BLE 状态（外设 \(peripherals.count) 个，其中连接 \(connectedCount) 个）")
            if let p = peripherals.first {
                channel.peripheral = p
                p.delegate = channel
                channel.linkAlive = p.state == .connected
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        let name = SelfKeyFlowPolicy.advertisedName(
            local: advertisementData[CBAdvertisementDataLocalNameKey] as? String, cached: peripheral.name)
        let rssi = RSSI.intValue
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map { $0.uuidString }.joined(separator: ",") ?? ""
        let adv = services.isEmpty ? "无 service 字段" : "service=[\(services)]"
        let mf = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        onMain { $0.handleDiscover(peripheral, name: name, rssi: rssi, adv: adv, manufacturer: mf) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleConnected()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let pairing = Self.isPairingFailure(error)
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleConnectFailed(error?.localizedDescription, pairing: pairing)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let note = error?.localizedDescription
        let pairing = Self.isPairingFailure(error)
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleDisconnected(note, pairing: pairing)
        }
    }

    private func handleCentralState(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            // 只负责放行等待点，扫描由 scanAndConnect 显式控制，
            // 否则会在"踢残留连接"之前就先开扫，白白把链路又占回去。
            if let w = stateWaiter { stateWaiter = nil; w.resume() }
        case .unauthorized:
            fail("蓝牙权限被拒绝，去「设置 → 隐私与安全性 → 蓝牙」打开。")
        case .poweredOff:
            fail("蓝牙没开。")
        case .unsupported:
            fail("这台设备不支持蓝牙。")
        default:
            break
        }
    }

    /// 从一条广播里重算配对码。
    ///
    /// 报文结构（实测）：`新鲜数 4 字节 + 03 + 59 07 + 填充`。第 5 字节恒 0x03 是类型位，
    /// 不参与计算。iOS 偶尔只上报前 5 字节（`3f f0 cf 4a 03`），偶尔上报完整 30 字节，
    /// 内容一致，所以按"信息量"打分留一帧就够了。
    ///
    /// **会话建立之后照样收**：官方那条路的扫描一直开到写码那一刻，每来一条就覆盖一次
    /// `pairCode`。我们以前在这里直接 return，等于车端一旦被连上就再也听不到它说话——
    /// 而配对窗口里它恰恰可能换发新数（实测 13:13 那次连上 3.5 秒后才公布）。
    private func absorbAdvertisement(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return }
        // 会话之后只有「配对还没了结」时才继续吃广播，已绑定/已配对就不要再改了。
        if sessionEstablished, !pairingWatchActive { return }
        var score = 0
        if bytes.count > 4, bytes[4] == 0x03 { score += 4 }
        if bytes.count >= 29 { score += 2 }
        // 同级也覆盖，且新鲜数一变就必须覆盖：车端在配对窗口换发的新数有时只出现在
        // 5 字节的短帧里（实测 12:40 那次 133 次全是长帧、5 次是短帧），用分数卡住
        // 会把最新的那条挡在门外，而那恰恰是配对时真正在用的种子。
        let nonce = PairCode.nonce(in: data)
        let known = sessionEstablished ? pendingPairNonce : pairingNonce
        guard score >= advScore || nonce != known else { return }
        advScore = max(advScore, score)
        let primary: PairCode.Candidate
        do {
            guard let pairCodeConfiguration else { throw SelfPairingConfigurationStore.ConfigurationError.missingIdentifier }
            primary = try PairCode.calculate(in: data, configuration: pairCodeConfiguration)
        } catch {
            // The latest target advertisement supersedes the old one even when
            // it cannot yield a deterministic code. Never retain/send old data.
            clearPairCode()
            pendingPairCode = nil
            pendingPairNonce = ""
            deferredPairCodeReason = nil
            postConnectNonceSeen = false
            log("· 当前本车广播无法确定配对码，已清除旧码：" + error.localizedDescription)
            return
        }
        let list = [primary]

        if sessionEstablished {
            // 连上之后车端才公布的那条，才是这次配对真正在用的种子。
            guard nonce != pendingPairNonce else { return }
            let hadOld = pendingPairCode
            pendingPairNonce = nonce
            postConnectNonceSeen = true
            let index = max(0, preferredCodeIndex)
            pendingPairCode = list.indices.contains(index) ? list[index].text : primary.text
            pairingCode = primary.text
            pairingAlternatives = Array(list.dropFirst())
            pairingNonce = nonce
            if hadOld != nil {
                log("· 连上之后车端换了新鲜数 \(nonce)，配对码 \(hadOld ?? "-") → \(primary.text)")
            } else {
                log("· 连上之后车端公布了配对新鲜数 \(nonce)，配对码 \(primary.text)")
            }
            // 已经写过旧码就把新码补写一次（车端等的是它）。
            if didWritePairCode, pairCodeWriteCount < 3 {
                log("  · 旧码已发过，补写新码一次")
                writePairCodeBare(reason: "车端连上后换数")
            }
            return
        }

        if !pairingNonce.isEmpty, nonce != pairingNonce {
            log("· 车端广播的新鲜数变了：\(pairingNonce) → \(nonce)，配对码 \(primary.text)")
            pairingSource = "车端刚换的新数"
        }
        pairingCode = primary.text
        pairingAlternatives = Array(list.dropFirst())
        pairingNonce = nonce
    }

    private func finishPairingDisplay() {
        receivedPairedStatus = true
        stopPairingWatch()
        pendingPairCode = nil
        deferredPairCodeReason = nil
        clearPairCode()
    }

    private func clearPairCode() {
        pairingCode = nil
        pairingAlternatives = []
        pairingNonce = ""
        pairingSource = ""
        advScore = -1
    }

    // MARK: 把配对码写回车端（官方顺序）

    /// 官方 `-[VCKBleAdapter writePairCodeToBle:]`（2.0.017 arm64 @0xD8728）的等价动作：
    /// 取 `[code integerValue]`，`dataWithBytes:&int length:4`，**裸写 FFF1**——
    /// 4 字节小端整数，没有帧头、不加密、不走 send() 的帧队列。
    ///
    /// 这条写入是整条官方链路里唯一一件我们之前**没做**的事：车端收不到码，
    /// 就不会去做系统配对；而 iOS 又不把配对框里的 passkey 交给 App，
    /// 所以那个 6 位数只能由 App 自己算出来再写回去。
    private func writePairCodeBare(reason: String) {
        guard pairCodeWriteCount < 3 else {
            log("· 本轮已经写过 \(pairCodeWriteCount) 次配对码，不再写")
            return
        }
        guard running, linkAlive, let peripheral, let tx = txChar else {
            log("· 没有可用的 FFF1 连接，配对码写不进去")
            return
        }
        guard !writeReceipts.blocked else {
            log("· 上一条写入超时，本轮不再发送配对码")
            return
        }
        guard writeReceipts.active == nil else {
            deferredPairCodeReason = reason
            log("· 等待上一条 FFF1 写入回执，再发送当前配对码")
            return
        }
        guard let text = pendingPairCode ?? outgoingPairCode,
              let payload = PairCode.littleEndianBytes(text) else {
            log("· 没有可用配对码，跳过写码")
            return
        }
        guard text != lastWrittenCode else {
            log("· 这一轮的码没变（\(text)），不重复写")
            return
        }
        guard let ticket = writeReceipts.begin(.pairing) else { return }
        didWritePairCode = true
        pairCodeWriteCount += 1
        lastWrittenCode = text
        bareWriteInFlight = true
        log("· 写配对码 \(text) → FFF1（\(reason)）：\(payload.dkHex) 4 字节小端，无帧头")
        peripheral.writeValue(payload, for: tx, type: .withResponse)
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.writeReceipts.expire(ticket) else { return }
            self.bareWriteInFlight = false
            self.roundWriteError = "配对码写回执超时，需要重新连接"
            self.deferredPairCodeReason = nil
            self.log("· 配对码写回执超时，本轮不再写入")
            self.central?.cancelPeripheralConnection(peripheral)
        }
    }

    // MARK: 会话后：送码与观察

    /// 会话建好之后，再看车端要不要配对码。
    ///
    /// 放在 `authenticate` 之后：握手已经做完，帧流不再需要保序，这时送 4 字节才安全。
    /// 握手期写会被车端当半截帧（build 222 就是这么废掉一整轮的）。
    private func postSessionPairing() async {
        guard pendingPairCode != nil else { return }
        // 官方只在收到 `0x40` 才写，从不抢写。这里照它的节奏：先等一会，让车端开口。
        try? await Task.sleep(nanoseconds: 800_000_000)
        guard running, linkAlive else { return }
        dumpServiceMap()
        guard SelfKeyFlowPolicy.shouldObservePairing(pairedStatusReceived: receivedPairedStatus,
                                                     verifiedFrameCount: verifiedFrameCount) else { return }
        if didWritePairCode || sawPairRequest { return }

        // ① 等 `0x40`：等到就直接写当时最新的码（那是官方唯一的写码时机）。
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, linkAlive, !sawPairRequest,
              SelfKeyFlowPolicy.shouldObservePairing(pairedStatusReceived: receivedPairedStatus,
                                                     verifiedFrameCount: verifiedFrameCount) {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard running, linkAlive,
              SelfKeyFlowPolicy.shouldObservePairing(pairedStatusReceived: receivedPairedStatus,
                                                     verifiedFrameCount: verifiedFrameCount) else { return }
        if sawPairRequest {
            if lastWrittenCode == nil, let text = pendingPairCode ?? outgoingPairCode {
                log("· 车端要码，写当前这条 \(text)（官方时机）")
                writePairCodeBare(reason: "0x40 索取")
            }
            return
        }

        // ② 车端没开口：只有在它连上后主动换过数时才写——那说明它确实进了配对窗口，
        //    而我们手上的码就是它公布的那条。没换过数就说明它压根没进配对模式，
        //    这时候写什么它都不会认，写下去只会白白触发一次断链。
        if !postConnectNonceSeen {
            log("· 本次未收到配对码请求或新的配对广播，继续等待车辆状态，不主动写码。")
            if let code = pendingPairCode {
                log("  手上这条 \(code)（新鲜数 \(pendingPairNonce.isEmpty ? "-" : pendingPairNonce)）是连车前算的，先不用它硬写。")
            }
            return
        }
        if !pendingPairNonce.isEmpty {
            log("· 车端没发 0x40，但连上后公布过配对新鲜数 \(pendingPairNonce) —— 按官方语义送一次")
            await sendCodeAndObserve()
        }
    }

    /// 送一次码，盯 `seconds` 秒看车端怎么回，返回一句结论。
    @discardableResult
    private func sendCodeAndObserve(seconds: Double = 5) async -> String {
        let code = pendingPairCode ?? outgoingPairCode ?? "—"
        roundStatus = []
        roundWriteError = nil
        writePairCodeBare(reason: "会话后主动送码")
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, linkAlive {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        var parts = ["码 \(code)"]
        if let e = roundWriteError {
            parts.append("写被拒「\(e)」")
        } else if bareWriteInFlight {
            parts.append("写回执没回来")
        } else {
            parts.append("写已确认")
        }
        parts.append(roundStatus.isEmpty ? "车端没吐状态字节" : "车端:\(roundStatus.joined(separator: "/"))")
        parts.append(linkAlive ? "链路还在" : "链路已断")
        let line = parts.joined(separator: " · ")
        log("  ⟹ \(line)")
        return line
    }

    /// 一次点完：4 个候选码依次走完「握手 → 会话 → 送码 → 观察」。
    ///
    /// 之所以做成一次跑完，是因为一轮只验一个假设会让人来回跑十几次；
    /// 按已验证的类型 2 配置只跑一轮，不轮流发送猜测候选码。
    func runDiagnostic(expectedName: String, vin: String) {
        guard KeyAccessGate.unlocked(vin: vin) else {
            fail("请先在「蓝牙钥匙本地配置」保存当前车辆的配置。")
            return
        }
        guard !running, !daemonRunning else { return }
        reset()
        running = true
        self.expectedName = expectedName.uppercased()
        phase = .preparing
        detail = "诊断：按本车类型 2 配置验证一次…"

        Task { [weak self] in
            guard let self else { return }
            var report = ["=== 本车类型 2 配对诊断（单次）==="]
            for idx in 0..<1 {
                self.running = true
                self.preferredCodeIndex = idx
                self.log("──────── 候选\(idx) ────────")
                do {
                    try await self.performHandshake(vin: vin, banner: "候选\(idx) · 从零握手")
                    let verdict = await self.sendCodeAndObserve(seconds: 5)
                    report.append("候选\(idx)：\(verdict)")
                } catch {
                    let m = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    self.log("✗ 候选\(idx) 没走通：\(m)")
                    report.append("候选\(idx)：握手没成（\(m)）")
                }
                self.shutdown(releaseToSdk: false)
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
            self.preferredCodeIndex = 0
            self.log("")
            for line in report { self.log(line) }
            self.phase = .finished
            self.detail = "全诊断结束，报告在日志末尾（可直接导出）。"
            self.shutdown()
        }
    }

    /// 三段观察：**只连、不握手**。把一直混在一起的三个问题分开问。
    ///
    /// A 连上后什么都不发 —— 链路会不会自己断？
    ///   断 → 车端要求「先绑定（SMP/钥匙注册）」才肯给服务，协议层再怎么调都没用；
    ///   不断 → 链路本身没问题，问题就出在握手之后。
    /// B 写 4 字节配对码 —— 车端有没有反应（0x40 要码 / 0x81 完成 / 系统配对框）？
    /// C 发一帧能力查询 —— 车端认不认这条链路（回 90/a1 就是认）。
    ///
    /// 为什么不再做「握手 + 送码」：那条路上四个候选码已经各试过一遍，全部
    /// 「写已确认、车端零反应、1~4 秒被踢」。再换时序只是重复同一件事。
    func runLinkProbe(expectedName: String, vin: String) {
        guard KeyAccessGate.unlocked(vin: vin) else {
            fail("请先在「蓝牙钥匙本地配置」保存当前车辆的配置。")
            return
        }
        guard !running, !daemonRunning else { return }
        reset()
        running = true
        pairProbeRunning = true
        pairingVIN = vin
        self.expectedName = expectedName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        phase = .preparing
        detail = "三段观察：A 静默 / B 写码 / C 探测"

        Task { [weak self] in
            guard let self else { return }
            var report = ["=== 三段观察（只连不握手）==="]
            do {
                try await self.runProbePhases(into: &report)
            } catch {
                let m = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                self.log("✗ 观察中断：\(m)")
                report.append("观察中断：\(m)")
            }
            self.log("")
            for line in report { self.log(line) }
            self.pairProbeRunning = false
            self.phase = .finished
            self.detail = "三段观察结束，结论在日志末尾。"
            self.shutdown()
        }
    }

    // MARK: ④ 加密权限扫描（不用银基）

    /// 把 ATT 层的拒绝翻译成一句人话。只有 0x05 / 0x0F 才代表「车端要求加密」。
    static func sweepVerdict(note: String?, domain: String?, code: Int?) -> String? {
        guard let domain, let code else { return nil }
        if domain == CBATTErrorDomain {
            switch code {
            case 0x01: return "0x01 句柄无效"
            case 0x02: return "0x02 该特征不可读（纯写入口）"
            case 0x03: return "0x03 不可写"
            case 0x05: return "★ 0x05 需要认证 —— 配对触发点"
            case 0x0F: return "★ 0x0F 需要加密 —— 配对触发点"
            default: return "ATT 错误 0x" + String(format: "%02x", code)
            }
        }
        if let note, !note.isEmpty { return "失败：\(note)" }
        return nil
    }

    private func recordSweep(_ uuid: String, _ verdict: String) {
        guard sweepActive, sweepResults[uuid] == nil else { return }
        sweepResults[uuid] = verdict
    }

    /// 把读到的字节按每行 32 字节折行打印，一行太长看不清。
    private static func hexLines(_ data: Data, perLine: Int = 32) -> [String] {
        let hex = data.dkHex
        guard !hex.isEmpty else { return [] }
        var out: [String] = []
        var idx = hex.startIndex
        let step = perLine * 2
        while idx < hex.endIndex {
            let end = hex.index(idx, offsetBy: step, limitedBy: hex.endIndex) ?? hex.endIndex
            out.append("      \(hex[idx..<end])")
            idx = end
        }
        return out
    }

    /// 连上之后把**每一个**特征都读一遍，记录车端怎么回。
    ///
    /// 这一步是为了把「谁要求加密」这件事问清楚，不再靠猜：
    /// - 某个特征读回来 0x05 / 0x0F → 车端确实要求加密，iOS 会因为这次读操作自动开始
    ///   系统配对；以后自研链路连上第一件事就是读它，配对不再需要银基；
    /// - 全部明文可读 → 车端不靠 SMP，六位数纯粹是应用层口令，问题只在写码时机/格式。
    // MARK: - 清除本机 SMP 配对

    /// iOS 没有公开接口删除 BLE 配对信息。当车端已经删掉记录、手机还留着 LTK 时，
    /// 每次连接都会拿旧密钥去加密，车端不认，于是报
    /// 「The specified device has disconnected from us」（peerRemovedPairingInformation），
    /// 或者在加密阶段超时。清掉手机这一侧，双方才回到「从未配对」，
    /// 车端才会重新发起 Security Request，系统框也才有意义。
    /// 用的是 CoreBluetooth 的 CBPairingAgent，只在自签安装下使用。
    func runBondReset(expectedName: String, vin: String) {
        guard !running, !daemonRunning else { return }
        reset()
        do {
            self.expectedName = try SelfPairingConfigurationStore.expectedName(vin: vin, explicitName: expectedName)
        } catch { fail(error.localizedDescription); return }
        running = true
        pairingVIN = vin
        phase = .preparing
        detail = "清除本机配对记录…"

        Task { [weak self] in
            guard let self else { return }
            self.log("=== 清除本机 BLE 配对（SMP）===")
            self.ensureCentral()
            try? await self.waitPoweredOn()
            var target = self.knownPeripheral()
            if target == nil {
                self.log("· 没有记住的车机，先扫 6 秒找它")
                await self.prefetchAdvertisement(seconds: 6)
                target = self.peripheral ?? self.knownPeripheral()
            }
            guard let p = target else {
                self.log("✗ 没扫到 CHR 车机，无法定位要清除的对象")
                self.phase = .finished
                self.detail = "没找到车机"
                self.shutdown()
                return
            }
            self.log("· 对象 \(p.name ?? "未知")  \(p.identifier.uuidString)")
            let result = Self.unpairPeer(p, central: self.central)
            self.log(result.ok ? "✓ \(result.message)" : "✗ \(result.message)")
            if result.ok {
                self.log("· 下一步：连一次车，或让车机进「添加钥匙」")
                self.log("  系统框弹出来时填广播里那条码；框里数字若和日志不一致，以框里为准，")
                self.log("  那就说明码算错了 —— 把框里的数字发我。")
            }
            self.phase = .finished
            self.detail = result.ok ? "配对记录已清除" : "清除失败，见日志"
            self.shutdown()
        }
    }

    private static func unpairPeer(_ peer: CBPeripheral,
                                   central: CBCentralManager?) -> (ok: Bool, message: String) {
        guard let cls = NSClassFromString("CBPairingAgent") else {
            return (false, "系统里没有 CBPairingAgent，这条路走不通")
        }
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("initWithCentralManager:")
        let unpairSel = NSSelectorFromString("unpairPeer:")
        guard let allocMethod = class_getClassMethod(cls, allocSel),
              let initMethod = class_getInstanceMethod(cls, initSel),
              let unpairMethod = class_getInstanceMethod(cls, unpairSel) else {
            return (false, "CBPairingAgent 接口不完整（系统版本可能变了）")
        }
        typealias AllocFn = @convention(c) (AnyClass, Selector) -> AnyObject
        typealias InitFn = @convention(c) (AnyObject, Selector, AnyObject?) -> AnyObject
        typealias UnpairFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        let allocFn = unsafeBitCast(method_getImplementation(allocMethod), to: AllocFn.self)
        let initFn = unsafeBitCast(method_getImplementation(initMethod), to: InitFn.self)
        let unpairFn = unsafeBitCast(method_getImplementation(unpairMethod), to: UnpairFn.self)
        let agent = initFn(allocFn(cls, allocSel), initSel, central)
        unpairFn(agent, unpairSel, peer)
        return (true, "已请求清除本机对该车的配对信息")
    }

    func runPermissionSweep(expectedName: String, vin: String) {
        guard KeyAccessGate.unlocked(vin: vin) else {
            fail("请先在「蓝牙钥匙本地配置」保存当前车辆的配置。")
            return
        }
        guard !running, !daemonRunning else { return }
        reset()
        running = true
        sweepActive = true
        self.expectedName = expectedName.uppercased()
        pairingVIN = vin
        pairingState.begin(vin: vin)
        phase = .preparing
        detail = "加密权限扫描：逐个特征问车端要不要加密…"

        Task { [weak self] in
            guard let self else { return }
            var report = ["=== 加密权限扫描（不用银基）==="]
            do {
                try await self.scanAndConnect()
                try await self.discoverAndSubscribe()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard self.linkAlive, let p = self.peripheral else {
                    throw SelfKeyError.disconnected
                }
                let chars = (p.services ?? []).flatMap { service in
                    (service.characteristics ?? []).map { (service.uuid.uuidString, $0) }
                }
                self.log("· 共 \(chars.count) 个特征，逐个 read（每个等 1.3 秒）")
                for (service, c) in chars {
                    let uuid = c.uuid.uuidString
                    if !self.sweepOrder.contains(uuid) { self.sweepOrder.append(uuid) }
                    let props = Self.describeProperties(c.properties)
                    self.log("→ 读 \(service)/\(uuid) [\(props)]")
                    p.readValue(for: c)
                    let start = Date()
                    while self.linkAlive,
                          self.sweepResults[uuid] == nil,
                          Date().timeIntervalSince(start) < 1.3 {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    if let v = self.sweepResults[uuid] {
                        self.log("  ⟹ \(uuid)：\(v)")
                    } else {
                        self.log("  ⟹ \(uuid)：没回应（1.3 秒无回调）")
                        self.sweepResults[uuid] = "没回应"
                    }
                    if !self.linkAlive { break }
                }
                let triggers = self.sweepResults.filter { $0.value.contains("配对触发点") }
                self.log("")
                for (uuid, v) in self.sweepResults.sorted(by: { $0.key < $1.key }) {
                    self.log("  \(uuid)  \(v)")
                    if let body = self.sweepBodies[uuid], !body.isEmpty {
                        for line in Self.hexLines(body) { self.log(line) }
                    }
                }
                if triggers.isEmpty {
                    let line = "结论：车端没有任何特征要求加密 → 不走 SMP，配对全在应用层。六位数只是应用层口令，问题在写码的时机/格式，不在系统配对。"
                    self.log("  ⟹ " + line)
                    report.append(line)
                } else {
                    let names = triggers.keys.sorted().joined(separator: "、")
                    let line = "结论：\(names) 要求加密 → 这就是配对触发点。自研链路连上后先读它，iOS 会自动发起配对，不需要银基。"
                    self.log("  ⟹ " + line)
                    report.append(line)
                }
                report.append("扫描了 \(self.sweepResults.count) 个特征，链路\(self.linkAlive ? "存活" : "已断")")
            } catch {
                let m = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                self.log("✗ 扫描中断：\(m)")
                report.append("扫描中断：\(m)")
            }
            self.sweepActive = false
            self.log("")
            for line in report { self.log(line) }
            self.phase = .finished
            self.detail = "扫描结束，结论在日志末尾。"
            self.shutdown()
        }
    }

    private static func describeProperties(_ p: CBCharacteristicProperties) -> String {
        var parts: [String] = []
        if p.contains(.read) { parts.append("r") }
        if p.contains(.write) { parts.append("w") }
        if p.contains(.writeWithoutResponse) { parts.append("W") }
        if p.contains(.notify) { parts.append("n") }
        if p.contains(.indicate) { parts.append("i") }
        if p.contains(.broadcast) { parts.append("b") }
        return parts.isEmpty ? "?" : parts.joined()
    }

    private func runProbePhases(into report: inout [String]) async throws {
        let configuration = try SelfPairingConfigurationStore.resolve(vin: pairingVIN, expectedName: expectedName)
        pairCodeConfiguration = configuration
        expectedName = configuration.target.advertisedName
        // ── A：连上就静默 ──────────────────────────────────────────
        log("──── A 段：连上后什么都不发，看车端会不会自己断 ────")
        try await scanAndConnect()
        try await discoverAndSubscribe()
        let aStart = Date()
        let aBytes = rxNotifyBytes
        while linkAlive, Date().timeIntervalSince(aStart) < 25 {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let aSeconds = Int(Date().timeIntervalSince(aStart).rounded())
        let aUp = rxNotifyBytes - aBytes
        // 车端进「配对模式」时有可能把服务表整个换一套，所以这里重新发现一次，
        // 把它此刻真实暴露的东西打出来——如果多出特征，那个才是官方写码用的。
        if linkAlive, let p = peripheral {
            log("· 重新枚举一次服务表（车端可能在期间加开了配对相关服务）")
            p.discoverServices(nil)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            dumpServiceMap()
        }
        let aLine = "A 静默 \(aSeconds)s：链路\(linkAlive ? "存活" : "已被车端断开")，车端上行 \(aUp) 字节"
        report.append(aLine)
        log("  ⟹ \(aLine)")
        if !linkAlive {
            report.append("结论：握手是多余变量 —— 车端在「未绑定」状态下一刻都不留，先解决绑定，再谈协议")
            return
        }

        // ── B：只写 4 字节配对码 ──────────────────────────────────
        log("──── B 段：只写 4 字节配对码（不握手）────")
        let code = outgoingPairCode ?? pairingCode ?? ""
        if code.isEmpty {
            log("· 这一轮没算出配对码（广播里没有新鲜数），跳过 B 段")
            report.append("B 段：没算出配对码，跳过")
        } else {
            pendingPairCode = code
            didWritePairCode = false
            roundStatus = []
            roundWriteError = nil
            let bStatusBefore = roundStatus.count
            let bBytes = rxNotifyBytes
            let bStart = Date()
            writePairCodeBare(reason: "三段观察 · 不握手")
            while linkAlive, Date().timeIntervalSince(bStart) < 20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let bSeconds = Int(Date().timeIntervalSince(bStart).rounded())
            let bUp = rxNotifyBytes - bBytes
            var bParts = ["码 \(code)"]
            if let e = roundWriteError { bParts.append("写被拒「\(e)」") }
            else if bareWriteInFlight { bParts.append("写回执没回来") }
            else { bParts.append("写已确认") }
            bParts.append(bUp == 0 ? "车端零上行" : "车端上行 \(bUp) 字节")
            bParts.append(roundStatus.count > bStatusBefore ? "状态:\(roundStatus.joined(separator: "/"))" : "没吐状态字节")
            bParts.append(linkAlive ? "链路还在（\(bSeconds)s）" : "\(bSeconds)s 后断开")
            let bLine = "B 写码：" + bParts.joined(separator: " · ")
            report.append(bLine)
            log("  ⟹ \(bLine)")
        }
        guard linkAlive else {
            report.append("结论：车端收到码就断 —— 这个码它不认，或者这个时刻它不认（下一步换候选/换时刻）")
            return
        }

        // ── C：只发一帧能力查询 ──────────────────────────────────
        log("──── C 段：只发一帧能力查询（ff/a1），看车端认不认这条链路 ────")
        let cBytes = rxNotifyBytes
        let capability = Data(dkHex: "011101000fff0000000f010001000101000000")!
        do {
            try await send(DKFrame.encode(type: 0xff, cmd: 0xa1, messageId: 0x0000, payload: capability))
            log("→ 能力查询已发")
        } catch {
            let m = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            log("✗ 能力查询没发出去：\(m)")
            report.append("C 探测：发不出去（\(m)）")
            return
        }
        let cStart = Date()
        while linkAlive, Date().timeIntervalSince(cStart) < 8 {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let cUp = rxNotifyBytes - cBytes
        let cLine = "C 探测：车端上行 \(cUp) 字节，链路\(linkAlive ? "还在" : "已断")"
        report.append(cLine)
        log("  ⟹ \(cLine)")
        if cUp > 0 {
            report.append("结论：链路和帧格式都没问题 —— 卡点在「会话」那一步（会话请求被车端判为无效）")
        } else {
            report.append("结论：车端连能力查询都不回 —— 这条链路它没当成可用通道（绑定/钥匙注册没做）")
        }
    }

    /// 把车上所有服务/特征打进日志。带 `*` 的是 authenticated-signed-writes，
    /// 带 `w` 的是普通可写——想触发系统配对框，要找的就是这两类里的一个。
    private func dumpServiceMap() {
        let services = peripheral?.services ?? []
        log("· 车上共 \(services.count) 个服务（只读枚举，用来找触发器）")
        for s in services {
            let chars = otherChars[s.uuid.uuidString] ?? s.characteristics ?? []
            let desc = chars.map { "\($0.uuid.uuidString.prefix(4))[\(Self.flags($0.properties))]" }
            log("  \(s.uuid.uuidString.prefix(8))  \(desc.joined(separator: " "))")
        }
    }

    private func handleDiscover(_ peripheral: CBPeripheral, name: String, rssi: Int, adv: String = "",
                                manufacturer: Data? = nil) {
        guard rssi != 127,
              SelfKeyFlowPolicy.acceptsAdvertisement(name: name, expectedName: expectedName,
                  identifier: peripheral.identifier, selectedIdentifier: self.peripheral?.identifier) else { return }
        lastRSSI = rssi
        if let mf = manufacturer {
            candidateAdvertisements[peripheral.identifier] = mf
            if !expectedName.isEmpty || self.peripheral != nil { absorbAdvertisement(mf) }
        }
        if advLogged.insert(peripheral.identifier).inserted {
            log("· \(name) 广播：\(adv)  首帧 \(rssi) dBm")
            if !adv.contains("FFF0") {
                log("  ⚠️ 广播里没有 FFF0 —— 所以按 FFF0 过滤的扫描一帧都收不到，必须全量扫或直连")
            }
        }
        if candidates[peripheral.identifier].map({ $0.rssi < rssi }) ?? true {
            candidates[peripheral.identifier] = (peripheral, name, rssi)
        }
        if !expectedName.isEmpty, name == expectedName {
            let st = Self.stateLabel(peripheral.state)
            log("· 扫到本车 \(name)（\(rssi) dBm，state=\(st)）")
            if peripheral.state == .connected {
                log("⚠️ 本车当前已被某条链路连着，接下来会先断开再连")
            }
            finishScan()
        }
    }

    private func handleConnected() {
        linkAlive = true
        pendingReconnect = false
        // 记住这台车机：下一轮（尤其是 App 在后台被挂起时）直接 connect，
        // 不再依赖扫描。没有这一步，后台永远等不到广播回调。
        if let p = peripheral {
            let wasKnown = UserDefaults.standard.string(forKey: Self.periphKey)
            UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.periphKey)
            let name = candidates[p.identifier]?.name ?? p.name?.uppercased() ?? expectedName
            UserDefaults.standard.set(name, forKey: Self.periphNameKey)
            if wasKnown != p.identifier.uuidString {
                log("· 已记住车机 \(p.identifier.uuidString.prefix(8))…，以后直连")
            }
        }
        guard let w = connectWaiter else { return }
        connectWaiter = nil
        w.resume(returning: true)
    }

    private func handleConnectFailed(_ note: String?, pairing: Bool = false) {
        log("· 连接失败\(note.map { "：\($0)" } ?? "")")
        if pairing {
            notePairingRequired("连接阶段要求配对")
            return
        }
        guard let w = connectWaiter else { return }
        connectWaiter = nil
        w.resume(returning: false)
    }

    private func handleDisconnected(_ note: String?, pairing: Bool = false) {
        linkAlive = false
        // A fast system reconnect must not inherit the previous connection's
        // authenticated-state indicator before a new frame is verified.
        verifiedFrameCount = 0
        writeReceipts.reset()
        bareWriteInFlight = false
        deferredPairCodeReason = nil
        pendingPairCode = nil
        pendingPairNonce = ""
        postConnectNonceSeen = false
        clearPairCode()
        stopPairingWatch()
        if let w = writeWaiter { writeWaiter = nil; w.resume(returning: false) }
        // 这一轮是我们自己收的尾，不是车端踢人。分开记，日志才读得准。
        if intentionalShutdown {
            intentionalShutdown = false
            log("· 本轮结束，已主动断开\(note.map { "（\($0)）" } ?? "")")
            if !pairingVIN.isEmpty { pairingState.disconnected(vin: pairingVIN) }
            return
        }
        log("· 车端断开\(note.map { "：\($0)" } ?? "")")
        if !pairingVIN.isEmpty { pairingState.disconnected(vin: pairingVIN) }
        // 「连上后 5~8 秒被踢、期间车端只吐过 1 个字节」这个形状非常固定，
        // 官方 SDK 在同一台车上的原生日志写的是：
        //   didDisconnectCallback: Disconnected after pair failed
        //   didConnectCallback: VCKBleAdapter failed to paire.
        // 也就是 SMP（BLE 绑定）失败：手机侧存的密钥和车端的不一致，
        // 或车端根本不在「添加钥匙」的状态。这一条不是协议能绕过去的。
        if let opened = linkOpenedAt, !pairing, sessionKey == nil {
            let lived = Date().timeIntervalSince(opened)
            if lived < 12, rxNotifyBytes <= 4 {
                log("  ⟹ 无操作状态下连上 \(Int(lived)) 秒就断，车端一共只给了 \(rxNotifyBytes) 字节。")
                log("     加密权限扫描已实测：车端没有任何特征要求加密，SMP 这条路已排除。")
                log("     所以这不是配对问题，是车端在「未绑定」状态下限时踢链路。")
            }
        }
        if pairing {
            notePairingRequired("链路因加密/配对失败断开")
            return
        }
        if daemonRunning {
            // 常驻模式交给 holdUntilBroken 抛错重连，这里不能把 running 置 false。
            detail = "链路断开，准备重连…"
            if let w = connectWaiter { connectWaiter = nil; w.resume(returning: false) }
            // 关键：在回调里**同步**把重连请求挂给系统，不要等循环里的 sleep。
            // iOS 给后台 App 的执行时间只有几秒，一等就被挂起，之后什么都不会跑。
            armPendingReconnect()
            return
        }
        if running, phase == .session {
            // 会话建完才断，是这条链路最要紧的失败：以前这里什么都不写，界面还继续
            // 「会话保持中 剩余 2xx 秒」，把一次死链讲成了正常。
            log("✗ 会话建立后车端断开：会话后上行 \(rxNotifyBytes - rxNotifyBytesAtOpen) 字节"
                + (rxFirstBytes.isEmpty ? "（一个字都没收到）" : "，首字节 \(rxFirstBytes)"))
            running = false
        }
        if running, phase != .session {
            phase = .failed
            detail = "被车端断开。"
            running = false
        }
        if let w = connectWaiter { connectWaiter = nil; w.resume(returning: false) }
    }

    /// 断线后立刻挂一条 pending connect。
    ///
    /// 为什么必须在这个回调里同步做：iOS 给后台 App 的执行窗口只有几秒，
    /// 一旦被挂起，sleep、扫描、定时器全部停摆。而 `connect()` 是交给**系统**排队的：
    /// 车一出现，系统自己把链路建起来并把进程唤醒——这是后台自动解锁唯一可靠的路。
    private func armPendingReconnect() {
        guard daemonRunning else { return }
        // 配对没做完就不挂重连：挂上去等于「车一出现就再弹一次配对框」。
        guard !needsPairing else {
            log("· 还需要先配对，这次不挂重连")
            return
        }
        guard let p = peripheral ?? knownPeripheral() else {
            log("· 没有已知车机可直连，只能靠下一轮扫描")
            return
        }
        p.delegate = self
        peripheral = p
        pendingReconnect = true
        linkAlive = false
        var options: [String: Any] = [:]
        if #available(iOS 17.0, *) {
            // 让系统在车机重新出现时自动重连，而不是等我们醒来再发一次 connect。
            options[CBConnectPeripheralOptionEnableAutoReconnect] = true
        }
        central?.connect(p, options: options.isEmpty ? nil : options)
        log("· 已把重连请求挂给系统（车一出现就自动连，App 被挂起也不丢）")
    }

    /// 回前台时补一刀：万一 pending connect 在挂起期间被系统清掉，
    /// 这里重新挂上，避免"打开 App 也没反应"。
    func nudgeDaemon() {
        guard daemonRunning else { return }
        guard !needsPairing else { return }
        if linkAlive { return }
        if pendingReconnect, let p = peripheral, p.state == .connecting {
            return
        }
        log("· 回到前台，检查链路并补挂重连")
        armPendingReconnect()
    }

    // MARK: 系统配对

    /// 系统配对没做成时 CoreBluetooth 回的那几种错误。
    ///
    /// 判定依据：CBError 14（对端不认本机的旧配对信息，或要求重新配对）、
    /// CBATT 的 0x05 需要认证 / 0x08 需要授权 / 0x0C 密钥长度不足 / 0x0F 需要加密。
    /// 这几种含义相同：链路要求加密，而本机没有可用配对 —— 重连多少次都一样，
    /// 只能让用户去车机上取一次配对码。
    nonisolated static func isPairingFailure(_ error: Error?) -> Bool {
        guard let error else { return false }
        let ns = error as NSError
        if ns.domain == CBErrorDomain, ns.code == CBError.peerRemovedPairingInformation.rawValue {
            return true
        }
        if ns.domain == CBATTErrorDomain {
            let codes = [
                CBATTError.insufficientAuthentication.rawValue,
                CBATTError.insufficientAuthorization.rawValue,
                CBATTError.insufficientEncryptionKeySize.rawValue,
                CBATTError.insufficientEncryption.rawValue,
            ]
            if codes.contains(ns.code) { return true }
        }
        // 兜底：系统偶尔只给一句文案。宁可多认一次，也不要让用户卡在
        // 「一直重连、配对框反复弹」却又说不出原因的状态里。
        let text = ns.localizedDescription.lowercased()
        return text.contains("pairing") || text.contains("encryption")
            || text.contains("配对") || text.contains("加密")
    }

    /// 记下「需要先配对」并把所有重试停掉。
    ///
    /// 关键在「停」：系统的配对框是模态的，常驻还在连就会一取消又弹一次，
    /// 用户看到的是框反复闪现、App 永远卡在握手 —— 比直接说清原因糟得多。
    private func notePairingRequired(_ reason: String) {
        guard !needsPairing else { return }
        needsPairing = true
        UserDefaults.standard.set(true, forKey: SelfKeyChannel.pairingKey)
        pendingReconnect = false
        log("✗ 需要先和这台车完成一次系统配对：\(reason)")
        if daemonRunning {
            log("⚠️ 常驻已暂时停下：配对没做完之前，重连只会反复弹配对框")
            stopDaemon(releaseToSdk: true)
        }
        // stopDaemon 会把 phase 归零，所以状态放在它之后再写。
        phase = .pairing
        detail = SelfKeyChannel.pairingGuidance
        running = false
        if let w = connectWaiter { connectWaiter = nil; w.resume(returning: false) }
        if let w = discoverWaiter { discoverWaiter = nil; w.resume(returning: false) }
        if let w = writeWaiter { writeWaiter = nil; w.resume(returning: false) }
        if let w = notifyWaiter { notifyWaiter = nil; w.resume() }
    }

    /// 用户在车机上配好之后调用：清掉拦截，允许重新连接。
    func clearPairingBlock() {
        guard needsPairing else { return }
        needsPairing = false
        UserDefaults.standard.set(false, forKey: SelfKeyChannel.pairingKey)
        log("· 已解除配对拦截，可以重新连接")
    }

    private func fail(_ message: String) {
        log("✗ \(message)")
        phase = .failed
        detail = message
        running = false
        finishScan()
        if let w = connectWaiter { connectWaiter = nil; w.resume(returning: false) }
        // 蓝牙被关掉/权限被拒这类错误重试也没用，直接把常驻停掉并归还链路。
        if daemonRunning {
            log("⚠️ 常驻已暂停")
            stopDaemon(releaseToSdk: true)
        }
    }
}

extension SelfKeyChannel: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let note = error?.localizedDescription
        let pairing = Self.isPairingFailure(error)
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleServices(note, pairing: pairing)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let chars = (service.characteristics ?? []).map { ($0.uuid.uuidString, $0) }
        let svc = service.uuid
        let note = error?.localizedDescription
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleCharacteristics(service: svc, chars, note: note)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        let uuid = characteristic.uuid.uuidString
        let notifying = characteristic.isNotifying
        let note = error?.localizedDescription
        let pairing = Self.isPairingFailure(error)
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleNotifyState(uuid, notifying: notifying, note: note, pairing: pairing)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let note = error?.localizedDescription
        let pairing = Self.isPairingFailure(error)
        let uuid = characteristic.uuid.uuidString
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            guard uuid == channel.txUUID.uuidString else { return }
            channel.handleWrite(note, pairing: pairing)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid.uuidString
        let data = characteristic.value ?? Data()
        let note = error?.localizedDescription
        let domain = (error as NSError?)?.domain
        let code = (error as NSError?)?.code
        let identifier = peripheral.identifier
        onMain { channel in
            guard channel.peripheral?.identifier == identifier else { return }
            channel.handleValue(uuid: uuid, data: data, note: note, domain: domain, code: code)
        }
    }

    // MARK: 主线程处理

    private func handleServices(_ note: String?, pairing: Bool = false) {
        if let note {
            log("✗ 发现服务失败：\(note)")
            if pairing { notePairingRequired("发现服务要求加密链路") }
            resumeDiscover(false)
            return
        }
        guard let all = peripheral?.services, all.contains(where: { $0.uuid == serviceUUID }) else {
            log("✗ 车端没有 FFF0")
            resumeDiscover(false)
            return
        }
        // 每个服务都要全量发现特征。
        // 「只按 FFF0 发现」这条错了很多轮：FFE1 在 **FFE0** 里面，从来没被发现过，
        // 于是 setNotifyValue 对它永远是空操作，车端往 FFE1 推的「链路就绪 0x81」
        // 一次都收不到——日志里等 2 秒超时、然后照常握手，就是这么来的。
        awaitingChars = all.count
        for extra in all {
            peripheral?.discoverCharacteristics(nil, for: extra)
        }
    }

    private func handleCharacteristics(service: CBUUID, _ chars: [(String, CBCharacteristic)], note: String?) {
        if let note { log("✗ 发现特征失败（\(service.uuidString)）：\(note)") }
        // 用「替换」而不是「追加」：重新枚举服务表时同一个服务会再回来一次，
        // 追加会让清单里出现重复项，也会把已经消失的特征留在表里。
        var list: [CBCharacteristic] = []
        for (_, c) in chars {
            switch c.uuid {
            case txUUID: txChar = c
            case rxUUID: rxChar = c
            default: break
            }
            list.append(c)
        }
        otherChars[service.uuidString] = list
        if awaitingChars > 0 { awaitingChars -= 1 }
        if awaitingChars > 0 { return }
        // 全发现的收尾：把所有能订阅的通道一次性订上，别再漏 FFE1。
        // 每一轮都把 **全部** 服务打出来：车端进配对模式时可能临时加开服务，
        // 新增的那个才是官方写码/配对走的口子。
        for service in (peripheral?.services ?? []) {
            let list = otherChars[service.uuid.uuidString] ?? []
            guard !list.isEmpty else {
                log("· 特征就绪 \(service.uuid.uuidString.prefix(8)): （空）")
                continue
            }
            let desc = list.map { "\($0.uuid.uuidString.prefix(4))[\(Self.flags($0.properties))]" }
            log("· 特征就绪 \(service.uuid.uuidString.prefix(8)): \(desc.joined(separator: " "))")
        }
        resumeDiscover(txChar != nil && rxChar != nil)
    }

    static func flags(_ p: CBCharacteristicProperties) -> String {
        var s = ""
        if p.contains(.read) { s += "r" }
        if p.contains(.write) { s += "w" }
        if p.contains(.writeWithoutResponse) { s += "W" }
        if p.contains(.notify) { s += "n" }
        if p.contains(.indicate) { s += "i" }
        if p.contains(.authenticatedSignedWrites) { s += "*" }
        return s
    }

    private func resumeDiscover(_ ok: Bool) {
        guard let w = discoverWaiter else { return }
        discoverWaiter = nil
        w.resume(returning: ok)
    }

    private func handleNotifyState(_ uuid: String, notifying: Bool, note: String?, pairing: Bool = false) {
        if let note {
            log("· 订 \(String(uuid.prefix(4))) 失败：\(note)")
            if pairing { notePairingRequired("订阅状态需要加密链路") }
        } else {
            log("· 已订 \(String(uuid.prefix(4))) notify=\(notifying)")
        }
        // 只等 FFE1 的 0x81（或 2 秒超时），不拿 FFF2 的订阅状态当就绪信号。
    }

    private func handleWrite(_ note: String?, pairing: Bool = false) {
        guard let ticket = writeReceipts.receive() else {
            log("· 忽略没有本轮写入归属的 FFF1 回执")
            return
        }
        if ticket.kind == .pairing {
            bareWriteInFlight = false
            if let note {
                roundWriteError = note
                // A rejected write was not delivered; a later explicit request can retry it.
                lastWrittenCode = nil
                log("· 配对码没写进去：\(note)")
            } else {
                log("· 配对码已写进 FFF1，等车端回状态字节")
            }
            flushDeferredPairCode()
            return
        }
        guard let w = writeWaiter else { flushDeferredPairCode(); return }
        writeWaiter = nil
        if let note { log("· 写入报错：\(note)") }
        if pairing {
            if didWritePairCode {
                log("· 写入要求加密，等待系统配对结果")
            } else {
                notePairingRequired("写入被拒，要求加密")
            }
        }
        w.resume(returning: note == nil)
        flushDeferredPairCode()
    }

    /// 车端的配对状态字节。来源：`-[VCKBleAdapter(InnerMethods) parseStatusValue:]`
    /// 反汇编（0x77E70），它对 FFF2 通知的首字节做了 `byte & 0xF0` 分派：
    ///   0x10 → 配对复位（setPairStatus:0）
    ///   0x20 → 配对没通过（callback paired:NO）
    ///   0x40 → **要配对码**：紧接着调 `writePairCodeToBle:`，这就是官方写码的触发点
    ///   0x81 → 配对完成（随后 disconnect / 记耗时）
    private func handleStatusBytes(_ data: Data) {
        let hex = data.dkHex
        for byte in [UInt8](data) {
            // 记进本轮观察：全诊断靠它判断「车端到底回了 81 还是 20」。
            roundStatus.append(String(format: "%02x", byte))
            switch byte & 0xF0 {
            case 0x40 where byte == 0x40:
                sawPairRequest = true
                log("← 状态字节 \(hex)：车端在要配对码")
                if let code = outgoingPairCode ?? pairingCode {
                    pairingState.receive(code: code, vin: pairingVIN)
                }
                writePairCodeBare(reason: "车端索取")
            case 0x20:
                log("← 状态字节 \(hex)：车端说这次配对没通过")
                pairingState.failed(vin: pairingVIN)
            case 0x10:
                log("← 状态字节 \(hex)：配对窗口未开（或已复位）")
            default:
                if byte == 0x81 {
                    log("← 状态字节 81：车端说配对完成，绑定应该已经建立")
                    pairingState.paired(vin: pairingVIN)
                    finishPairingDisplay()
                } else {
                    log("← 状态字节 \(hex)：短包，未识别")
                }
            }
        }
    }

    private func handleValue(uuid: String, data: Data, note: String? = nil,
                             domain: String? = nil, code: Int? = nil) {
        // 加密权限扫描：读到什么、被拒成什么样，都先记进本轮结果。
        if sweepActive {
            if let verdict = Self.sweepVerdict(note: note, domain: domain, code: code) {
                recordSweep(uuid, verdict)
            } else if !data.isEmpty {
                recordSweep(uuid, "明文可读（\(data.count) 字节）")
                if sweepBodies[uuid] == nil { sweepBodies[uuid] = data }
            }
        }
        guard !data.isEmpty else { return }
        // 先记原始字节：这一步不看类型、不看解析结果。
        // 只要车端往上推了一个字节，计数就不会是 0——用它把「没发」和「发了但我们没认出」分开。
        rxNotifyCount += 1
        rxNotifyBytes += data.count
        if rxFirstBytes.isEmpty { rxFirstBytes = data.prefix(4).dkHex }
        if phase == .session || pairProbeRunning {
            // 会话建立后（或三段观察期间）每一包都记一行，发行版也留：
            // 不带明文，只要大小和首字节。
            log("· 上行 \(data.count) 字节 首字节 \(data.prefix(4).dkHex)")
        }

        if uuid == sideUUID.uuidString {
            // FFE1 是官方 `parseStatusValue:` 分派的**状态**通道，不是数据通道。
            // 0x20 在官方语义里就是「这次配对没通过」，以前这里写成「链路就绪」，
            // 等于把车端唯一一句明确的否定回复当成了握手成功。
            let first = data.first.map { String(format: "%02x", $0) } ?? "-"
            switch first {
            case "20":
                log("← FFE1 \(data.dkHex)：车端报「配对未通过」（0x2X）")
                roundStatus.append(first)
                pairingState.failed(vin: pairingVIN)
            case "10":
                log("← FFE1 \(data.dkHex)：配对窗口未开（0x1X）")
            case "40":
                log("← FFE1 \(data.dkHex)：车端在要配对码（0x4X）")
                sawPairRequest = true
                writePairCodeBare(reason: "FFE1 索取")
            case "81":
                log("← FFE1 \(data.dkHex)：车端报「配对完成」（0x81）")
                pairingState.paired(vin: pairingVIN)
                finishPairingDisplay()
            default:
                log("← FFE1 \(data.dkHex)（状态字节，未识别）")
            }
            if let w = notifyWaiter { notifyWaiter = nil; w.resume() }
            return
        }
        guard uuid == rxUUID.uuidString else { return }

        // 短包是车端的「配对状态字节」，不是数据帧。官方 `parseStatusValue:` 就是按
        // 首字节的高半字节分派：0x1X 复位、0x2X 配对失败、0x4X 要配对码、0x81 配对完成。
        // 这些字节要是混进帧缓冲，后面每一条正常帧都会整体错位（缓冲区首字节不是 0x10）。
        if data.count < 6 {
            handleStatusBytes(data)
            return
        }

        buffer.append(data)
        while buffer.count >= 6 {
            // ⚠️ removeFirst 会让 Data 的 startIndex 前移，之后再用 buffer[2] 就
            // 会越界触发 Swift 运行时陷阱（SIGTRAP）。所以一律按 startIndex 偏移取，
            // 并且切完立刻重建成新的 Data，把索引归零。
            let base = buffer.startIndex
            let declared = Int(buffer[base + 2]) << 8 | Int(buffer[base + 3])
            // 分片消息首片会声明总长（如 218），等不齐就先留着
            guard declared > 0, buffer.count >= 6 + declared else { return }
            let frameData = Data(buffer[base..<(base + 6 + declared)])
            buffer = Data(buffer[(base + 6 + declared)...])
            guard let frame = DKFrame.parse(frameData) else { return }
            deliver(frame)
        }
    }
}

// MARK: - 数据帧

/// 下行 `0x10/a1` 的 payload 是 144 字节 = 密文 128 + 标签 16。
///
/// 会话密钥 `SHA256(serverRandom‖localRandom‖00000001)[16:32]` 已经由 challenge /
/// 会话应答的往返验证过。数据通道的规则按原生实现对齐：
/// **counter 先加 1，IV = AES-ECB(key, counter)，尾巴 16 字节 = CMAC(key, counter‖密文)**。
/// 判据不再靠猜明文长什么样——MAC 对上就说明密钥和 counter 同时正确。
final class DataFrameCracker {

    let sessionKey: Data
    let counter: Data
    let serverRandom: Data
    let localRandom: Data
    let rootKey: Data

    private(set) var winner: String?
    private(set) var lastFrameVerified = false

    /// 上行用的发送计数器：原生实现是「先用后加」——**先把 counter 加 1，再拿它当 IV**。
    /// 之前一直按 counter 原值算 IV，所以 5 组候选全部解不开。
    private var txCounter: Data

    /// 已经锁定的下行 counter 偏移。锁上之后不再每次重试 0…8。
    private var rxOffset: Int?

    init(sessionKey: Data, counter: Data, serverRandom: Data, localRandom: Data, rootKey: Data) {
        self.sessionKey = sessionKey
        self.counter = counter
        self.serverRandom = serverRandom
        self.localRandom = localRandom
        self.rootKey = rootKey
        self.txCounter = counter
    }

    /// 16 字节大端计数器加 n。
    static func advance(_ base: Data, by n: Int) -> Data? {
        guard base.count == 16, n >= 0 else { return nil }
        var bytes = [UInt8](base)
        for _ in 0..<n {
            var carry = true
            for i in (0..<16).reversed() {
                if !carry { break }
                let r = bytes[i].addingReportingOverflow(1)
                bytes[i] = r.partialValue
                carry = r.overflow
            }
            if carry { return nil }
        }
        return Data(bytes)
    }

    /// 数据通道校验：标签是 `CMAC(key, counter ‖ 密文)`。
    /// **这是唯一能自证的判据** —— 不用猜明文长什么样，MAC 对上就够了。
    private func verify(payload: Data, counter ctr: Data) -> Data? {
        guard payload.count >= 32, payload.count % 16 == 0 else { return nil }
        let cipher = Data(payload.prefix(payload.count - 16))
        let tag = Data(payload.suffix(16))
        guard let expect = try? DKCrypto.cmac(key: sessionKey, message: ctr + cipher),
              expect == tag else { return nil }
        guard let iv = try? DKCrypto.aesECB(ctr, key: sessionKey),
              let plain = try? DKCrypto.aesCBC(cipher, key: sessionKey, iv: iv, encrypt: false),
              let body = DKCrypto.stripPad80(plain) else { return nil }
        return body
    }

    func open(_ payload: Data) -> Data? {
        lastFrameVerified = false
        guard payload.count >= 32, payload.count % 16 == 0 else { return nil }
        // ① MAC 自证：counter 可能是 seed、seed+1、seed+2…（取决于车端发了几帧）
        //    锁定值优先试，但**不放弃其他偏移** —— 一旦车端换了策略，锁死就再也解不开。
        var candidates: [Int] = rxOffset.map { [$0] } ?? []
        candidates += (0...8).filter { !candidates.contains($0) }
        for n in candidates {
            guard let ctr = Self.advance(counter, by: n), let body = verify(payload: payload, counter: ctr) else { continue }
            rxOffset = n
            winner = "帧校验通过 · 偏移 \(n)"
            lastFrameVerified = true
            return body
        }
        // ② 兜底：MAC 不过时按明文头试探（只在老样本/异常帧上走到这里）
        guard payload.count >= 128 else { return nil }
        let cipher = Data(payload.prefix(128))
        for n in 0...8 {
            guard let ctr = Self.advance(counter, by: n),
                  let iv = try? DKCrypto.aesECB(ctr, key: sessionKey),
                  let plain = try? DKCrypto.aesCBC(cipher, key: sessionKey, iv: iv, encrypt: false) else { continue }
            if plain.count > 4, plain[0] == 0x10 || (plain[0] == 0x90 && plain[1] == 0x73) {
                winner = "帧头匹配 · 偏移 \(n)（未校验）"
                rxOffset = n
                return plain
            }
        }
        return nil
    }

    /// 封一帧上行：`IV = ECB(key, counter+offset)` → `0x80` 填充 → CBC → CMAC 尾巴。
    ///
    /// 实测（build171，两帧连续状态帧）**下行是 counter+0，且不随帧递增**：
    /// 车端一直拿会话种子当 IV，只靠密文变化保证新鲜度。所以上游大概率也是 +0，
    /// 但银基原生实现里上行是「先用后加」，未实测前保留两种都能试。
    func seal(_ plaintext: Data, counterOffset offset: Int = 1) throws -> Data {
        guard offset == 0 || offset == 1 else { throw SelfKeyError.crypto("偏移模式只支持 0 / 1") }
        guard let ctr = Self.advance(txCounter, by: offset) else {
            throw SelfKeyError.crypto("发送计数器溢出，必须重建会话")
        }
        let iv = try DKCrypto.aesECB(ctr, key: sessionKey)
        let padded = DKCrypto.pad80(plaintext)
        let cipher = try DKCrypto.aesCBC(padded, key: sessionKey, iv: iv, encrypt: true)
        let tag = try DKCrypto.cmac(key: sessionKey, message: ctr + cipher)
        // offset=1 是「先用后加」：这帧用掉 ctr，下一帧从 ctr+1 起算。
        // offset=0 是「固定 IV」：counter 不动，和下行一致。
        if offset == 1 { txCounter = ctr }
        return cipher + tag
    }

    var txCounterFingerprint: String { txCounter.prefix(8).dkHex }

    /// 未命中时把「规则算出来的那一版」前 8 字节摆出来，方便回传后离线判断差在哪。
    func probe(_ payload: Data) -> String {
        guard payload.count >= 128 else { return "长度不足" }
        let cipher = Data(payload.prefix(128))
        guard let iv = try? DKCrypto.aesECB(counter, key: sessionKey),
              let plain = try? DKCrypto.aesCBC(cipher, key: sessionKey, iv: iv, encrypt: false)
        else { return "试算失败" }
        return "派生值=\(Data(plain.prefix(8)).dkHex)"
    }

    /// 状态明文：`90 73 02 04 + 4B 会话序号` 开头，后面是 tag/len/value 的 TLV。
    func describe(_ plain: Data) -> String? {
        guard plain.count >= 16 else { return nil }
        let base = plain.startIndex
        let head = Data(plain[base..<(base + 8)]).dkHex
        var parts: [String] = []
        var i = base + 8
        while i + 1 < plain.endIndex {
            let tag = plain[i], len = Int(plain[i + 1])
            let start = i + 2
            guard start + len <= plain.endIndex else { break }
            let val = Data(plain[start..<(start + len)])
            let shown = len <= 4
                ? String(val.reduce(0) { ($0 << 8) | Int($1) })
                : val.dkHex
            parts.append(String(format: "%02x=%@", tag, shown))
            i = start + len
        }
        return "头 \(head)  \(parts.joined(separator: " "))  (\(plain.count)B)"
    }
}

// MARK: - 小工具

extension Data {
    init?(dkHex: String) {
        let cleaned = dkHex.filter { $0.isHexDigit }
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var out = Data(capacity: cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        self = out
    }

    var dkHex: String { map { String(format: "%02x", $0) }.joined() }

    var dkHexBrief: String {
        count > 32 ? prefix(32).dkHex + " …(共 \(count)B)" : dkHex
    }
}

/// 发行版日志的可见性过滤。
///
/// 两条规则同时生效：
/// 1. 命中技术标记的行整行丢弃——握手帧、材料字节、UUID、字段偏移都在这一类；
/// 2. 保留下来的行再抹一遍数据串，万一将来新增了没覆盖到的调用点，
///    也不会把能用的字节漏出去。
///
/// 判定原则是「用户是否感知得到」。扫不到车、第几次失败、多久后重试、
/// 信号太远、会话建没建起来——这些留下；协议长什么样——这些不留。
enum DistSelfKeyLog {
    // 只丢真正的"调试噪音"。原来这里还列了 "← " 和 "→ "，等于把车端的
    // 每一句话（状态字节 0x20/0x40/0x81、FFE1 的链路就绪）统统丢掉了，
    // 于是日志里永远只有我们自己的动作，看起来就像"车端一言不发"。
    // 现在方向行保留，长的十六进制串由下面的正则统一脱敏。
    private static let technical: [String] = [
        "B（", "B，",                                 // 带字节数的载荷描述
        "TX=", "RX=", "CBCentralManager", "hex",     // 系统蓝牙栈的内部细节
    ]

    static func project(_ line: String) -> String? {
        guard !technical.contains(where: { line.contains($0) }) else { return nil }

        var out = line
        for (from, to) in [
            ("，把链路还给 SDK，避免钥匙彻底失效", "，稍后会自动再试"),
            ("把链路还给 SDK", "稍后再试"),
            ("· 停 SDK 自动重连", "· 已切换到本机蓝牙栈"),
            ("（pending connect）", ""),
            ("系统已替我们连上", "系统已自动连上"),
            ("系统替我们连上了", "系统自动连上了"),
            // 顺序要紧：先翻完整的 "state=connected"，再翻裸的 "state="。
            // 原来那条 ("connected", "已连接") 会把 "disconnected" 里的词根也换掉，
            // 于是系统错误句变成 "The device has dis已连接 from us"，反而更难懂。
            ("state=connected", "状态=已连接"),
            ("state=", "状态="),
            ("The specified device has disconnected from us.", "车端主动断开了连接"),
            ("The connection has timed out unexpectedly.", "车端在约定时间内没有响应"),
            ("先关掉「后台常驻」再手测", "先关掉「后台常驻」再手动连一次"),
        ] { out = out.replacingOccurrences(of: from, with: to) }

        // 保险层：广播名、VIN、长十六进制串一律不原样落盘。
        out = out.replacingOccurrences(of: "CHR[A-Fa-f0-9]{6,}", with: "本车", options: .regularExpression)
        out = out.replacingOccurrences(of: "(?<![A-Za-z0-9])[A-HJ-NPR-Z0-9]{11}([A-HJ-NPR-Z0-9]{6})(?![A-Za-z0-9])",
                                       with: "尾号 $1", options: .regularExpression)
        out = out.replacingOccurrences(of: "[A-Fa-f0-9]{16,}", with: "［数据］", options: .regularExpression)
        return out
    }
}

#endif
