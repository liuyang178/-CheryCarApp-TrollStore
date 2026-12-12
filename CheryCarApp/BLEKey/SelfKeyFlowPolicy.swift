//  本文件源自开源项目「智联车控」zhilian-car-control（MIT 许可证，
//  Copyright (c) 2026 q10283245 and contributors）：
//  https://github.com/q10283245/zhilian-car-control
//  仅做与本 App 登录态的对接适配，协议逻辑保持原样。
//
import Foundation

/// Pure policies shared by the BLE paths; they do not scan, connect or write.
enum SelfKeyFlowPolicy {
    static func advertisedName(local: String?, cached: String?) -> String {
        let local = local?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (local.isEmpty ? (cached ?? "") : local).uppercased()
    }

    static func acceptsAdvertisement(name: String, expectedName: String,
                                     identifier: UUID, selectedIdentifier: UUID?) -> Bool {
        guard name.hasPrefix("CHR") else { return false }
        if !expectedName.isEmpty, name != expectedName { return false }
        if let selectedIdentifier, selectedIdentifier != identifier { return false }
        return true
    }

    static func visibleCode(channelCode: String?, channelActive: Bool,
                            attemptCode: String?, attemptActive: Bool) -> String? {
        if channelActive { return channelCode }
        return attemptActive ? attemptCode : nil
    }

    enum PairingStatus: Equatable { case reset, failed, requestsCode, paired, unknown }

    /// A whole one-byte status, never arbitrary contents of a data frame.
    static func pairingStatus(_ data: Data) -> PairingStatus {
        guard data.count == 1, let byte = data.first else { return .unknown }
        if byte == 0x81 { return .paired }
        if byte == 0x40 { return .requestsCode }
        switch byte & 0xf0 {
        case 0x10: return .reset
        case 0x20: return .failed
        default: return .unknown
        }
    }

    /// A short initial silence cannot decide pairing failure. Once the car has
    /// acknowledged pairing or authenticated a status frame, do not keep asking
    /// the user to add or reset a key for this connection.
    static func shouldObservePairing(pairedStatusReceived: Bool, verifiedFrameCount: Int) -> Bool {
        !pairedStatusReceived && verifiedFrameCount == 0
    }
}

/// CoreBluetooth does not provide a per-write identifier in its callback. Keep one
/// outstanding with-response write, and retire the connection after a timeout so
/// a late callback cannot acknowledge a later write.
struct SelfKeyWriteReceiptTracker {
    enum Kind: Equatable { case frame, pairing }
    struct Ticket: Equatable {
        let id = UUID()
        let kind: Kind
    }

    private(set) var active: Ticket?
    private(set) var blocked = false

    mutating func begin(_ kind: Kind) -> Ticket? {
        guard !blocked, active == nil else { return nil }
        let ticket = Ticket(kind: kind)
        active = ticket
        return ticket
    }

    mutating func receive() -> Ticket? {
        guard !blocked else { return nil }
        let result = active
        active = nil
        return result
    }

    @discardableResult
    mutating func expire(_ ticket: Ticket) -> Bool {
        guard active == ticket else { return false }
        active = nil
        blocked = true
        return true
    }

    /// Only after disconnect / before a fresh connection, never to retry an
    /// unresolved write on the same connection.
    mutating func reset() { active = nil; blocked = false }
}
