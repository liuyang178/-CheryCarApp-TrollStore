//
//  AppState.swift
//  CheryCarApp
//
//  全局状态与业务逻辑。
//
//  重要约束（来自 SDK 的设计约定）：
//  1. CheryClient 是 actor，并发顶层操作会抛 .busy —— 这里用 busy 标志串行化所有调用。
//  2. 车控绝不自动重试。遇到 .uncertain / .timeout 时保留票据，让用户手动查回执。
//  3. 构造、登录、查询都不会控车；只有用户点击并二次确认后才发控制请求。
//

import Foundation
import SwiftUI
import WidgetKit
import CheryVehicleSDK
import UIKit

@MainActor
final class AppState: ObservableObject {

    enum Phase: Equatable {
        case loading
        case loggedOut
        case loggedIn
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.themeKey)
        theme = Theme(rawValue: saved ?? "") ?? .iceBlue
        vehiclePhotoName = UserDefaults.standard.string(forKey: Self.photoKey)
        carModelRaw = UserDefaults.standard.string(forKey: Self.carModelKey) ?? CarModelStyle.porsche.rawValue
        carColorName = UserDefaults.standard.string(forKey: Self.carColorKey) ?? CarPalette.all[3].name
        carFlipped = UserDefaults.standard.bool(forKey: Self.carFlippedKey)
        carPlate = UserDefaults.standard.string(forKey: Self.carPlateKey) ?? ""
        let savedScale = UserDefaults.standard.double(forKey: Self.carScaleKey)
        carScale = savedScale == 0 ? 1.0 : min(1.3, max(0.8, savedScale))
        // 旧版本把车辆照片存成 JPEG，透明区域会被压成白色（也就是首页那块白底）。
        // 升级后直接作废旧图，回到内置的透明车图；用户可重新选一张。
        if vehiclePhotoName == Self.legacyPhotoName {
            Self.removeLegacyPhoto()
            vehiclePhotoName = nil
            UserDefaults.standard.removeObject(forKey: Self.photoKey)
        }
        // 初始化赋值不会触发 didSet，这里手动载入一次自定义车辆名。
        loadVehicleNickname()
    }

    /// 删除旧版 JPEG 车辆照片文件。
    private static func removeLegacyPhoto() {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent(legacyPhotoName))
    }

    // MARK: - 发布状态

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var vehicles: [JSON] = []
    @Published var selectedVIN: String = "" {
        didSet {
            loadVehicleNickname()
            // 换车后上一台车的门锁记录和行程都不能带过来。
            if oldValue != selectedVIN {
                lockOverride = nil
                lastTrip = nil
                lastTripDetail = nil
                tripError = nil
            }
        }
    }

    @Published private(set) var state: JSON?
    @Published private(set) var pendingTickets: [CommandTicket] = []

    @Published private(set) var busy = false
    @Published private(set) var busyText = ""

    @Published var notice: String?
    @Published var showSlider = false

    /// 当前底部 Tab。
    enum Tab: Int, CaseIterable {
        case home, vehicle, profile
    }
    @Published var tab: Tab = .home

    /// 四轮胎压（由 SDK 的 VehicleHealth 统一解析，含胎温与告警）。
    @Published private(set) var tyres: [TyreReading] = []
    /// 最近一次行程摘要（lastTime，DTSP 专属，其他平台为空）。
    @Published private(set) var lastTrip: JSON?
    /// 最近一次行程详情（lastTimeDetailed，含起止时间与轨迹点）。
    @Published private(set) var lastTripDetail: JSON?
    /// 行程读取失败的原因；nil 表示尚未读取或读取成功。
    @Published private(set) var tripError: String?

    /// 本次会话内最近一次成功下发的门锁指令。
    ///
    /// 云端车况快照不会因为刚下发的指令而立即更新（车辆上报有延迟），
    /// 所以不能只靠快照里的 doorLock 决定按钮该发锁车还是解锁 ——
    /// 否则解锁成功后快照仍是「已锁」，再点一次还是解锁，永远锁不回来。
    struct LockOverride {
        let locked: Bool
        let at: Date

        /// 是否比当前云端快照更新。
        /// 快照时间解析不出来时保守处理：只在下发后 5 分钟内算数，
        /// 避免一条陈旧记录长期覆盖真实状态。
        func isNewerThan(_ snapshotDate: Date?) -> Bool {
            guard let snapshotDate else {
                return Date().timeIntervalSince(at) < 300
            }
            return at > snapshotDate
        }
    }
    @Published private(set) var lockOverride: LockOverride?

    private(set) var sliderSession: SliderSession?
    private var client: CheryClient?

    // MARK: - 胎压

    struct TyreReading: Identifiable {
        let id: String
        let label: String
        /// 统一换算后的 kPa 压力；缺失为 nil（不显示 0）。
        let pressureKPa: Double?
        let temperatureC: Double?
        /// SDK 归一化后的告警状态：normal / warning / unknown
        let status: String

        /// 展示用压力值。bar 是车机常用单位，1 bar = 100 kPa。
        var pressureText: String {
            guard let pressureKPa else { return "—" }
            let bar = pressureKPa / 100
            return String(format: "%.2f", bar)
        }

        var temperatureText: String {
            guard let temperatureC else { return "—" }
            return String(format: "%.0f", temperatureC)
        }

        var isWarning: Bool { status == "warning" }
    }

    /// 胎压摘要，例如「2.35–2.38 bar」；无有效数据时返回 nil。
    var tyreSummary: String? {
        let values = tyres.compactMap(\.pressureKPa)
        guard let min = values.min(), let max = values.max() else { return nil }
        let low = String(format: "%.2f", min / 100)
        let high = String(format: "%.2f", max / 100)
        return low == high ? "\(low) bar" : "\(low)–\(high) bar"
    }

    /// 已上报胎压的轮数。
    var tyreReportedCount: Int {
        tyres.filter { $0.pressureKPa != nil }.count
    }

    /// 车况快照时间相对现在的小时数（用于「更新于 N 小时前」）。
    var snapshotHoursAgo: Int? {
        guard let minutes = snapshotMinutesAgo else { return nil }
        return minutes / 60
    }

    var selectedVehicle: JSON? {
        vehicles.first { $0["vin"].text == selectedVIN }
    }

    var platformName: String {
        switch selectedVehicle?["platform"].text {
        case "0": return "NTSP"
        case "1": return "DTSP"
        case "2": return "STSP"
        default: return "未知"
        }
    }

    /// 车型名，缺省时回退到「我的车」。
    /// 服务端返回的 vehicleName 可能带换行或内部代号，这里压成单行。
    var vehicleName: String {
        let name = (selectedVehicle?["vehicleName"].text ?? "")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "我的车" : name
    }

    /// 首页 / 车辆页显示的车辆名：用户自定义昵称优先，否则用服务端名称。
    var displayVehicleName: String {
        if let nickname = vehicleNickname, !nickname.isEmpty { return nickname }
        return vehicleName
    }

    /// 读取当前 VIN 的自定义车辆名。
    private func loadVehicleNickname() {
        guard !selectedVIN.isEmpty else {
            vehicleNickname = nil
            return
        }
        vehicleNickname = UserDefaults.standard.string(forKey: Self.nicknameKey(selectedVIN))
    }

    /// 设置当前 VIN 的自定义车辆名；传 nil 或空串表示恢复服务端名称。
    func setVehicleNickname(_ value: String?) {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedVIN.isEmpty else {
            notice = "请先选择车辆"
            return
        }
        if trimmed.isEmpty {
            vehicleNickname = nil
            UserDefaults.standard.removeObject(forKey: Self.nicknameKey(selectedVIN))
        } else {
            vehicleNickname = trimmed
            UserDefaults.standard.set(trimmed, forKey: Self.nicknameKey(selectedVIN))
        }
        publishWidgetSnapshot()
    }

    /// VIN 尾号，用于界面展示（不展示完整 VIN）。
    var vinTail: String {
        let vin = selectedVIN.isEmpty ? (selectedVehicle?["vin"].text ?? "") : selectedVIN
        return vin.isEmpty ? "—" : String(vin.suffix(4))
    }

    /// 能源类型：按是否存在动力电池字段判断，纯油车显示「燃油」。
    var energyKind: String {
        guard let state else { return "—" }
        let energy = state.energy
        if energy.batteryPercent != nil || energy.electricRange != nil { return "新能源" }
        return "燃油"
    }

    // MARK: - 偏好设置（跨启动保留）

    /// 主题皮肤。
    enum Theme: String, CaseIterable {
        case iceBlue = "冰蓝"
        case graphite = "石墨"
        case white = "白色"

        var accent: Color {
            switch self {
            case .iceBlue: return Color(red: 0.325, green: 0.839, blue: 0.608)
            case .graphite: return Color(red: 0.478, green: 0.647, blue: 0.973)
            // 白色主题是浅色底，原来的亮绿对比度不够，换成更深的绿。
            case .white: return Color(red: 0.055, green: 0.600, blue: 0.420)
            }
        }

        /// 主题对应的系统外观：白色主题用浅色外观，其余用深色外观。
        /// 背景/卡片/文字色都是外观感知颜色（见 Components.swift），切外观即可整体变白。
        var colorScheme: ColorScheme {
            self == .white ? .light : .dark
        }

        /// 强调色的 RGB 分量（0–1），供小组件快照使用（小组件不持有 AppState）。
        var accentComponents: [Double] {
            switch self {
            case .iceBlue: return [0.325, 0.839, 0.608]
            case .graphite: return [0.478, 0.647, 0.973]
            case .white: return [0.055, 0.600, 0.420]
            }
        }
    }

    @Published var theme: Theme {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: Self.themeKey)
            publishWidgetSnapshot()
        }
    }

    /// 用户自定义车辆照片的文件名（存在 App 私有容器内），nil 表示用内置车图。
    @Published private(set) var vehiclePhotoName: String?

    /// 用户自定义车辆名（按 VIN 保存），nil 表示用服务端返回的名称。
    @Published private(set) var vehicleNickname: String?

    /// 内置豪车车模（保时捷 911 / 兰博基尼 / 法拉利等 10 款），在「我的 → 车模与车色」里改。
    @Published var carModelRaw: String {
        didSet {
            UserDefaults.standard.set(carModelRaw, forKey: Self.carModelKey)
            publishWidgetSnapshot()
        }
    }

    /// 内置车图车色名，在「我的 → 车模与车色」里改。
    @Published var carColorName: String {
        didSet {
            UserDefaults.standard.set(carColorName, forKey: Self.carColorKey)
            publishWidgetSnapshot()
        }
    }

    /// 当前车色选项（名字对不上时回退星空蓝）。
    var carColor: CarColorOption { CarPalette.option(named: carColorName) }

    /// 车模朝向：false = 0° 车头朝右，true = 180° 车头朝左。
    @Published var carFlipped: Bool {
        didSet {
            UserDefaults.standard.set(carFlipped, forKey: Self.carFlippedKey)
            publishWidgetSnapshot()
        }
    }

    /// 车模缩放 0.8–1.3，在「我的 → 车模与车色 → 朝向与缩放」里调。
    @Published var carScale: Double {
        didSet {
            UserDefaults.standard.set(carScale, forKey: Self.carScaleKey)
            publishWidgetSnapshot()
        }
    }

    /// 自定义车牌号，显示在车头前方；空串不显示。
    @Published var carPlate: String {
        didSet {
            UserDefaults.standard.set(carPlate, forKey: Self.carPlateKey)
            publishWidgetSnapshot()
        }
    }

    /// 四轮胎压卡片是否展开。
    @Published var tyresExpanded = true

    private static let themeKey = "app.theme"
    private static let photoKey = "app.vehiclePhoto"
    private static let carModelKey = "app.carModel"
    private static let carColorKey = "app.carColor"
    private static let carFlippedKey = "app.carFlipped"
    private static let carScaleKey = "app.carScale"
    private static let carPlateKey = "app.carPlate"
    private static let legacyPhotoName = "vehicle-photo.jpg"

    private static func nicknameKey(_ vin: String) -> String { "app.vehicleNickname.\(vin)" }

    /// 内置的透明底车辆图（Assets.xcassets → VehicleArt）。
    /// 透明 PNG 在任何主题下都只显示车身，不会出现白底或白边。
    var vehicleArt: UIImage? {
        UIImage(named: "VehicleArt")
    }

    /// 车辆照片的本地文件 URL（PNG，保留透明通道）。
    private var photoURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("vehicle-photo.png")
    }

    var vehiclePhoto: UIImage? {
        guard vehiclePhotoName != nil,
              let data = try? Data(contentsOf: photoURL),
              let image = UIImage(data: data)
        else { return nil }
        return image
    }

    /// 首页/车辆页实际展示的车辆图：自定义照片优先，否则用内置透明车图。
    var vehicleDisplayImage: UIImage? {
        vehiclePhoto ?? vehicleArt
    }

    /// 保存用户选择的车辆照片。
    /// 必须存 PNG：JPEG 不支持 alpha，透明底会被压成白色。
    func setVehiclePhoto(_ image: UIImage?) {
        guard let image else {
            try? FileManager.default.removeItem(at: photoURL)
            vehiclePhotoName = nil
            UserDefaults.standard.removeObject(forKey: Self.photoKey)
            WidgetShared.savePhoto(nil)
            publishWidgetSnapshot()
            return
        }
        let resized = image.resized(maxSide: 1400)
        guard let data = resized.pngData() else {
            notice = "照片处理失败"
            return
        }
        do {
            try data.write(to: photoURL, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = photoURL
            try? url.setResourceValues(values)
            vehiclePhotoName = "vehicle-photo.png"
            UserDefaults.standard.set(vehiclePhotoName, forKey: Self.photoKey)
            WidgetShared.savePhoto(data)
            publishWidgetSnapshot()
        } catch {
            notice = "保存照片失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 三栏续航

    struct RangeMetric: Identifiable {
        let id: String
        let label: String
        let value: String
        let unit: String
        /// 0–1 的进度；nil 表示不显示进度条。
        let progress: Double?
        let icon: String
    }

    /// 首页三栏：综合续航 / 纯电续航 / 燃油续航。
    /// 只展示车况里真实存在的指标，不把油量百分比伪装成续航。
    var rangeMetrics: [RangeMetric] {
        var items: [RangeMetric] = []

        if let total = number("mileageSurplus") {
            items.append(RangeMetric(
                id: "total", label: "综合续航", value: format(total), unit: "km",
                progress: nil, icon: "gauge"))
        }

        if let state {
            let energy = state.energy
            if let electric = energy.electricRange {
                items.append(RangeMetric(
                    id: "ev", label: "纯电续航", value: format(electric), unit: "km",
                    progress: energy.batteryPercent.map { $0 / 100 }, icon: "bolt.fill"))
            }
        }

        if let oil = number("oilSurplus") {
            items.append(RangeMetric(
                id: "fuel", label: "燃油续航", value: format(oil), unit: "%",
                progress: min(max(oil / 100, 0), 1), icon: "fuelpump.fill"))
        }

        return items
    }

    /// 累计里程展示值。
    var metricOdometer: String {
        guard let value = number("odometer") else { return "—" }
        return format(value)
    }

    // MARK: - 油耗

    /// 平均油耗原始值。
    ///
    /// SDK 文档明确：`averageFuel` 是原始车况透传字段，
    /// **单位未在协议中承诺**（不统一承诺为 L/100km），所以界面只展示数值和原字段名，
    /// 不替它套单位。缺失保持缺失，不当成 0，也不按累计里程反推。
    var averageFuel: Double? {
        number("averageFuel")
    }

    /// 平均油耗展示文本；无数据时为 nil（界面不显示这一行）。
    var averageFuelText: String? {
        guard let value = averageFuel else { return nil }
        return String(format: "%.1f", value)
    }

    // MARK: - 车况派生值

    /// 门锁：奇瑞通用摘要 0=已锁，1=已解锁（STSP 已由 SDK 转换）
    ///
    /// 云端快照有上报延迟。刚下发的锁车/解锁指令不会立刻反映到快照里，
    /// 所以这里优先用「本次会话内最近一次成功下发的门锁指令」——
    /// 只要它比快照上报时间新，就以它为准；否则用快照。
    /// 不这样做的话，解锁成功后快照仍是「已锁」，按钮会一直只发解锁指令。
    var doorLocked: Bool? {
        if let override = lockOverride, override.isNewerThan(snapshotDate) {
            return override.locked
        }
        switch text("doorLock") {
        case "0": return true
        case "1": return false
        default: return nil
        }
    }

    /// 门锁状态是否来自本地下发记录（而非云端快照）。
    var doorLockedIsLocal: Bool {
        guard let override = lockOverride else { return false }
        return override.isNewerThan(snapshotDate)
    }

    /// 云端快照里的门锁原码（不含本地下发覆盖），用于对照。
    var snapshotDoorLocked: Bool? {
        switch text("doorLock") {
        case "0": return true
        case "1": return false
        default: return nil
        }
    }

    /// 发动机：0=关，1=开
    var engineRunning: Bool? {
        switch text("engineState") {
        case "0": return false
        case "1": return true
        default: return nil
        }
    }

    /// 空调：注意奇瑞通用摘要的 0=开、1=关，与其他协议相反
    var airOn: Bool? {
        switch text("airState") {
        case "0": return true
        case "1": return false
        default: return nil
        }
    }

    /// 空调设定温度。车况快照里通常没有这个字段，
    /// 所以只在本次会话内记住用户上次下发的温度。
    @Published var airTemperature: Int = 24

    /// 整车车窗汇总。车况里的 windowStatus 是协议相关原码，
    /// SDK 明确要求按平台/车型核实，禁止用控制请求值反推，所以这里只做「有值/未知」的区分。
    var windowKnown: Bool { raw("windowStatus") != nil }

    struct WindowItem: Identifiable {
        let id: String
        let label: String
        let rawValue: String
    }

    /// 四窗状态。
    /// 原始值直接展示为「原码 x」：SDK 文档明确写明这些字段是协议相关原码，
    /// 不是统一枚举，缺失与哨兵值都算未知，且禁止用控制请求值反推状态。
    /// 在没有该车型枚举依据前，猜测「0=关 / 1=开」会有把开着的窗显示成关的风险。
    var windowItems: [WindowItem] {
        [
            WindowItem(id: "lf", label: "左前", rawValue: text("leftFrontWindowState")),
            WindowItem(id: "rf", label: "右前", rawValue: text("rightFrontWindowState")),
            WindowItem(id: "lr", label: "左后", rawValue: text("leftRearWindowState")),
            WindowItem(id: "rr", label: "右后", rawValue: text("rightRearWindowState"))
        ]
    }

    /// 车窗状态文案。原始码是协议相关枚举，未核实前只区分开/关/未知，
    /// 这里按 SDK 文档只做「有上报/未知」区分，不猜具体含义。
    var windowText: String {
        windowKnown ? "车窗有上报" : "车窗未知"
    }

    /// 电动尾门：1=打开，0=关闭（SDK 已按平台转换）。
    /// DTSP 走 liftgateOperateState；该字段缺失时返回 nil，界面显示「未知」。
    var tailgateOpen: Bool? {
        switch text("trunkDoor") {
        case "1": return true
        case "0": return false
        default:
            // DTSP 的电动尾门反馈字段，原始码未核实，只在 trunkDoor 缺失时兜底判断「有上报」
            return nil
        }
    }

    /// 尾门是否上报了状态（有值但含义未知时也返回 true）。
    var tailgateKnown: Bool {
        raw("trunkDoor") != nil || raw("liftgateState") != nil
    }

    var tailgateText: String {
        switch tailgateOpen {
        case .some(true): return "已打开"
        case .some(false): return "已关闭"
        case .none: return tailgateKnown ? "有上报" : "未知"
        }
    }

    // MARK: - 车辆定位

    struct VehicleCoordinate {
        let latitude: Double
        let longitude: Double
    }

    /// 车况里的经纬度。各平台字段名不一致，逐个尝试。
    /// 注意：这是云端快照里的坐标，坐标系未在协议里承诺，
    /// 直接丢给地图可能有几十到几百米偏移。
    var vehicleCoordinate: VehicleCoordinate? {
        let latKeys = ["lat", "latitude", "gpsLat", "latValue", "latitudeValue"]
        let lonKeys = ["lon", "lng", "longitude", "gpsLon", "lonValue", "longitudeValue"]
        guard let lat = latKeys.compactMap({ number($0) }).first,
              let lon = lonKeys.compactMap({ number($0) }).first,
              abs(lat) <= 90, abs(lon) <= 180,
              !(lat == 0 && lon == 0)
        else { return nil }
        return VehicleCoordinate(latitude: lat, longitude: lon)
    }

    /// 坐标文本，保留 6 位小数（定位精度约 0.1 米）。
    var coordinateText: String {
        guard let coordinate = vehicleCoordinate else { return "未上报" }
        return String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude)
    }

    /// 快照距今分钟数。`time` 是车辆上报时间，不是本机刷新时间。
    /// 返回 nil 表示无法解析，此时界面不显示时效提示。
    var snapshotMinutesAgo: Int? {
        guard let date = snapshotDate else { return nil }
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        return minutes < 0 ? 0 : minutes
    }

    /// 车况快照的车辆上报时间。解析失败返回 nil。
    var snapshotDate: Date? {
        let raw = text("time")
        guard raw != "—" else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy/MM/dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    // MARK: - 启动

    func start() async {
        do {
            let config = try Config.bundled()
            // beforeSubmit：控制请求发出前把票据落盘。
            // 写入失败会直接抛错并阻止发送 —— 宁可不发车控，也不发一个无法追溯的命令。
            let created = try CheryClient(config: config, beforeSubmit: { ticket in
                try SessionStore.upsertTicket(ticket)
            })
            client = created
            pendingTickets = SessionStore.loadTickets()

            if let saved = try SessionStore.loadSession() {
                try await created.importSession(saved)
                phase = .loggedIn
                await loadVehicles()
            } else {
                phase = .loggedOut
                publishWidgetSnapshot()
            }
        } catch {
            phase = .loggedOut
            publishWidgetSnapshot()
            notice = "初始化失败：\(describe(error))"
        }
    }

    // MARK: - 登录

    func login(phone: String, password: String) async {
        guard let client, !busy else { return }
        busy = true
        busyText = "正在登录…"
        defer { busy = false; busyText = "" }
        do {
            try await client.login(phone: phone, password: password)
            try await persist(client)
            phase = .loggedIn
            await loadVehicles()
        } catch {
            notice = "登录失败：\(describe(error))"
        }
    }

    /// 第一步：准备滑块验证（不发送短信）。
    func prepareSlider(phone: String) {
        do {
            sliderSession = try SliderSession(phone: phone)
            showSlider = true
        } catch {
            notice = "无法开始安全验证：\(describe(error))"
        }
    }

    /// 第二步：滑块通过后发送**一条**短信，不自动重试。返回是否已成功发出。
    @discardableResult
    func handleSlider(_ result: Result<SliderSession, Error>, phone: String) async -> Bool {
        showSlider = false
        let session = sliderSession
        sliderSession = nil

        guard let client, let session else { return false }
        switch result {
        case .failure:
            notice = "已取消安全验证，未发送短信"
            return false
        case .success:
            guard !busy else { return false }
            busy = true
            busyText = "正在发送短信…"
            defer { busy = false; busyText = "" }
            do {
                _ = try await client.sendSMSCode(phone: phone, slider: session)
                notice = "短信已发送，请输入验证码"
                return true
            } catch {
                notice = "发送短信失败：\(describe(error))"
                return false
            }
        }
    }

    /// 第三步：用用户输入的验证码登录（不会再发短信）。
    func loginWithSMS(phone: String, code: String) async {
        guard let client, !busy else { return }
        busy = true
        busyText = "正在登录…"
        defer { busy = false; busyText = "" }
        do {
            try await client.loginSMS(phone: phone, code: code)
            try await persist(client)
            phase = .loggedIn
            await loadVehicles()
        } catch {
            notice = "验证码登录失败：\(describe(error))"
        }
    }

    func logout() async {
        if let client {
            try? await client.clearSession()
        }
        SessionStore.clearSession()
        SessionStore.clearTickets()
        pendingTickets = []
        vehicles = []
        state = nil
        selectedVIN = ""
        // 门锁下发记录属于本次会话，退出登录必须清掉，
        // 否则换账号后会用上一台车的记录覆盖新车的真实状态。
        lockOverride = nil
        lastTrip = nil
        lastTripDetail = nil
        tripError = nil
        phase = .loggedOut
        // 只清快照，保留 App Group 里的车辆照片（用户资产，退出登录不该删）。
        WidgetShared.save(.placeholder)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - 小组件跳转

    /// 小组件点击后跳回主 App 的动作。
    /// 小组件不直接发车控，这里只记录「用户想做什么」，
    /// 由车辆页弹出二次确认，用户点确认后才真正发指令。
    @Published var pendingWidgetAction: WidgetAction?

    /// 解析 cherycar://action?type=xxx
    /// 返回是否成功识别。未登录或无法识别时返回 false，不做任何车控。
    @discardableResult
    func handleWidgetURL(_ url: URL) -> Bool {
        guard url.scheme == "cherycar", url.host == "action",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let type = components.queryItems?.first(where: { $0.name == "type" })?.value,
              let action = WidgetAction(rawValue: type)
        else { return false }

        guard phase == .loggedIn else {
            notice = "请先登录"
            return false
        }

        if action == .refresh {
            Task { await refreshState() }
            return true
        }

        tab = .vehicle
        pendingWidgetAction = action
        return true
    }

    // MARK: - 小组件快照

    /// 把当前车况写进 App Group，并通知小组件刷新。
    /// 小组件自己拿不到钥匙串里的登录会话，所以只读快照、不直接发车控。
    func publishWidgetSnapshot() {
        guard phase == .loggedIn, !selectedVIN.isEmpty else {
            // 未登录时只清快照，不动 App Group 里的车辆照片 ——
            // 照片是用户资产，退出登录不该把它删掉。
            WidgetShared.save(.placeholder)
            WidgetCenter.shared.reloadAllTimelines()
            return
        }

        let total = number("mileageSurplus")
        let oil = number("oilSurplus")
        let energy = state?.energy
        let battery = energy?.batteryPercent

        // 能源文案：优先电量百分比，其次油量百分比，都没有就留空。
        let energyText: String
        let energyIcon: String
        if let battery {
            energyText = "\(Int(battery.rounded()))%"
            energyIcon = "bolt.fill"
        } else if let oil {
            energyText = "\(Int(oil.rounded()))%"
            energyIcon = "fuelpump.fill"
        } else {
            energyText = ""
            energyIcon = "fuelpump.fill"
        }

        let rgb = theme.accentComponents
        let snapshot = WidgetSnapshot(
            loggedIn: true,
            vehicleName: displayVehicleName,
            rangeValue: total.map { format($0) } ?? "",
            rangeUnit: "km",
            doorText: widgetDoorText,
            windowText: windowText,
            energyText: energyText,
            energyIcon: energyIcon,
            fuelText: averageFuelText ?? "",
            reportTime: reportTime,
            updatedAt: Date(),
            hasCoordinate: vehicleCoordinate != nil,
            latitude: vehicleCoordinate?.latitude,
            longitude: vehicleCoordinate?.longitude,
            themeName: theme.rawValue,
            accentRGB: rgb,
            hasCustomPhoto: vehiclePhotoName != nil,
            carModel: carModelRaw,
            carColorName: carColorName,
            carColorRGB: carColor.rgb,
            carFlipped: carFlipped,
            carScale: carScale,
            carPlate: carPlate.isEmpty ? nil : carPlate
        )
        WidgetShared.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 小组件用的门锁文案。
    private var widgetDoorText: String {
        switch doorLocked {
        case .some(true): return "已锁车"
        case .some(false): return "已解锁"
        case .none: return "车锁未知"
        }
    }

    private func persist(_ client: CheryClient) async throws {
        let session = await client.exportSession()
        try SessionStore.saveSession(session)
    }

    // MARK: - 查询

    func loadVehicles() async {
        guard let client, !busy else { return }
        busy = true
        busyText = "正在读取车辆…"
        defer { busy = false; busyText = "" }
        do {
            let list = try await client.vehicles()
            vehicles = list
            if selectedVIN.isEmpty || !list.contains(where: { $0["vin"].text == selectedVIN }) {
                // 只有一辆车时自动选中；多车必须由用户明确选择
                selectedVIN = list.count == 1 ? list[0]["vin"].text : ""
            }
            if !selectedVIN.isEmpty {
                await refreshState()
            }
        } catch {
            if let chery = error as? CheryError, case .authentication = chery {
                notice = "登录已失效，请重新登录"
                await logout()
            } else {
                notice = "读取车辆失败：\(describe(error))"
            }
        }
    }

    func refreshState() async {
        guard let client, !busy, !selectedVIN.isEmpty else { return }
        busy = true
        busyText = "正在读取车况…"
        defer { busy = false; busyText = "" }
        do {
            let snapshot = try await client.state(vin: selectedVIN)
            state = snapshot
            parseTyres(from: snapshot)
            publishWidgetSnapshot()
        } catch {
            notice = "读取车况失败：\(describe(error))"
        }
    }

    /// 用 SDK 的 VehicleHealth 统一解析胎压。
    /// 失败时清空列表——宁可显示「未上报」，也不展示可能错误的胎压。
    private func parseTyres(from snapshot: JSON) {
        let names = ["dtsp", "ntsp", "stsp"]
        let protocolName = names.first { $0 == platformName.lowercased() } ?? "dtsp"
        guard let health = try? VehicleHealth.normalize(snapshot, protocolName: protocolName),
              let list = health["tyres"].array
        else {
            tyres = []
            return
        }
        let labels = ["front_left": "左前", "front_right": "右前", "rear_left": "左后", "rear_right": "右后"]
        tyres = list.map { item in
            let position = item["position"].text
            let kpa: Double?
            switch item["pressure_kpa"] {
            case .number(let n): kpa = n
            default: kpa = nil
            }
            let temperature: Double?
            switch item["temperature_c"] {
            case .number(let n): temperature = n
            default: temperature = nil
            }
            return TyreReading(
                id: position,
                label: labels[position] ?? position,
                pressureKPa: kpa,
                temperatureC: temperature,
                status: item["status"].text
            )
        }
    }

    /// 读取最近一次行程（仅 DTSP 支持，其他平台会抛 unsupported）。
    ///
    /// 同时读摘要（lastTime）和详情（lastTimeDetailed）：
    /// 摘要已观察字段 consumeTime / distance / consumeTimeSum / distanceSum，
    /// 详情已观察字段 startTime / endTime / distance / mileage / points。
    /// 两个接口各取一次，详情失败不影响摘要展示。
    func loadTrip() async {
        guard let client, !busy, !selectedVIN.isEmpty else { return }
        guard platformName == "DTSP" else {
            lastTrip = nil
            lastTripDetail = nil
            tripError = "行程记录仅支持 DTSP 平台车辆，当前车辆为 \(platformName)。"
            return
        }
        busy = true
        busyText = "正在读取行程…"
        defer { busy = false; busyText = "" }

        var summary: JSON?
        var detail: JSON?
        var failure: String?

        do {
            summary = try await client.lastTrip(vin: selectedVIN)
        } catch {
            failure = describe(error)
        }
        do {
            detail = try await client.lastTripDetail(vin: selectedVIN)
        } catch {
            // 详情失败不覆盖摘要的错误，只在没有摘要时上报
            if summary == nil { failure = describe(error) }
        }

        lastTrip = summary
        lastTripDetail = detail
        if summary == nil && detail == nil {
            tripError = "读取行程失败：\(failure ?? "服务端未返回数据")"
        } else {
            tripError = nil
        }
    }

    /// 行程展示行。字段名严格按 SDK 文档已观察字段，不猜其他名字。
    /// 单位同样不虚构：服务端返回什么就展示什么。
    struct TripRow: Identifiable {
        let id: String
        let label: String
        let value: String
    }

    var tripRows: [TripRow] {
        var rows: [TripRow] = []

        func append(_ key: String, _ label: String, from source: JSON?, suffix: String = "") {
            guard let source else { return }
            switch source[key] {
            case .string(let s) where !s.isEmpty:
                rows.append(TripRow(id: key, label: label, value: s + suffix))
            case .number(let n):
                rows.append(TripRow(id: key, label: label, value: format(n) + suffix))
            default:
                break
            }
        }

        // 详情：起止时间与里程
        append("startTime", "出发时间", from: lastTripDetail)
        append("endTime", "到达时间", from: lastTripDetail)
        append("distance", "本次里程", from: lastTripDetail)
        append("mileage", "里程（原字段 mileage）", from: lastTripDetail)

        // 摘要：耗时与累计
        append("consumeTime", "本次耗时", from: lastTrip)
        append("distance", "本次里程（摘要）", from: lastTrip)
        append("consumeTimeSum", "累计耗时", from: lastTrip)
        append("distanceSum", "累计里程", from: lastTrip)

        // 轨迹点数量（详情里的 points 数组）
        if let points = lastTripDetail?["points"].array, !points.isEmpty {
            rows.append(TripRow(id: "points", label: "轨迹点", value: "\(points.count) 个"))
        }

        // 去重：同名字段（如 distance）摘要和详情都有时只保留第一条
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id + $0.label).inserted }
    }

    // MARK: - 车控

    /// 鸣笛闪灯寻车。
    /// DTSP 只接受 controlType=3 的组合模式（喇叭+灯光），其他模式会被适配器拒绝，
    /// 所以这里固定传整数 3。注意必须是 `.number`，传字符串会被 SDK 判为不支持。
    func findCar() async {
        await perform("鸣笛闪灯") {
            try await $0.controls.findCar(["controlType": .number(3)], vin: $1, allowUnverified: true)
        }
    }

    /// 车窗三态控制：close / open / vent。
    /// DTSP 只支持整车控制，不支持单窗参数。
    func window(_ mode: String, title: String) async {
        await perform(title) { try await $0.controlWindows(mode: mode, vin: $1) }
    }

    /// 电动尾门开/关。
    /// SDK 的 controlTailgate 在 DTSP 上映射到 liftgateOperateState（controlType 1=开 / 0=关）。
    /// 该动作未经本 SDK 实车验证，必须显式传 allowUnverified。
    func tailgate(open: Bool) async {
        let title = open ? "尾门开启" : "尾门关闭"
        await perform(title) {
            try await $0.controlTailgate(mode: open ? "open" : "close", vin: $1, allowUnverified: true)
        }
    }

    /// 空调开关。开启时带上用户选定的温度。
    /// DTSP 上 airType 必须是整数，且开启时需要 temperature 与 times。
    func air(on: Bool) async {
        if on {
            let temperature = airTemperature
            await perform("空调开启 \(temperature)℃") {
                try await $0.controls.air(
                    ["airType": .string("0"), "airControlType": .string("1"),
                     "temperature": .string(String(temperature)), "times": .string("5")],
                    vin: $1, allowUnverified: true)
            }
        } else {
            await perform("空调关闭") {
                try await $0.controls.air(
                    ["airType": .string("0"), "airControlType": .string("0")],
                    vin: $1, allowUnverified: true)
            }
        }
    }

    // MARK: - 座椅加热 / 通风

    /// 座椅舒适模式。
    /// `Identifiable` 是为了能直接用在 `.sheet(item:)` 上。
    enum SeatMode: String, CaseIterable, Identifiable {
        case heating = "加热"
        case ventilation = "通风"

        var id: String { rawValue }

        /// 参数键后缀。
        var suffix: String { self == .heating ? "Heating" : "Airy" }
    }

    /// 一个可选座位。
    struct SeatOption: Identifiable, Equatable {
        /// 座位前缀，例如 `mSeat`。
        let prefix: String
        let label: String
        var id: String { prefix }
    }

    /// 当前平台下该模式可用的座位。
    ///
    /// 平台差异来自 SDK 的 `SeatControl`：
    /// - STSP 的通风只支持主驾 / 副驾（`ventilation` 只列了 mSeat / pSeat）；
    /// - 三排座椅（`thr*`）在 STSP 的参数目录里存在，但 SDK 的 DTSP 映射表没有它们，
    ///   且 `SeatControl.stsp` 的白名单也不含 `thr*`，所以非 NTSP 平台一律不提供。
    /// 拿不准的平台（NTSP）按最宽松处理，最终以车辆回执为准。
    func seatOptions(for mode: SeatMode) -> [SeatOption] {
        let all = [
            SeatOption(prefix: "mSeat", label: "主驾驶"),
            SeatOption(prefix: "pSeat", label: "副驾驶"),
            SeatOption(prefix: "blSeat", label: "二排左侧"),
            SeatOption(prefix: "bmSeat", label: "二排中间"),
            SeatOption(prefix: "brSeat", label: "二排右侧"),
            SeatOption(prefix: "thrLeftSeat", label: "三排左侧"),
            SeatOption(prefix: "thrRightSeat", label: "三排右侧")
        ]

        let platform = selectedVehicle?["platform"].text
        // 三排只在本机拿不准的平台上提供。
        let allowThirdRow = (platform == nil || platform == "0")
        var options = all.filter { allowThirdRow || !$0.prefix.hasPrefix("thr") }

        // STSP 通风只有主 / 副驾。
        if mode == .ventilation, platform == "2" {
            options = options.filter { $0.prefix == "mSeat" || $0.prefix == "pSeat" }
        }
        return options
    }

    /// 该座位的最大档位。三排座椅多一档（0...4），其余是 0...3。
    func seatMaxGrade(for seat: SeatOption) -> Int {
        seat.prefix.hasPrefix("thr") ? 4 : 3
    }

    /// 档位文案。
    func seatGradeText(_ grade: Int) -> String {
        switch grade {
        case 0: return "关闭"
        case 1: return "低档"
        case 2: return "中档"
        case 3: return "高档"
        case 4: return "最高档"
        default: return "\(grade)"
        }
    }

    /// 下发一次座椅加热 / 通风。
    ///
    /// SDK 的 `SeatControl` 校验很严：档位必须是**字符串**形式的 0...3（三排 0...4），
    /// 且 STSP 平台不接受 `times`。这里按座位单独下发，不做整车批量，
    /// 因为 STSP 的加热与通风不能在同一条指令里混用。
    func seat(_ seat: SeatOption, mode: SeatMode, grade: Int) async {
        let maxGrade = seatMaxGrade(for: seat)
        guard (0...maxGrade).contains(grade) else {
            notice = "档位超出范围（0–\(maxGrade)）"
            return
        }
        let key = seat.prefix + mode.suffix
        let title = "\(seat.label)\(mode.rawValue) \(seatGradeText(grade))"
        await perform(title) {
            try await $0.controls.seat(
                [key: .string(String(grade))],
                vin: $1, allowUnverified: true)
        }
    }

    /// 提交一次控制并等待回执。`submit` 必须是用户显式触发的操作。
    ///
    /// 返回车辆是否回报执行成功。调用方据此更新本地派生状态
    /// （例如门锁：云端快照有上报延迟，不能只靠快照决定下次发锁车还是解锁）。
    ///
    /// 注意：不要在这里再加闭包参数。现有的尾随闭包调用
    /// （`await perform("…") { … }`）依赖「唯一闭包参数」这一形态，
    /// 多加一个闭包会让尾随闭包的匹配目标变得不确定。
    @discardableResult
    func perform(
        _ title: String,
        submit: @escaping (CheryClient, String) async throws -> CommandTicket
    ) async -> Bool {
        guard let client, !busy else {
            // 以前这里悄悄返回，表现为点了确认却什么提示都没有、命令也没发。
            // 现在一定给一句话，方便定位。
            notice = client == nil ? "客户端未就绪，请重启 App 后再试" : "上一个操作尚未完成，请稍候再试"
            return false
        }
        guard !selectedVIN.isEmpty else {
            notice = "请先选择车辆"
            return false
        }

        busy = true
        busyText = "\(title)：正在提交…"
        defer { busy = false; busyText = "" }

        let ticket: CommandTicket
        do {
            ticket = try await submit(client, selectedVIN)
        } catch CheryError.uncertain(let uncertainTicket) {
            // 请求可能已送达也可能没有。不重发，保留票据等用户查询。
            try? SessionStore.upsertTicket(uncertainTicket)
            pendingTickets = SessionStore.loadTickets()
            notice = """
            \(title)：结果不确定。
            命令可能已送达车辆，请先确认车辆实际状态，再决定是否查询回执。
            不要重复点击发送。
            """
            return false
        } catch {
            // 明确的业务拒绝 / 参数错误 / 鉴权失败：命令未生效
            notice = "\(title)：未生效 —— \(describe(error))"
            return false
        }

        try? SessionStore.upsertTicket(ticket)
        pendingTickets = SessionStore.loadTickets()

        // 已受理 ≠ 已执行。继续查回执。
        busyText = "\(title)：已受理，等待车辆执行…"
        var succeeded = false
        do {
            let result = try await client.waitForCommand(ticket, timeout: 60, interval: 3)
            if result.status == "success" {
                SessionStore.removeTicket(ticket)
                notice = "\(title)：执行成功"
                succeeded = true
            } else {
                SessionStore.removeTicket(ticket)
                let reason = result.message.isEmpty ? "" : "（\(result.message)）"
                notice = "\(title)：执行失败\(reason)"
            }
        } catch CheryError.timeout(let timeoutTicket) {
            notice = "\(title)：已受理但暂未取得最终回执。可稍后在下方“待确认命令”中查询。"
            try? SessionStore.upsertTicket(timeoutTicket)
        } catch {
            notice = "\(title)：已受理，回执查询失败 —— \(describe(error))"
        }
        pendingTickets = SessionStore.loadTickets()
        await refreshState()
        return succeeded
    }

    /// 锁车。成功后记录本地状态，避免陈旧快照让按钮一直只发解锁。
    func lockCar() async {
        let ok = await perform("锁车") { try await $0.lock(vin: $1) }
        guard ok else { return }
        lockOverride = LockOverride(locked: true, at: Date())
        // refreshState 里已经发过一次快照，但那时还没有本地下发记录，
        // 所以这里补发一次，让小组件的门锁文案跟上。
        publishWidgetSnapshot()
    }

    /// 解锁。成功后记录本地状态。
    func unlockCar() async {
        let ok = await perform("解锁") { try await $0.unlock(vin: $1, allowUnverified: true) }
        guard ok else { return }
        lockOverride = LockOverride(locked: false, at: Date())
        publishWidgetSnapshot()
    }

    /// 查询一张历史票据的回执（只查询，不重发）。
    func queryReceipt(_ ticket: CommandTicket) async {
        guard let client, !busy else { return }
        busy = true
        busyText = "正在查询回执…"
        defer { busy = false; busyText = "" }
        do {
            let result = try await client.commandResult(ticket)
            switch result.status {
            case "success":
                SessionStore.removeTicket(ticket)
                notice = "\(ticket.action)：执行成功"
            case "failed":
                SessionStore.removeTicket(ticket)
                notice = "\(ticket.action)：执行失败（\(result.message)）"
            case "intermediate":
                notice = "\(ticket.action)：车辆仍在执行中"
            default:
                notice = "\(ticket.action)：暂无最终回执，请稍后再查"
            }
        } catch {
            notice = "查询回执失败：\(describe(error))"
        }
        pendingTickets = SessionStore.loadTickets()
    }

    func dismissTicket(_ ticket: CommandTicket) {
        SessionStore.removeTicket(ticket)
        pendingTickets = SessionStore.loadTickets()
    }

    // MARK: - 车况读取

    private func raw(_ key: String) -> JSON? {
        guard let state else { return nil }
        let value = state[key]
        return value == .null ? nil : value
    }

    private func text(_ key: String) -> String {
        guard let value = raw(key) else { return "—" }
        switch value {
        case .string(let s):
            return s.isEmpty ? "—" : s
        case .number(let n):
            return n == n.rounded() ? String(Int(n)) : String(format: "%.1f", n)
        case .bool(let b):
            return b ? "是" : "否"
        case .null:
            return "—"
        case .object, .array:
            return (try? value.compact()) ?? "—"
        }
    }

    private func number(_ key: String) -> Double? {
        switch raw(key) {
        case .number(let n): return n
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    /// 车辆上报时间（云端快照时间，不是本机请求完成时间）。
    var reportTime: String { text("time") }

    private func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    // MARK: - 错误描述

    func describe(_ error: Error) -> String {
        if let failure = error as? KeychainFailure { return failure.description }
        if let chery = error as? CheryError {
            switch chery {
            case .invalidInput: return "参数无效"
            case .authentication: return "登录已失效，请重新登录"
            case .protocolError: return "服务端返回格式异常"
            case .transport: return "网络请求失败"
            case .http(let code): return "HTTP 状态码 \(code)"
            case .business(let code): return "服务端业务码 \(code)"
            case .unsupported: return "当前车型或平台不支持该操作"
            case .busy: return "上一个操作尚未完成"
            case .uncertain: return "命令结果不确定，请勿重发"
            case .timeout: return "等待回执超时"
            }
        }
        return error.localizedDescription
    }
}

// MARK: - 图片缩放

extension UIImage {
    /// 等比缩放到最长边不超过 maxSide，避免原图占满存储。
    /// 必须保留透明通道：opaque 为 true 时透明底会被填成黑色/白色。
    func resized(maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return self }
        let ratio = maxSide / longest
        let target = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
