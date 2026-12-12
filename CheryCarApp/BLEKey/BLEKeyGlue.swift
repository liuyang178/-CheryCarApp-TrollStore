//
//  BLEKeyGlue.swift
//  CheryCarApp
//
//  蓝牙钥匙子系统（源自智联车控，MIT）与本 App 的对接层：
//  - BLESessionBridge：把 App 现有登录态喂给领钥匙流程，不重复登录；
//  - IngeekVendorBridge 空实现：本 App 不含原厂厂商库，只走自研协议路径；
//  - VehicleShortcutError：上游本地配置校验用的错误类型。
//

import Foundation
import CheryVehicleSDK

struct VehicleShortcutError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// 领钥匙流程读取登录态的入口。AppState 启动时注入 provider，
/// 返回当前云端会话（含 phone / sdk_token / dtspUserId）。
enum BLESessionBridge {
    static var provider: (() async -> Session?)?

    static func load() async -> Session? {
        await provider?()
    }
}

/// 原厂桥接空实现：仓库不含 IngeekDK 等厂商二进制，本 App 只用自研
/// CoreBluetooth 路径。frameworkLoaded 恒为 false，自研通道不会去抢链路。
enum IngeekVendorBridge {
    static let shared = IngeekVendorBridge()
    static var frameworkLoaded: Bool { false }
    static func traceTail(_ maxBytes: Int) -> String { "" }
    static func appendTrace(_ line: String) {}
    func takeOverLink() {}
    func stopAutoConnect() {}
    func releaseLink() {}
}
