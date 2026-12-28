//
//  HomeView.swift
//  CheryCarApp
//
//  首页：车辆状态概览 + 快捷控制。
//  所有车控都必须经过用户点击 + 二次确认才会发送。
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

struct HomeView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.appAccent) private var accent
    @State private var pending: ControlAction?
    @State private var showAirSheet = false
    @State private var showSeatSheet: AppState.SeatMode?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                vehicleCard
                quickControlCard
                if !app.pendingTickets.isEmpty { ticketCard }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .refreshable { await app.refreshState() }
        .overlay { busyOverlay }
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
            AirTemperatureSheet(temperature: app.airTemperature) { temperature in
                showAirSheet = false
                app.airTemperature = temperature
                // 注意：选温页正在关闭时立即弹确认框会被系统丢掉（同屏只能弹一个），
                // 必须等关闭动画走完再弹，否则点“确定”后什么都不发生。
                deferConfirm(ControlAction(
                    title: "空调开启 \(temperature)℃",
                    detail: "制冷 \(temperature)℃，持续 5 分钟。该组合未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.air(on: true) })
            } cancel: {
                showAirSheet = false
            }
        }
        // 座椅加热 / 通风：先选座位与档位，确认后才发指令。
        .sheet(item: $showSeatSheet) { mode in
            SeatControlSheet(mode: mode) { seat, grade in
                showSeatSheet = nil
                // 同选温页：等座位页关闭动画走完再弹确认框，否则确认框会被丢掉。
                deferConfirm(ControlAction(
                    title: "\(seat.label)\(mode.rawValue) \(app.seatGradeText(grade))",
                    detail: """
                    将向车辆发送一次座椅\(mode.rawValue)指令。\
                    功能需车辆硬件支持，以最终回执为准。该指令未经本 SDK 实车验证。
                    """,
                    unverified: true
                ) { await app.seat(seat, mode: mode, grade: grade) })
            } cancel: {
                showSeatSheet = nil
            }
        }
    }

    private var busyOverlay: some View {
        Group {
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
    }

    // MARK: - 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(app.displayVehicleName)
                .font(.largeTitle.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                    Text("VIN ···· \(app.vinTail)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let hours = app.snapshotHoursAgo {
                    Text("更新于 \(hours) 小时前")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if app.vehicles.count > 1 {
                Picker("选择车辆", selection: $app.selectedVIN) {
                    Text("请选择").tag("")
                    ForEach(app.vehicles.indices, id: \.self) { index in
                        let car = app.vehicles[index]
                        let raw = car["vehicleName"].text
                        let name = raw.isEmpty
                            ? "未命名"
                            : raw.replacingOccurrences(of: "\n", with: " ")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        Text("\(name)（\(String(car["vin"].text.suffix(4)))）")
                            .tag(car["vin"].text)
                    }
                }
                .onChange(of: app.selectedVIN) { _ in
                    Task { await app.refreshState() }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 车辆卡片

    private var vehicleCard: some View {
        Card {
            VStack(spacing: 16) {
                vehicleArt

                if app.rangeMetrics.isEmpty {
                    Text("暂无续航数据")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(app.rangeMetrics) { metric in
                            RangeColumn(metric: metric)
                        }
                    }
                }

                Divider().overlay(Color.appStroke)

                HStack {
                    InfoRow("累计里程", "\(app.metricOdometer) km")
                }
                .font(.subheadline)

                // 平均油耗：averageFuel 是原始透传字段，单位未在协议中承诺，
                // 所以只给数值，不替它套 L/100km 之类的单位。缺失时不显示这一行。
                if let fuel = app.averageFuelText {
                    Divider().overlay(Color.appStroke)
                    HStack {
                        InfoRow("平均油耗", fuel)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private var vehicleArt: some View {
        if let image = app.vehiclePhoto {
            // 用户自定义照片优先：不加背景、不裁圆角。
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 190)
                .frame(maxWidth: .infinity)
        } else {
            // 内置矢量车图：车型与车色在「我的 → 车模与车色」里改。
            VehicleIllustration(modelRaw: app.carModelRaw, colorRGB: app.carColor.rgb, flipped: app.carFlipped, scale: app.carScale, plateText: app.carPlate)
                .frame(height: 170)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - 快捷控制

    /// 一个快捷控制圆钮的描述。
    private struct QuickItem: Identifiable {
        let id: String
        let icon: String
        let title: String
        let state: String
        var active: Bool = false
        let action: () -> Void
    }

    private var quickItems: [QuickItem] {
        [
            QuickItem(
                id: "lock",
                icon: app.doorLocked == false ? "lock.open.fill" : "lock.fill",
                title: "车锁",
                state: doorText,
                active: app.doorLocked == true
            ) { confirmLockAction() },

            QuickItem(
                id: "find",
                icon: beaconSymbol(),
                title: "闪灯鸣笛",
                state: "寻车"
            ) {
                confirm(ControlAction(
                    title: "鸣笛闪灯",
                    detail: "车辆将鸣笛并闪烁灯光。车辆需联网，该指令未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.findCar() })
            },

            QuickItem(
                id: "engine",
                icon: "power",
                title: "发动机",
                state: engineText,
                active: app.engineRunning == true
            ) { confirmEngineAction() },

            QuickItem(
                id: "tailgate",
                icon: tailgateSymbol(open: app.tailgateOpen == true),
                title: "尾门",
                state: app.tailgateText,
                active: app.tailgateOpen == true
            ) { confirmTailgateAction() },

            QuickItem(
                id: "seatHeating",
                icon: seatHeatingSymbol(),
                title: "座椅加热",
                state: "选档位"
            ) { showSeatSheet = .heating },

            QuickItem(
                id: "seatVentilation",
                icon: seatVentilationSymbol(),
                title: "座椅通风",
                state: "选档位"
            ) { showSeatSheet = .ventilation },

            QuickItem(
                id: "location",
                icon: "location.fill",
                title: "定位",
                state: app.vehicleCoordinate == nil ? "未知" : "已上报"
            ) { app.tab = .vehicle }
        ]
    }

    /// 一屏固定显示 4 个圆钮，其余向右滑动才出现。
    ///
    /// 用固定宽度而不是自适应网格：LazyVGrid 换行后第二行会挤在下面，
    /// 既不符合「滑动才出现」的要求，也让首屏高度忽高忽低。
    private static let visibleCount: CGFloat = 4

    private var quickControlCard: some View {
        Card {
            VStack(spacing: 16) {
                SectionHeader(
                    title: "快捷控制",
                    trailing: app.tyreSummary,
                    onTap: { app.tab = .vehicle }
                )

                GeometryReader { geometry in
                    let spacing: CGFloat = 4
                    // 每个圆钮的宽度 = (可用宽度 - 3 个间距) / 4
                    let itemWidth = max(
                        56,
                        (geometry.size.width - spacing * (Self.visibleCount - 1)) / Self.visibleCount
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: spacing) {
                            ForEach(quickItems) { item in
                                RoundControl(
                                    icon: item.icon,
                                    title: item.title,
                                    state: item.state,
                                    active: item.active,
                                    action: item.action
                                )
                                .frame(width: itemWidth)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                // RoundControl 实际高度：56 圆钮 + 8 间距 + 标题 + 8 间距 + 状态文字 ≈ 101，
                // 再加上下各 2 的内边距，取 108 留出余量，避免文字被裁。
                .frame(height: 108)

                // 首屏放不下时给出滑动提示，避免用户以为只有 4 个功能。
                if quickItems.count > Int(Self.visibleCount) {
                    HStack(spacing: 4) {
                        Text("向左滑动查看更多")
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private func confirmTailgateAction() {
        let open = app.tailgateOpen != true
        confirm(ControlAction(
            title: open ? "尾门开启" : "尾门关闭",
            detail: open
                ? "将向车辆发送一次电动尾门开启指令。仅电动尾门车型有效，机械后备箱不会自动升起。该指令未经本 SDK 实车验证。"
                : "将向车辆发送一次电动尾门关闭指令。该指令未经本 SDK 实车验证。",
            unverified: true
        ) { await app.tailgate(open: open) })
    }

    private var doorText: String {
        switch app.doorLocked {
        case .some(true): return "已锁车"
        case .some(false): return "已解锁"
        case .none: return "未知"
        }
    }

    private var engineText: String {
        switch app.engineRunning {
        case .some(true): return "运行中"
        case .some(false): return "已熄火"
        case .none: return "未知"
        }
    }

    /// 车锁按钮。
    ///
    /// 动作方向由 `app.doorLocked` 决定，而它会优先采用本地下发记录 ——
    /// 云端快照有上报延迟，刚解锁完快照仍可能是「已锁」，
    /// 只看快照会导致按钮永远只发解锁、再也锁不回来。
    private func confirmLockAction() {
        if app.doorLocked == false {
            confirm(ControlAction(
                title: "锁车",
                detail: "将向车辆发送一次锁车指令。",
                unverified: false
            ) { await app.lockCar() })
        } else {
            confirm(ControlAction(
                title: "解锁",
                detail: "解锁会真实打开车门。车辆需联网，且该指令未经本 SDK 实车验证。",
                unverified: true
            ) { await app.unlockCar() })
        }
    }

    private func confirmEngineAction() {
        if app.engineRunning == true {
            confirm(ControlAction(
                title: "关闭发动机",
                detail: "该指令未经本 SDK 实车验证。",
                unverified: true
            ) { _ = await app.perform("关闭发动机") { try await $0.stopEngine(vin: $1, allowUnverified: true) } })
        } else {
            confirm(ControlAction(
                title: "启动发动机",
                detail: "发动机将运行 15 分钟后自动熄火。请确认车辆周围安全。",
                unverified: false
            ) { _ = await app.perform("启动发动机") { try await $0.startEngine(minutes: 15, vin: $1) } })
        }
    }

    // MARK: - 待确认票据

    private var ticketCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "待确认命令")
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
        }
    }

    private func confirm(_ action: ControlAction) {
        pending = action
    }

    /// 从一个正在关闭的 sheet 里弹确认框时用：先等关闭动画走完（约 0.4 秒），
    /// 再弹框。直接弹会被系统丢掉，表现为点“确定”后什么都不发生。
    private func deferConfirm(_ action: ControlAction) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            pending = action
        }
    }
}

// MARK: - 续航列

private struct RangeColumn: View {
    let metric: AppState.RangeMetric
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: metric.icon)
                    .font(.caption2)
                Text(metric.label)
                    .font(.caption)
            }
            .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(metric.value)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                Text(metric.unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let progress = metric.progress {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.appStroke)
                        Capsule()
                            .fill(accent)
                            .frame(width: max(4, geometry.size.width * CGFloat(progress)))
                    }
                }
                .frame(height: 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 空调温度选择

struct AirTemperatureSheet: View {
    let temperature: Int
    let confirm: (Int) -> Void
    let cancel: () -> Void
    @State private var draft: Int = 24
    @Environment(\.appAccent) private var accent

    private let range = Array(16...32)

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text("\(draft)°C")
                    .font(.system(size: 56, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)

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
