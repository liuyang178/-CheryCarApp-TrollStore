//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
import Foundation
import CryptoKit

/// 自研版的设备身份校验，对应 CheryBLEKeySDK 的 `IngeekBLETarget`（`bleNameType=2`）。
///
/// 原厂方案：把原始六字节 `bleId` 做 SHA256，取前六字节转十二位十六进制，
/// 前面拼 `CHR` 就是车端广播名。配对码（`pairCodeType=2`）用的也是这个原始 ID，
/// **不是**广播名后缀。把后缀当 ID 会改变计算输入，扫到了也配不上。
///
/// 这里只做「两者是否自洽」的校验，不替调用方猜原始 ID：原始 ID 必须来自
/// 已核实的本车资料，本类型不会从后缀反推。
struct SelfKeyTarget: Equatable {
    let rawIdentifier: String      // 十二位大写十六进制，原始 bleId
    let advertisedSuffix: String   // 十二位大写十六进制，广播名后缀

    var advertisedName: String { "CHR" + advertisedSuffix }

    enum ValidationError: LocalizedError {
        case badIdentifier
        case badSuffix
        case mismatch(expected: String)

        var errorDescription: String? {
            switch self {
            case .badIdentifier:
                return "原始蓝牙 ID 不是十二位十六进制（可接受裸 hex 或六组冒号/连字符 MAC）。"
            case .badSuffix:
                return "广播名后缀不是十二位十六进制。"
            case let .mismatch(expected):
                return "原始 ID 与广播名后缀不自洽：按 SHA256 派生应为 \(expected)，实际是另一个值。"
            }
        }
    }

    init(rawIdentifier: String, advertisedSuffix: String) throws {
        guard let raw = Self.normalized(rawIdentifier) else { throw ValidationError.badIdentifier }
        guard let suffix = Self.normalized(advertisedSuffix) else { throw ValidationError.badSuffix }
        let expected = Self.derivedSuffix(forRaw: raw)
        guard expected == suffix else { throw ValidationError.mismatch(expected: expected) }
        self.rawIdentifier = raw
        self.advertisedSuffix = suffix
    }

    /// Accept ASCII hex or six exact MAC octets; never repair malformed input.
    static func normalized(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.hasPrefix("0X") { value.removeFirst(2) }
        if value.contains(":") || value.contains("-") {
            let separator: Character = value.contains(":") ? ":" : "-"
            let groups = value.split(separator: separator, omittingEmptySubsequences: false)
            guard groups.count == 6, groups.allSatisfy({ $0.count == 2 && $0.allSatisfy({ $0.isASCII && $0.isHexDigit }) }) else { return nil }
            value = groups.joined()
        }
        guard value.count == 12, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return value
    }

    /// `bleId`（十二位 hex）→ SHA256 前六字节 → 十二位大写 hex。
    static func derivedSuffix(forRaw raw: String) -> String {
        var bytes = [UInt8]()
        var index = raw.startIndex
        while index < raw.endIndex, bytes.count < 6 {
            let next = raw.index(index, offsetBy: 2)
            guard let byte = UInt8(raw[index..<next], radix: 16) else { return "" }
            bytes.append(byte)
            index = next
        }
        let digest = SHA256.hash(data: Data(bytes))
        return digest.prefix(6).map { String(format: "%02X", $0) }.joined()
    }
}

/// 自研版的配对显示状态机，对应 `IngeekPairingState`。
///
/// 规则与官方一致：
/// - 按 VIN 隔离，换车必须重新 `begin`；
/// - 只接受当前 VIN 的六位 ASCII 数字，**保留前导零**；
/// - 重复码、其他车辆、空值、未知格式一律不更新显示；
/// - `paired` 清码但仍等会话结果，`connected` 才进入完成态；
/// - `failed` 清码并终止本次显示，迟到的码不能把已经结束的显示复活；
/// - `clear` 只用于离页/切车，不代表 SDK 已断开。
struct SelfPairingState {
    enum Phase: String {
        case idle          // 还没 begin
        case awaitingCode  // 已绑定 VIN，等车端给码
        case codeReady     // 已拿到码，等人填/等配对结果
        case paired        // 配对通过，等会话
        case connected     // 会话已建立
        case failed        // 本轮失败，显示结束
        case disconnected  // 连接后断开
    }

    private(set) var vin = ""
    private(set) var phase: Phase = .idle
    private(set) var code: String?
    private(set) var updatedAt = Date()

    private var ended = false

    var isShowingCode: Bool { phase == .codeReady }

    mutating func begin(vin: String) {
        guard !vin.isEmpty else { return }
        self.vin = vin
        phase = .awaitingCode
        code = nil
        ended = false
        updatedAt = Date()
    }

    /// 返回是否真的更新了显示，便于调用方决定要不要刷新 UI。
    @discardableResult
    mutating func receive(code raw: String, vin: String) -> Bool {
        guard !ended, !vin.isEmpty, vin == self.vin else { return false }
        guard raw.count == 6, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        if code == raw { return false }           // 重复码不动显示
        code = raw                                 // 字符串保留前导零
        phase = .codeReady
        updatedAt = Date()
        return true
    }

    @discardableResult
    mutating func paired(vin: String) -> Bool {
        guard vin == self.vin, !vin.isEmpty else { return false }
        code = nil
        phase = .paired
        ended = false
        updatedAt = Date()
        return true
    }

    @discardableResult
    mutating func connected(vin: String) -> Bool {
        guard vin == self.vin, !vin.isEmpty, !ended else { return false }
        code = nil
        phase = .connected
        updatedAt = Date()
        return true
    }

    @discardableResult
    mutating func failed(vin: String) -> Bool {
        guard vin == self.vin, !vin.isEmpty else { return false }
        code = nil
        phase = .failed
        ended = true
        updatedAt = Date()
        return true
    }

    @discardableResult
    mutating func disconnected(vin: String) -> Bool {
        guard vin == self.vin, !vin.isEmpty else { return false }
        code = nil
        phase = .disconnected
        ended = true
        updatedAt = Date()
        return true
    }

    mutating func clear() {
        vin = ""
        phase = .idle
        code = nil
        ended = false
        updatedAt = Date()
    }
}
