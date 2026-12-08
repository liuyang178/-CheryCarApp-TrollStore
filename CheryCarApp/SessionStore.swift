//
//  SessionStore.swift
//  CheryCarApp
//
//  会话与命令票据的本地持久化。
//
//  设计要点：
//  - 只保存 SDK `exportSession()` 返回的已脱敏会话；密码、验证码从不写入。
//  - 首选 iOS 钥匙串：kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly，
//    不参与 iCloud 钥匙串同步、不随备份迁移到其他设备。
//  - 钥匙串不可用时自动降级到 App 私有容器内的文件（0600 权限）。
//    TrollStore / ldid 伪签名的 App 常常缺少 application-identifier 等
//    entitlement，钥匙串会返回 errSecMissingEntitlement(-34018)。
//    如果不降级，upsertTicket 抛错会直接阻止所有车控发送 —— 等于车控全废。
//  - 命令票据在控制请求发出前落盘（配合 CheryClient 的 beforeSubmit 回调），
//    因此 App 被杀、断网、结果不确定时仍可用原 seq 查询回执，而不是盲目重发。
//

import Foundation
import Security
import CheryVehicleSDK

enum KeychainFailure: Error, CustomStringConvertible {
    case status(OSStatus)
    case file(String)

    var description: String {
        switch self {
        case .status(let code):
            let reason = SecCopyErrorMessageString(code, nil) as String? ?? "未知原因"
            return "钥匙串操作失败（\(code)）：\(reason)"
        case .file(let message):
            return "本地存储失败：\(message)"
        }
    }
}

struct SessionStore {

    // 换成你自己的标识，避免与其他 App 冲突
    static let service = "local.chery.carapp.session"

    private static let sessionAccount = "session"
    private static let ticketsAccount = "pending-tickets"

    /// 钥匙串一旦确认不可用就固定走文件，避免每次调用都白试一次。
    private static var keychainUnavailable = false

    // MARK: - 会话

    static func saveSession(_ session: Session) throws {
        try write(try JSONEncoder().encode(session), account: sessionAccount)
    }

    static func loadSession() throws -> Session? {
        guard let data = try read(account: sessionAccount) else { return nil }
        do {
            return try JSONDecoder().decode(Session.self, from: data)
        } catch {
            // 结构不兼容（例如 SDK 升级后字段变化）时丢弃旧值，让用户重新登录
            try? remove(account: sessionAccount)
            return nil
        }
    }

    static func clearSession() {
        try? remove(account: sessionAccount)
    }

    // MARK: - 待确认的命令票据

    static func loadTickets() -> [CommandTicket] {
        guard let data = try? read(account: ticketsAccount),
              let list = try? JSONDecoder().decode([CommandTicket].self, from: data)
        else { return [] }
        return list
    }

    /// 写入或更新一张票据；同一 vin + seq + action 只保留一条。
    static func upsertTicket(_ ticket: CommandTicket) throws {
        var list = loadTickets()
        list.removeAll { $0 == ticket }
        list.append(ticket)
        // 只保留最近 20 条，避免无限增长
        if list.count > 20 { list.removeFirst(list.count - 20) }
        try write(try JSONEncoder().encode(list), account: ticketsAccount)
    }

    static func removeTicket(_ ticket: CommandTicket) {
        var list = loadTickets()
        let before = list.count
        list.removeAll { $0 == ticket }
        guard list.count != before else { return }
        try? write(try JSONEncoder().encode(list), account: ticketsAccount)
    }

    static func clearTickets() {
        try? remove(account: ticketsAccount)
    }

    // MARK: - 统一读写（钥匙串优先，失败降级文件）

    /// 缺少 entitlement 时钥匙串返回的几种典型状态码。
    private static func isKeychainUnusable(_ status: OSStatus) -> Bool {
        status == errSecMissingEntitlement
            || status == errSecNotAvailable
            || status == errSecAuthFailed
    }

    private static func write(_ data: Data, account: String) throws {
        if !keychainUnavailable {
            let status = writeKeychain(data, account: account)
            if status == errSecSuccess { return }
            if isKeychainUnusable(status) {
                keychainUnavailable = true
            } else {
                throw KeychainFailure.status(status)
            }
        }
        try writeFile(data, account: account)
    }

    private static func read(account: String) throws -> Data? {
        if !keychainUnavailable {
            let (status, data) = readKeychain(account: account)
            if status == errSecSuccess { return data }
            if status == errSecItemNotFound { return nil }
            if isKeychainUnusable(status) {
                keychainUnavailable = true
            } else {
                throw KeychainFailure.status(status)
            }
        }
        return try readFile(account: account)
    }

    private static func remove(account: String) throws {
        if !keychainUnavailable {
            let status = SecItemDelete(baseQuery(account) as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound { return }
            if isKeychainUnusable(status) {
                keychainUnavailable = true
            } else {
                throw KeychainFailure.status(status)
            }
        }
        try? removeFile(account: account)
    }

    // MARK: - 钥匙串底层

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func writeKeychain(_ data: Data, account: String) -> OSStatus {
        let query = baseQuery(account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return errSecSuccess }
        guard updateStatus == errSecItemNotFound else { return updateStatus }

        var insert = query
        for (key, value) in attributes { insert[key] = value }
        return SecItemAdd(insert as CFDictionary, nil)
    }

    private static func readKeychain(account: String) -> (OSStatus, Data?) {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            return (status, data)
        }
        return (status, nil)
    }

    // MARK: - 文件降级（App 私有容器，0600）

    private static func fileURL(_ account: String) throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("CheryCarApp", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir.appendingPathComponent("\(account).json")
    }

    private static func writeFile(_ data: Data, account: String) throws {
        let url = try fileURL(account)
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw KeychainFailure.file(error.localizedDescription)
        }
        // 数据落盘后立刻收紧权限
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    private static func readFile(account: String) throws -> Data? {
        let url = try fileURL(account)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw KeychainFailure.file(error.localizedDescription)
        }
    }

    private static func removeFile(account: String) throws {
        let url = try fileURL(account)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
