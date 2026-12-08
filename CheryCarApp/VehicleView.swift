//
//  VehicleView.swift
//  CheryCarApp
//
//  主界面：车辆选择、车况快照、云端车控、待确认回执。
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

struct VehicleView: View {
    @EnvironmentObject private var app: AppState
    @State private var pending: ControlAction?

    var body: some View {
        NavigationView {
            List {
                vehicleSection
                stateSection
                controlSection
                if !app.pendingTickets.isEmpty { ticketSection }
            }
            .navigationTitle("我的车")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("退出") { Task { await app.logout() } }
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
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - 车辆

    private var vehicleSection: some View {
        Section("车辆") {
            if app.vehicles.isEmpty {
                Text("账号下没有绑定车辆").foregroundStyle(.secondary)
            } else if app.vehicles.count == 1 {
                let car = app.vehicles[0]
                InfoRow("车型", car["vehicleName"].text.isEmpty ? "未命名" : car["vehicleName"].text)
                InfoRow("平台", app.platformName)
                InfoRow("VIN 尾号", String(car["vin"].text.suffix(4)))
            } else {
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
                if !app.selectedVIN.isEmpty {
                    InfoRow("平台", app.platformName)
                }
            }
        }
    }

    // MARK: - 车况

    private var stateSection: some View {
        Section {
            if app.state == nil {
                Text(app.selectedVIN.isEmpty ? "请先选择车辆" : "暂无车况数据")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(app.stateRows) { row in
                    InfoRow(row.label, row.value)
                }
                InfoRow("车辆上报时间", app.reportTime)
                    .font(.footnote)
                Text("车况是云端快照，上报时间不是本机刷新时间；发送控制指令后快照不会立即更新。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("车况")
        }
    }

    // MARK: - 车控

    private var controlSection: some View {
        Section {
            Button {
                confirm(ControlAction(
                    title: "锁车",
                    detail: "将向车辆发送一次锁车指令。",
                    unverified: false
                ) { await app.perform("锁车") { try await $0.lock(vin: $1) } })
            } label: { Label("锁车", systemImage: "lock.fill") }

            Button {
                confirm(ControlAction(
                    title: "解锁",
                    detail: "解锁会真实打开车门。车辆需联网，且该指令未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.perform("解锁") { try await $0.unlock(vin: $1, allowUnverified: true) } })
            } label: { Label("解锁（未实车验证）", systemImage: "lock.open.fill") }

            Button {
                confirm(ControlAction(
                    title: "启动发动机",
                    detail: "发动机将运行 15 分钟后自动熄火。请确认车辆周围安全。",
                    unverified: false
                ) { await app.perform("启动发动机") { try await $0.startEngine(minutes: 15, vin: $1) } })
            } label: { Label("启动发动机 15 分钟", systemImage: "engine.combustion.fill") }

            Button {
                confirm(ControlAction(
                    title: "关闭发动机",
                    detail: "该指令未经本 SDK 实车验证。",
                    unverified: true
                ) { await app.perform("关闭发动机") { try await $0.stopEngine(vin: $1, allowUnverified: true) } })
            } label: { Label("关闭发动机（未实车验证）", systemImage: "stop.circle.fill") }

            Button {
                confirm(ControlAction(
                    title: "关闭车窗",
                    detail: "车辆可能因电源或发动机状态拒绝该指令。",
                    unverified: false
                ) { await app.perform("关闭车窗") { try await $0.controlWindows(mode: "close", vin: $1) } })
            } label: { Label("关闭车窗", systemImage: "arrow.down.square") }

            Button {
                confirm(ControlAction(
                    title: "打开车窗",
                    detail: "车辆可能因电源或发动机状态拒绝该指令。",
                    unverified: false
                ) { await app.perform("打开车窗") { try await $0.controlWindows(mode: "open", vin: $1) } })
            } label: { Label("打开车窗", systemImage: "arrow.up.square") }

            Button {
                confirm(ControlAction(
                    title: "空调开启",
                    detail: "制冷 25℃，持续 5 分钟。该组合未经本 SDK 实车验证。",
                    unverified: true
                ) {
                    await app.perform("空调开启") {
                        try await $0.controls.air(
                            ["airType": .string("0"), "airControlType": .string("1"),
                             "temperature": .string("25"), "times": .string("5")],
                            vin: $1, allowUnverified: true)
                    }
                })
            } label: { Label("空调开启 25℃ / 5 分钟（未实车验证）", systemImage: "snowflake") }

            Button {
                confirm(ControlAction(
                    title: "空调关闭",
                    detail: "该组合未经本 SDK 实车验证。",
                    unverified: true
                ) {
                    await app.perform("空调关闭") {
                        try await $0.controls.air(
                            ["airType": .string("0"), "airControlType": .string("0")],
                            vin: $1, allowUnverified: true)
                    }
                })
            } label: { Label("空调关闭（未实车验证）", systemImage: "power") }
        } header: {
            Text("云端车控")
        } footer: {
            Text("""
            车控需要车辆联网。指令被受理不代表已执行，请以回执为准。
            本 App 不会自动重发任何指令。
            """)
        }
    }

    // MARK: - 待确认票据

    private var ticketSection: some View {
        Section {
            ForEach(app.pendingTickets.indices, id: \.self) { index in
                let ticket = app.pendingTickets[index]
                VStack(alignment: .leading, spacing: 6) {
                    Text(ticket.action).font(.headline)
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
                .padding(.vertical, 2)
            }
        } header: {
            Text("待确认命令")
        } footer: {
            Text("这些命令可能已送达车辆。请先查询回执或确认车辆实际状态，不要重复发送。")
        }
    }

    private func confirm(_ action: ControlAction) {
        pending = action
    }
}

/// 键值展示行。
/// 不用 SwiftUI 的 LabeledContent：它要求 iOS 16+，而 TrollStore 设备多为 iOS 15。
private struct InfoRow: View {
    private let label: String
    private let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
