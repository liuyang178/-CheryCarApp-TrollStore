//
//  WidgetSnapshot.swift
//  CheryCarApp / CheryCarWidget 共用
//
//  主 App 把最近一次车况写成一份快照，小组件只读这份快照。
//  小组件不直接联网：它拿不到主 App 钥匙串里的登录会话，
//  所以车控一律通过 Link 跳回主 App 二次确认，不在小组件里直接发指令。
//
//  两个 target 都会编译本文件，因此只依赖 Foundation。
//

import Foundation

/// SF Symbol 候选名按优先级回退。
///
/// iOS 17 才引入的符号（例如 `car.side.rear.*`）在 iOS 15/16 上
/// `UIImage(systemName:)` 会返回 nil，SwiftUI 的 `Image(systemName:)` 就渲染成空白 ——
/// 表现是圆钮里什么都没有。这里在运行时逐个探测，取第一个当前系统真正可用的名字。
///
/// 只依赖 Foundation：探测闭包由调用方传入（主 App 与小组件各自用 UIImage 判断）。
enum SymbolFallback {
    /// 返回第一个可用符号名；全部不可用时返回数组最后一个（保底）。
    static func pick(_ candidates: [String], isAvailable: (String) -> Bool) -> String {
        candidates.first(where: isAvailable) ?? candidates[candidates.count - 1]
    }

    /// 尾门图标候选：iOS 17 的 `car.side.rear.*` 优先，
    /// 回退到 iOS 14 就有的 `car.rear.*`，最后兜底 `car.fill`。
    static func tailgate(open: Bool, isAvailable: (String) -> Bool) -> String {
        pick(
            open
                ? ["car.side.rear.open.fill", "car.rear.waves.up.fill", "car.fill"]
                : ["car.side.rear.fill", "car.rear.fill", "car.fill"],
            isAvailable: isAvailable
        )
    }

    /// 寻车闪灯图标候选：`light.beacon.max.fill` 是 iOS 16 引入，
    /// iOS 15 设备上会空白，回退到 iOS 13 的 `lightbulb.fill`。
    static func beacon(isAvailable: (String) -> Bool) -> String {
        pick(["light.beacon.max.fill", "lightbulb.fill"], isAvailable: isAvailable)
    }

    /// 座椅加热图标候选。
    /// 车机符号里没有专门的「座椅加热」，用火焰表达；
    /// `flame.fill` 自 iOS 13 起可用，这里保留两个候选以防个别系统缺失。
    static func seatHeating(isAvailable: (String) -> Bool) -> String {
        pick(["flame.fill", "thermometer.sun.fill"], isAvailable: isAvailable)
    }

    /// 座椅通风图标候选。`wind` 自 iOS 13 起可用。
    static func seatVentilation(isAvailable: (String) -> Bool) -> String {
        pick(["wind", "fan.fill", "tornado"], isAvailable: isAvailable)
    }
}

/// 主 App 与小组件共享的车况快照。
struct WidgetSnapshot: Codable, Equatable {
    /// 是否已登录。未登录时小组件只显示「请打开 App 登录」。
    var loggedIn: Bool
    /// 显示用的车辆名（用户自定义昵称优先）。
    var vehicleName: String
    /// 综合续航数值文本，例如 "737"；无数据时为空串。
    var rangeValue: String
    /// 综合续航单位，例如 "km"。
    var rangeUnit: String
    /// 门锁文案，例如「已锁车」。
    var doorText: String
    /// 车窗文案，例如「车窗已关」或「车窗未知」。
    var windowText: String
    /// 能源文案，例如 "81%"。
    var energyText: String
    /// 能源图标 SF Symbol 名。
    var energyIcon: String
    /// 平均油耗文本（原始字段 averageFuel，单位未承诺）；无数据时为空串。
    var fuelText: String
    /// 车辆上报时间（云端快照时间）。
    var reportTime: String
    /// 主 App 写入快照的本机时间，用于小组件显示「N 分钟前」。
    var updatedAt: Date
    /// 是否有可用坐标。
    var hasCoordinate: Bool
    var latitude: Double?
    var longitude: Double?
    /// 主题名（冰蓝 / 石墨 / 白色），小组件据此取强调色。
    var themeName: String
    /// 强调色 RGB，0–1。
    var accentRGB: [Double]
    /// 是否存在用户自定义车辆照片（存在则小组件从 App Group 读图）。
    var hasCustomPhoto: Bool
    /// 内置豪车车模（保时捷 911 / 兰博基尼 / 法拉利等 10 款）；旧快照没有此字段，故为可选。
    var carModel: String?
    /// 内置车图车色名，例如「星空蓝」；旧快照没有此字段，故为可选。
    var carColorName: String?
    /// 内置车图车色 RGB，0–1；旧快照没有此字段，故为可选。
    var carColorRGB: [Double]?
    /// 车模朝向：true = 车头朝左（180°），false / nil = 车头朝右（0°）。
    var carFlipped: Bool?
    /// 车模缩放，0.8–1.3；旧快照没有此字段，故为可选。
    var carScale: Double?
    /// 自定义车牌号，显示在车头前方；旧快照没有此字段，故为可选。
    var carPlate: String?

