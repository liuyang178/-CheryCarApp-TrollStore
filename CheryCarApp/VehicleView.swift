//
//  VehicleView.swift
//  CheryCarApp
//
//  主界面：车况卡片、云端车控、车窗、待确认回执。
//  所有车控都必须经过用户点击 + 二次确认才会发送。
//
//  兼容性：全部 API 限制在 iOS 15 可用（TrollStore 设备多为 iOS 15–16.6.1）。
//  因此不使用 NavigationStack / LabeledContent / 双参数 onChange / .topBarLeading。
//

import SwiftUI
import CheryVehicleSDK

/// 一次待确认的车控动作
struct ControlAction: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let unverified: Bool
    let perform: () async -> Void
}

struct VehicleView: View {
    @EnvironmentObject private var app: AppState
    @State private var pending: ControlAction?
    @State private var diyLayout = false
    @State private var showAirSheet = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    header
                    statusPills
                    vehicleCard
                    layoutSwitch
                    controlGrid
                    windowCard
                    if !app.pendingTickets.isEmpty { ticketCard }
                    footnote
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("退出") { Task { await app.logout() } }
                        .font(.subheadline)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await app.refreshState() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(app.busy)
                }
            }
            .refreshable { await app.refreshState() }
            .overlay {
                if app.busy {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(app.busyText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .confirmationDialog(
                Text(pending?.title ?? ""),
                isPresented: Binding(
                    get: { pending != nil },
                    set: { if !$0 { pending = nil } }
                ),
                titleVisibility: .visible,
                presenting: pending
            ) { action in
                Button(action.title, role: action.unverified ? .destructive : nil) {
                    let work = action.perform
                    pending = nil
                    Task { await work() }
                }
                Button("取消", role: .cancel) { pending = nil }
            } message: { action in
                Text(action.detail)
            }
            .sheet(isPresented: $showAirSheet) {
                AirTemperatureSheet(temperature: $app.airTemperature) { temperature in
                    showAirSheet = false
                    app.airTemperature = temperature
                    confirm(ControlAction(
                        title: "空调开启 \(temperature)℃",
                        detail: "制冷 \(temperature)℃，持续 5 分钟。该组合未经本 SDK 实车验证。",
                        unverified: true
                    ) { await app.air(on: true) })
                } cancel: {
                    showAirSheet = false
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - 顶部车型

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(app.vehicleName)
                .font(.title2.bold())
            Text("VIN ···· \(app.vinTail)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if app.vehicles.count > 1 {
                Picker("选择车辆", selection: $app.selectedVIN) {
                    Text("请选择").tag("")
                    ForEach(app.vehicles.indices, id: \.self) { index in
                        let car = app.vehicles[index]
                        let name = car["vehicleName"].text.isEmpty ? "未命名" : car["vehicleName"].text
                        Text("\(name)（\(String(car["vin"].text.suffix(4)))）")
                            .tag(car["vin"].text)
                    }
                }
                .onChange(of: app.selectedVIN) { _ in
                    Task { await app.refreshState() }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 状态胶囊

    private var statusPills: some View {
        HStack(spacing: 8) {
            StatusPill(
                icon: app.doorLocked == false ? "lock.open.fill" : "lock.fill",
                text: doorText,
                active: app.doorLocked == true
            )
            StatusPill(
                icon: "power",
                text: engineText,
                active: app.engineRunning == false
            )
            StatusPill(
                icon: "checkmark.shield.fill",
                text: windowText,
                active: false
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var doorText: String {
        switch app.doorLocked {
        case .some(true): return "已锁车"
        case .some(false): return "已解锁"
        case .none: return "门锁未知"
        }
    }

    private var engineText: String {
        switch app.engineRunning {
        case .some(true): return "已启动"
        case .some(false): return "已熄火"
        case .none: return "发动机未知"
        }
    }

    /// 车窗没有可靠的统一枚举，只区分「有上报值」和「未知」。
    private var windowText: String {
        app.windowKnown ? "车窗有上报" : "车窗未知"
    }

    // MARK: - 车辆卡片

    private var vehicleCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top) {
                Image(systemName: "car.side.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 74)
                    .foregroundStyle(Color.appAccent)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.appAccent)
                            .frame(width: 7, height: 7)
                        Text(app.platformName)
                            .font(.subheadline)
                    }
                    Text(app.energyKind)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                        Text(app.reportTime)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if let minutes = app.snapshotMinutesAgo {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                    Text("车况为约 \(minutes) 分钟前的快照，请以实车为准")
                }
                .font(.caption)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider().overlay(Color.appStroke)

            HStack(alignment: .top, spacing: 0) {
                MetricCell(value: app.metricRange, unit: "km", label: "续航", icon: "fuelpump")
                MetricCell(value: app.metricFuel, unit: "%", label: "油量", icon: "fuelpump.fill")
                MetricCell(value: app.metricOdometer, unit: "km", label: "总里程", icon: "gauge")
            }
        }
        .padding(16)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - 布局切换

    private var layoutSwitch: some View {
        HStack(spacing: 0) {
            layoutTab("原版布局", selected: !diyLayout) { diyLayout = false }
            layoutTab("DIY 布局", selected: diyLayout) { diyLayout = true }
        }
        .padding(3)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 12))
    }

    private func layoutTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(selected ? Color.appBackground : Color.appAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(selected ? Color.appAccent : Color.clear)
                )
        }
    }

    // MARK: - 车控四宫格

    private var controlGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
            spacing: 12
        ) {
            lockCard
            airCard
            engineCard
            findCarCard
        }
    }

    private var lockCard: some View {
        let locked = app.doorLocked
        return ControlCard(
            icon: locked == false ? "lock.open.fill" : "lock.fill",
            title: locked == false ? "已解锁" : "已锁车",
            subtitle: locked == false ? "点击锁车" : "点击解锁",
            trailing: locked == true ? "已锁" : nil,
            highlighted: locked == true
        ) {
            if locked == false {
                confirm(ControlAction(
                    title: "锁车",
                    detail: "将向车辆发送一次锁车指令。",
                    unverified: false
                ) { await app.perform("锁车") { try await $0.lock(vin: $1) } })
            } else {
                confirm(ControlAction(
                    title: "解锁",
                    detail: "解锁会真实打开车门。车辆需联网，且该指令未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.perform("解锁") { try await $0.unlock(vin: $1, allowUnverified: true) } })
            }
        }
    }

    private var airCard: some View {
        let on = app.airOn
        return ControlCard(
            icon: "fan.fill",
            title: on == true ? "关闭空调" : "启动空调",
            subtitle: on == true ? "点按关闭 · 长按调温" : "点按开关 · 长按调温",
            trailing: "\(app.airTemperature)°C",
            highlighted: on == true
        ) {
            if on == true {
                confirm(ControlAction(
                    title: "空调关闭",
                    detail: "该组合未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.air(on: false) })
            } else {
                showAirSheet = true
            }
        } longPress: {
            showAirSheet = true
        }
    }

    private var engineCard: some View {
        let running = app.engineRunning
        return ControlCard(
            icon: "power",
            title: running == true ? "关闭发动机" : "启动发动机",
            subtitle: running == true ? "远程熄火" : "远程启动 15 分钟",
            highlighted: running == true
        ) {
            if running == true {
                confirm(ControlAction(
                    title: "关闭发动机",
                    detail: "该指令未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.perform("关闭发动机") { try await $0.stopEngine(vin: $1, allowUnverified: true) } })
            } else {
                confirm(ControlAction(
                    title: "启动发动机",
                    detail: "发动机将运行 15 分钟后自动熄火。请确认车辆周围安全。",
                    unverified: false
                ) { await app.perform("启动发动机") { try await $0.startEngine(minutes: 15, vin: $1) } })
            }
        }
    }

    private var findCarCard: some View {
        ControlCard(
            icon: "light.beacon.max.fill",
            title: "鸣笛闪灯",
            subtitle: "快速寻车",
            highlighted: false
        ) {
            confirm(ControlAction(
                title: "鸣笛闪灯",
                detail: "车辆将鸣笛并闪烁灯光。车辆需联网，该指令未经本 SDK 实车验证。",
                unverified: true
            ) { await app.findCar() })
        }
    }

    // MARK: - 车窗

    private var windowCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text("车窗")
                    .font(.subheadline)
                Spacer()
                Text(app.windowKnown ? "有上报值" : "无上报")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(app.windowItems) { item in
                    HStack {
                        Text(item.label)
                            .font(.subheadline)
                        Spacer()
                        Text(item.rawValue == "—" ? "未知" : "原码 \(item.rawValue)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 10))
                }
            }

            HStack(spacing: 10) {
                windowButton("关窗", icon: "arrow.down", mode: "close")
                windowButton("通风", icon: "wind", mode: "vent")
                windowButton("开窗", icon: "arrow.up", mode: "open")
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 18))
    }

    private func windowButton(_ title: String, icon: String, mode: String) -> some View {
        Button {
            confirm(ControlAction(
                title: title,
                detail: "整车\(title)，不支持单窗控制。车辆可能因电源或发动机状态拒绝该指令。",
                unverified: false
            ) { await app.window(mode, title: title) })
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.subheadline)
            .foregroundStyle(Color.appAccent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - 待确认票据

    private var ticketCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("待确认命令")
                .font(.subheadline.bold())
            ForEach(app.pendingTickets.indices, id: \.self) { index in
                let ticket = app.pendingTickets[index]
                VStack(alignment: .leading, spacing: 6) {
                    Text(ticket.action)
                        .font(.subheadline.bold())
                    Text("VIN 尾号 \(String(ticket.vin.suffix(4))) · seq \(ticket.seq.isEmpty ? "（服务端未返回）" : ticket.seq)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("查询回执") {
                            Task { await app.queryReceipt(ticket) }
                        }
                        .disabled(app.busy || ticket.seq.isEmpty)
                        Button("移除", role: .destructive) {
                            app.dismissTicket(ticket)
                        }
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 10))
            }
            Text("这些命令可能已送达车辆。请先查询回执或确认车辆实际状态，不要重复发送。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 18))
    }

    private var footnote: some View {
        Text("车辆最近上报状态，控制结果以回执及刷新后的车况为准。本 App 不会自动重发任何指令。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 2)
    }

    private func confirm(_ action: ControlAction) {
        pending = action
    }
}

// MARK: - 空调温度选择

private struct AirTemperatureSheet: View {
    @Binding var temperature: Int
    let confirm: (Int) -> Void
    let cancel: () -> Void
    @State private var draft: Int = 24

    private let range = Array(16...32)

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text("\(draft)°C")
                    .font(.system(size: 56, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appAccent)

                Picker("温度", selection: $draft) {
                    ForEach(range, id: \.self) { value in
                        Text("\(value)°C").tag(value)
                    }
                }
                .pickerStyle(.wheel)
                .frame(height: 160)

                Text("开启空调时会按此温度下发，制冷持续 5 分钟。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Spacer()
            }
            .padding(.top, 28)
            .background(Color.appBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("空调温度")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消", action: cancel)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("确定") { confirm(draft) }
                }
            }
            .onAppear { draft = temperature }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 组件

private struct StatusPill: View {
    let icon: String
    let text: String
    let active: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
            Text(text)
                .font(.caption)
        }
        .foregroundStyle(active ? Color.appAccent : Color.appSubtle)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(active ? Color.appAccent.opacity(0.14) : Color.appCard)
        )
    }
}

private struct MetricCell: View {
    let value: String
    let unit: String
    let label: String
    let icon: String

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(label)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ControlCard: View {
    let icon: String
    let title: String
    let subtitle: String
    var trailing: String? = nil
    let highlighted: Bool
    let action: () -> Void
    var longPress: (() -> Void)? = nil

    var body: some View {
        // 有长按需求时（仅空调卡片）改用纯手势，不套 Button：
        // Button 自带点击行为，再叠 TapGesture 会让一次点击触发两次。
        // contentShape 必须在手势之前声明，否则只有文字区域可点。
        cardContent
            .contentShape(Rectangle())
            .modifier(OptionalExclusiveGesture(longPress: longPress, action: action))
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.appAccent)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if highlighted {
                    Circle()
                        .fill(Color.appAccent)
                        .frame(width: 8, height: 8)
                }
            }
            Spacer(minLength: 8)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(highlighted ? Color.appAccent : Color.clear, lineWidth: 1.2)
        )
    }
}

/// 按需挂载「长按 / 点击互斥」手势。
/// 不用 simultaneousGesture：它会让长按结束后再补发一次点击，
/// 导致「长按调温」后立刻又触发一次「点按开关」。
private struct OptionalExclusiveGesture: ViewModifier {
    let longPress: (() -> Void)?
    let action: () -> Void

    func body(content: Content) -> some View {
        if let longPress {
            content.gesture(
                ExclusiveGesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .onEnded { _ in longPress() },
                    TapGesture()
                        .onEnded { action() }
                )
            )
        } else {
            content.onTapGesture(perform: action)
        }
    }
}

// MARK: - 颜色

extension Color {
    static let appBackground = Color(red: 0.043, green: 0.055, blue: 0.071)
    static let appCard = Color(red: 0.098, green: 0.118, blue: 0.145)
    static let appStroke = Color.white.opacity(0.08)
    static let appAccent = Color(red: 0.325, green: 0.839, blue: 0.608)
    static let appSubtle = Color(red: 0.620, green: 0.667, blue: 0.722)
}
