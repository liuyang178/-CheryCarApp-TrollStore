//
//  VehicleDetailView.swift
//  CheryCarApp
//
//  车辆页：车辆信息、状态入口、四轮胎压、车辆定位、行程记录。
//

import SwiftUI
import UIKit
import CheryVehicleSDK

struct VehicleDetailView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.appAccent) private var accent
    @Environment(\.openURL) private var openURL
    @State private var pending: ControlAction?
    @State private var showAirSheet = false
    @State private var showMapPicker = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summaryCard
                entryGrid
                tyreCard
                locationCard
                tripCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle("车辆")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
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
        // 小组件点击跳回本页时，这里只弹出确认框，不直接发指令。
        .onChange(of: app.pendingWidgetAction) { action in
            guard let action else { return }
            app.pendingWidgetAction = nil
            handleWidgetAction(action)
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
            AirTemperatureSheet(temperature: app.airTemperature) { temperature in
                showAirSheet = false
                app.airTemperature = temperature
                pending = ControlAction(
                    title: "空调开启 \(temperature)℃",
                    detail: "制冷 \(temperature)℃，持续 5 分钟。该组合未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.air(on: true) }
            } cancel: {
                showAirSheet = false
            }
        }
        .confirmationDialog(
            "选择地图应用",
            isPresented: $showMapPicker,
            titleVisibility: .visible
        ) {
            ForEach(availableMaps) { choice in
                Button(choice.title) { openInMaps(choice) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("坐标为车况原始值，坐标系未在协议中承诺，地图上可能有偏移。")
        }
    }

    // MARK: - 车辆摘要

    private var summaryCard: some View {
        Card {
            HStack(spacing: 14) {
                if let image = app.vehicleDisplayImage {
                    // 透明底车图：不加底色、不裁圆角，只显示车身。
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 112, height: 68)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.appBackground)
                            .frame(width: 96, height: 68)
                        Image(systemName: "car.side.fill")
                            .font(.title2)
                            .foregroundStyle(accent)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(app.displayVehicleName)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("VIN ···· \(app.vinTail)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        StatusPill(icon: "cpu", text: app.platformName)
                        StatusPill(icon: "fuelpump", text: app.energyKind)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - 2×2 入口

    private var entryGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
            spacing: 12
        ) {
            EntryTile(
                icon: app.doorLocked == false ? "lock.open.fill" : "lock.fill",
                title: "车门",
                value: doorText
            ) { confirmLockAction() }

            EntryTile(
                icon: "snowflake",
                title: "空调",
                value: airText
            ) { confirmAirAction() }

            EntryTile(
                icon: "power",
                title: "发动机",
                value: engineText
            ) { confirmEngineAction() }

            EntryTile(
                icon: tailgateIcon,
                title: "尾门",
                value: app.tailgateText
            ) { confirmTailgateAction() }

            EntryTile(
                icon: "gauge",
                title: "总里程",
                value: "\(app.metricOdometer) km"
            )
        }
    }

    private var tailgateIcon: String {
        app.tailgateOpen == true ? "car.side.rear.open.fill" : "car.side.rear.fill"
    }

    private var doorText: String {
        switch app.doorLocked {
        case .some(true): return "已锁定"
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

    private var airText: String {
        switch app.airOn {
        case .some(true): return "已开启"
        case .some(false): return "已关闭"
        case .none: return "未知"
        }
    }

    // MARK: - 胎压

    private var tyreCard: some View {
        Card {
            VStack(spacing: 12) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        app.tyresExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(accent.opacity(0.14))
                                .frame(width: 40, height: 40)
                            Image(systemName: "circle.dotted")
                                .foregroundStyle(accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("四轮胎压")
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)
                            Text(tyreSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: app.tyresExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)

                if app.tyresExpanded {
                    if app.tyres.isEmpty {
                        Text("本次车况未包含胎压数据")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(app.tyres) { tyre in
                                TyreCell(tyre: tyre)
                            }
                        }
                        Text("单位 bar / ℃ · 数据来自车机")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private var tyreSubtitle: String {
        if app.tyres.isEmpty { return "暂无上报" }
        let reported = app.tyreReportedCount
        if reported == 0 { return "4 个轮胎均未上报数值" }
        if reported < 4 { return "\(reported) 个轮胎已上报" }
        return "4 个轮胎均已上报"
    }

    // MARK: - 车辆定位

    private var locationCard: some View {
        Card {
            VStack(spacing: 12) {
                SectionHeader(
                    title: "车辆定位",
                    trailing: app.vehicleCoordinate == nil ? "无上报" : "已上报"
                )

                HStack(spacing: 10) {
                    coordinateTile("纬度", value: latitudeText)
                    coordinateTile("经度", value: longitudeText)
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await app.refreshState() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                            Text("刷新车况")
                        }
                        .font(.subheadline)
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(app.busy)

                    Button {
                        showMapPicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "map")
                            Text("在地图中打开")
                        }
                        .font(.subheadline)
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(app.vehicleCoordinate == nil)
                }

                Text("""
                坐标来自云端车况快照（上报时间 \(app.reportTime)），不是实时位置。\
                定位刷新指令当前车型不支持，只能读取车辆最近一次上报的位置。\
                坐标系未在协议中承诺，地图上可能有偏移。\
                若长期显示「未上报」，说明该车型车况没有返回坐标字段，请到仓库反馈。
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func coordinateTile(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 10))
    }

    private var latitudeText: String {
        guard let coordinate = app.vehicleCoordinate else { return "未上报" }
        return String(format: "%.6f", coordinate.latitude)
    }

    private var longitudeText: String {
        guard let coordinate = app.vehicleCoordinate else { return "未上报" }
        return String(format: "%.6f", coordinate.longitude)
    }

    /// 用指定地图 App 打开坐标点。
    /// 坐标直接使用车况原始值：坐标系未在协议中承诺，各家地图可能有偏移。
    private func openInMaps(_ choice: MapAppChoice) {
        guard let coordinate = app.vehicleCoordinate else { return }
        // 中文要做百分号编码，否则 URL(string:) 会返回 nil。
        let query = "车辆位置".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "car"
        let text: String
        switch choice {
        case .apple:
            text = "https://maps.apple.com/?ll=\(coordinate.latitude),\(coordinate.longitude)&q=\(query)"
        case .amap:
            text = "iosamap://viewMap?sourceApplication=CheryCarApp&poiname=\(query)&lat=\(coordinate.latitude)&lon=\(coordinate.longitude)&dev=0"
        case .baidu:
            text = "baidumap://map/marker?location=\(coordinate.latitude),\(coordinate.longitude)&title=\(query)&output=html&src=CheryCarApp"
        case .tencent:
            text = "qqmap://map/routeplan?type=drive&to=\(coordinate.latitude),\(coordinate.longitude)&policy=1&referer=CheryCarApp"
        case .google:
            text = "comgooglemaps://?q=\(coordinate.latitude),\(coordinate.longitude)"
        }
        guard let url = URL(string: text) else { return }
        openURL(url)
    }

    /// 已安装的地图 App（用 canOpenURL 检测，未安装的不显示）。
    private var availableMaps: [MapAppChoice] {
        MapAppChoice.allCases.filter { choice in
            guard let url = URL(string: choice.probeScheme) else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    // MARK: - 行程

    private var tripCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "行程记录")

                if app.platformName != "DTSP" {
                    Text("行程记录仅支持 DTSP 平台车辆，当前车辆为 \(app.platformName)。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if let trip = app.lastTrip {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(tripRows(from: trip), id: \.0) { row in
                            InfoRow(row.0, row.1)
                                .font(.subheadline)
                        }
                    }
                } else {
                    Text("尚未读取，点击下方按钮获取最近一次行程。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if app.platformName == "DTSP" {
                    Button {
                        Task { await app.loadTrip() }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.clockwise")
                            Text(app.lastTrip == nil ? "读取最近行程" : "刷新行程")
                        }
                        .font(.subheadline)
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(app.busy)
                }
            }
        }
    }

    /// 行程字段名来自服务端，这里只挑常见的展示，未知字段不猜含义。
    private func tripRows(from trip: JSON) -> [(String, String)] {
        let candidates: [(String, String)] = [
            ("startTime", "出发时间"),
            ("endTime", "到达时间"),
            ("mileage", "里程"),
            ("duration", "时长"),
            ("avgSpeed", "平均车速"),
            ("powerConsumption", "能耗")
        ]
        var rows: [(String, String)] = []
        for (key, label) in candidates {
            let value = trip[key]
            switch value {
            case .string(let s) where !s.isEmpty:
                rows.append((label, key == "mileage" ? "\(s) km" : s))
            case .number(let n):
                rows.append((label, key == "mileage" ? "\(String(format: "%.1f", n)) km" : String(format: "%.1f", n)))
            default:
                break
            }
        }
        if rows.isEmpty {
            rows.append(("返回内容", "字段未识别，请以官方 App 为准"))
        }
        return rows
    }

    // MARK: - 确认动作

    private func confirmLockAction() {
        if app.doorLocked == false {
            pending = ControlAction(
                title: "锁车",
                detail: "将向车辆发送一次锁车指令。",
                unverified: false
            ) { await app.perform("锁车") { try await $0.lock(vin: $1) } }
        } else {
            pending = ControlAction(
                title: "解锁",
                detail: "解锁会真实打开车门。车辆需联网，且该指令未经本 SDK 实车验证。",
                unverified: true
            ) { await app.perform("解锁") { try await $0.unlock(vin: $1, allowUnverified: true) } }
        }
    }

    private func confirmEngineAction() {
        if app.engineRunning == true {
            pending = ControlAction(
                title: "关闭发动机",
                detail: "该指令未经本 SDK 实车验证。",
                unverified: true
            ) { await app.perform("关闭发动机") { try await $0.stopEngine(vin: $1, allowUnverified: true) } }
        } else {
            pending = ControlAction(
                title: "启动发动机",
                detail: "发动机将运行 15 分钟后自动熄火。请确认车辆周围安全。",
                unverified: false
            ) { await app.perform("启动发动机") { try await $0.startEngine(minutes: 15, vin: $1) } }
        }
    }

    private func confirmAirAction() {
        if app.airOn == true {
            pending = ControlAction(
                title: "空调关闭",
                detail: "该组合未经本 SDK 实车验证。",
                unverified: true
            ) { await app.air(on: false) }
        } else {
            showAirSheet = true
        }
    }

    /// 尾门开关。当前状态未知时默认给「开启」，用户可在确认框里看到说明。
    private func confirmTailgateAction(forceOpen: Bool? = nil) {
        let open = forceOpen ?? (app.tailgateOpen != true)
        pending = ControlAction(
            title: open ? "尾门开启" : "尾门关闭",
            detail: open
                ? "将向车辆发送一次电动尾门开启指令。仅电动尾门车型有效，机械后备箱不会自动升起。该指令未经本 SDK 实车验证。"
                : "将向车辆发送一次电动尾门关闭指令。该指令未经本 SDK 实车验证。",
            unverified: true
        ) { await app.tailgate(open: open) }
    }

    // MARK: - 小组件跳转

    /// 响应小组件点击：只弹确认框，用户点确认后才发指令。
    private func handleWidgetAction(_ action: WidgetAction) {
        switch action {
        case .lock:
            pending = ControlAction(
                title: "锁车",
                detail: "将向车辆发送一次锁车指令。",
                unverified: false
            ) { await app.perform("锁车") { try await $0.lock(vin: $1) } }
        case .unlock:
            pending = ControlAction(
                title: "解锁",
                detail: "解锁会真实打开车门。车辆需联网，且该指令未经本 SDK 实车验证。",
                unverified: true
            ) { await app.perform("解锁") { try await $0.unlock(vin: $1, allowUnverified: true) } }
        case .air:
            confirmAirAction()
        case .tailgate:
            confirmTailgateAction(forceOpen: app.tailgateOpen != true)
        case .location:
            break
        case .refresh:
            Task { await app.refreshState() }
        }
    }
}

// MARK: - 地图应用选择

/// 可选的地图 App。`probeScheme` 用于 canOpenURL 检测是否已安装，
/// 必须在 Info.plist 的 LSApplicationQueriesSchemes 里声明，否则检测恒为 false。
enum MapAppChoice: String, CaseIterable, Identifiable {
    case apple, amap, baidu, tencent, google

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: return "Apple 地图"
        case .amap: return "高德地图"
        case .baidu: return "百度地图"
        case .tencent: return "腾讯地图"
        case .google: return "Google 地图"
        }
    }

    var probeScheme: String {
        switch self {
        case .apple: return "maps://"
        case .amap: return "iosamap://"
        case .baidu: return "baidumap://"
        case .tencent: return "qqmap://"
        case .google: return "comgooglemaps://"
        }
    }
}

// MARK: - 胎压格

private struct TyreCell: View {
    let tyre: AppState.TyreReading

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(tyre.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if tyre.temperatureC != nil {
                    Text("\(tyre.temperatureText)℃")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(tyre.pressureText)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(tyre.isWarning ? Color.appWarn : .primary)
                Text("bar")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if tyre.isWarning {
                Text("胎压告警")
                    .font(.caption2)
                    .foregroundStyle(Color.appWarn)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appBackground, in: RoundedRectangle(cornerRadius: 12))
    }
}