    /// 未登录 / 无数据时的占位快照。
    static let placeholder = WidgetSnapshot(
        loggedIn: false,
        vehicleName: "奇瑞车控",
        rangeValue: "",
        rangeUnit: "km",
        doorText: "请打开 App",
        windowText: "",
        energyText: "",
        energyIcon: "fuelpump.fill",
        fuelText: "",
        reportTime: "",
        updatedAt: Date(),
        hasCoordinate: false,
        latitude: nil,
        longitude: nil,
        themeName: "冰蓝",
        accentRGB: [0.325, 0.839, 0.608],
        hasCustomPhoto: false,
        carModel: "保时捷 911",
        carColorName: "星空蓝",
        carColorRGB: [0.10, 0.25, 0.62],
        carFlipped: false,
        carScale: 1.0,
        carPlate: nil
    )

    /// 小组件画廊 / 预览用的示例快照（带真实版式数据）。
    /// 注意：这不是占位快照，绝不能写进 App Group 当真实数据用；
    /// 未登录时写入的仍然是上面的 placeholder。
    static let preview = WidgetSnapshot(
        loggedIn: true,
        vehicleName: "奇瑞车控",
        rangeValue: "737",
        rangeUnit: "km",
        doorText: "已锁车",
        windowText: "车窗已关",
        energyText: "81%",
        energyIcon: "bolt.fill",
        fuelText: "",
        reportTime: "",
        updatedAt: Date(),
        hasCoordinate: false,
        latitude: nil,
        longitude: nil,
        themeName: "冰蓝",
        accentRGB: [0.325, 0.839, 0.608],
        hasCustomPhoto: false,
        carModel: "保时捷 911",
        carColorName: "星空蓝",
        carColorRGB: [0.10, 0.25, 0.62],
        carFlipped: false,
        carScale: 1.0,
        carPlate: nil
    )
}

/// 小组件点击后跳回主 App 的动作。
/// 主 App 在 `onOpenURL` 里解析，切到车辆页并弹出二次确认。
enum WidgetAction: String, Codable {
    case refresh
    case lock
    case unlock
    case air
    case tailgate
    case location

    /// 自定义 URL scheme：cherycar://action?type=lock
    static func url(for action: WidgetAction) -> URL {
        URL(string: "cherycar://action?type=\(action.rawValue)")!
    }
}

/// App Group 读写封装。
///
/// App Group 在 TrollStore 伪签名下通常可用，但不同系统版本存在差异，
/// 所以每个读写方法都做了空值降级：拿不到容器时小组件会显示占位文案，
/// 不会崩溃。
enum WidgetShared {
    static let appGroup = "group.local.chery.carapp"
    private static let snapshotKey = "widget.snapshot"
    private static let photoName = "widget-vehicle.png"

    static var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroup)
    }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    /// 车辆照片在 App Group 里的路径。
    static var photoURL: URL? {
        containerURL?.appendingPathComponent(photoName)
    }

    static func save(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
    }

    static func load() -> WidgetSnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        else { return nil }
        return snapshot
    }

    /// 清除快照（退出登录时调用）。
    /// 注意：车辆照片属于用户资产，不在这里删除 —— 退出登录只清车况快照。
    static func clear() {
        defaults?.removeObject(forKey: snapshotKey)
    }

    /// 把用户自定义车辆照片同步一份到 App Group，供小组件读取。
    static func savePhoto(_ data: Data?) {
        guard let photoURL else { return }
        if let data {
            try? data.write(to: photoURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: photoURL)
        }
    }

    static func loadPhotoData() -> Data? {
        guard let photoURL, let data = try? Data(contentsOf: photoURL) else { return nil }
        return data
    }
}
