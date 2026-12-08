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
import CheryVehicleSDK

@MainActor
final class AppState: ObservableObject {

    enum Phase: Equatable {
        case loading
        case loggedOut
        case loggedIn
    }

    // MARK: - 发布状态

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var vehicles: [JSON] = []
    @Published var selectedVIN: String = ""

    @Published private(set) var state: JSON?
    @Published private(set) var pendingTickets: [CommandTicket] = []

    @Published private(set) var busy = false
    @Published private(set) var busyText = ""

    @Published var notice: String?
    @Published var showSlider = false

    private(set) var sliderSession: SliderSession?
    private var client: CheryClient?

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
    var vehicleName: String {
        let name = selectedVehicle?["vehicleName"].text ?? ""
        return name.isEmpty ? "我的车" : name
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

    // MARK: - 车况派生值

    /// 门锁：奇瑞通用摘要 0=已锁，1=已解锁（STSP 已由 SDK 转换）
    var doorLocked: Bool? {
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

    /// 快照距今分钟数。`time` 是车辆上报时间，不是本机刷新时间。
    /// 返回 nil 表示无法解析，此时界面不显示时效提示。
    var snapshotMinutesAgo: Int? {
        let raw = text("time")
        guard raw != "—" else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy/MM/dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                let minutes = Int(Date().timeIntervalSince(date) / 60)
                return minutes < 0 ? 0 : minutes
            }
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
            }
        } catch {
            phase = .loggedOut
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
        phase = .loggedOut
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
            state = try await client.state(vin: selectedVIN)
        } catch {
            notice = "读取车况失败：\(describe(error))"
        }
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

    /// 提交一次控制并等待回执。`submit` 必须是用户显式触发的操作。
    func perform(_ title: String, submit: @escaping (CheryClient, String) async throws -> CommandTicket) async {
        guard let client, !busy else { return }
        guard !selectedVIN.isEmpty else {
            notice = "请先选择车辆"
            return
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
            return
        } catch {
            // 明确的业务拒绝 / 参数错误 / 鉴权失败：命令未生效
            notice = "\(title)：未生效 —— \(describe(error))"
            return
        }

        try? SessionStore.upsertTicket(ticket)
        pendingTickets = SessionStore.loadTickets()

        // 已受理 ≠ 已执行。继续查回执。
        busyText = "\(title)：已受理，等待车辆执行…"
        do {
            let result = try await client.waitForCommand(ticket, timeout: 60, interval: 3)
            if result.status == "success" {
                SessionStore.removeTicket(ticket)
                notice = "\(title)：执行成功"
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

    /// 三栏里程指标的展示值。缺失时显示「—」，绝不显示 0
    /// （oilSurplus 的 0 是有效值，但字段缺失与 0 必须区分开）。
    var metricRange: String {
        guard let value = number("mileageSurplus") else { return "—" }
        return format(value)
    }

    var metricFuel: String {
        guard let value = number("oilSurplus") else { return "—" }
        return format(value)
    }

    var metricOdometer: String {
        guard let value = number("odometer") else { return "—" }
        return format(value)
    }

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
