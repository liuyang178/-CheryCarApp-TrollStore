//
//  BluetoothKeyView.swift
//  CheryCarApp
//
//  蓝牙钥匙页：本地配置 → 领取钥匙 → 连接车辆（会话即解锁）→ 后台常驻。
//  协议实现源自开源项目「智联车控」zhilian-car-control（MIT），
//  见 BLEKey/ 下各文件头注释与 Packages/CheryBLEKeySDK。
//
//  重要边界（与上游一致）：
//  - 本地配置只是互操作参数，不生成钥匙、不增加车辆权限；
//  - 领取材料可能与官方设备绑定有关，原手机钥匙是否受影响未经验证，
//    所以领取必须由车主在确认弹窗后手动触发，绝不自动跑；
//  - 车端看的是会话在不在：会话建立后靠近拉门即开，断开即恢复上锁逻辑。
//

import SwiftUI
import CheryVehicleSDK

struct BluetoothKeySheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.appAccent) private var accent
    @Environment(\.presentationMode) private var presentationMode

    @StateObject private var service = DigitalKeyService()
    @ObservedObject private var channel = SelfKeyChannel.shared

    @State private var configText = ""
    @State private var configMessage = ""
    @State private var confirmingClaim = false
    @State private var showLog = false
    @State private var refreshTick = 0

    private var vin: String { app.selectedVIN }
    private var profile: DKProfile? {
        _ = refreshTick
        return vin.isEmpty ? nil : DKProfileStore.authorizedProfile(vin: vin)
    }
    private var metadata: VehicleBLEMetadata? {
        guard let vehicle = app.selectedVehicle, !vin.isEmpty else { return nil }
        return VehicleBLEMetadata(vehicle, expectedVIN: vin)
    }
    private var expectedName: String {
        (try? SelfPairingConfigurationStore.expectedName(vin: vin, metadata: metadata)) ?? ""
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    statusCard
                    configSection
                    claimSection
                    connectSection
                    logSection
                    Text("蓝牙钥匙为实验功能，协议源自开源项目「智联车控」（MIT）。非官方，仅供车主本人用自己账号使用自己的车。首次授权须先在官方 App 开通数字钥匙。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("蓝牙钥匙")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .onAppear {
                service.loadLocalState()
                if configText.isEmpty { configText = templateJSON() }
            }
            .confirmationDialog(
                Text("领取钥匙材料？"),
                isPresented: $confirmingClaim,
                titleVisibility: .visible
            ) {
                Button("确认领取", role: .destructive) {
                    Task { await claimAll() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将用当前账号向钥匙服务登记本机身份并领取钥匙材料。此操作可能与官方设备绑定有关，原手机钥匙是否受影响未经验证。请确认登录的是拥有这辆车钥匙权限的账号，且车辆已在官方 App 开通数字钥匙。")
            }
        }
    }

    // MARK: - 状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: channel.isConnectionVerified ? "key.horizontal.fill" : "key.horizontal")
                    .font(.title2)
                    .foregroundStyle(channel.isConnectionVerified ? Color.green : accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.userStatusTitle)
                        .font(.headline)
                    Text(channel.userStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let code = channel.pairingCode, !code.isEmpty {
                VStack(spacing: 2) {
                    Text("系统配对码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(code)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .foregroundStyle(accent)
                    Text("系统弹出配对请求时输入这六位数字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            Divider()
            statusRow("当前车辆", vin.isEmpty ? "未选择" : "VIN 尾号 \(vin.suffix(4))")
            statusRow("本地配置", profile == nil ? "未保存" : "已保存（广播名 \(profile?.bleFullName ?? "")）")
            statusRow("本机钥匙", service.hasMaterial ? "已领取" : "未领取")
            statusRow("开通阶段", service.step.title)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 18))
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.subheadline)
        }
    }

    // MARK: - ① 本地配置

    private var configSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("① 本地配置")
                .font(.headline)
            Text("粘贴本车的蓝牙钥匙本地配置 JSON（VIN、广播名后缀、领料服务地址与互操作参数）。配置只保存在本机钥匙串，不上传。没有这份配置，领钥匙和连接都走不了。")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $configText)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 150)
                .padding(8)
                .background(Color.appCard, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.appStroke, lineWidth: 1))
            HStack(spacing: 10) {
                Button("保存配置") { saveConfig() }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(vin.isEmpty)
                Button("填入模板") { configText = templateJSON() }
                    .buttonStyle(.bordered)
            }
            if !configMessage.isEmpty {
                Text(configMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func templateJSON() -> String {
        let raw = metadata?.rawIdentifier ?? ""
        let suffix = raw.isEmpty ? "" : SelfKeyTarget.derivedSuffix(forRaw: raw)
        let pairType = metadata?.pairCodeType.map(String.init) ?? "null"
        let nameType = metadata?.bleNameType.map(String.init) ?? "null"
        return """
        {
          "v": 1,
          "vin": "\(vin)",
          "blePrefix": "CHR",
          "bleSuffix": "\(suffix)",
          "rssiThreshold": -78,
          "statusOffset": 8,
          "statusLength": 4,
          "appId": "",
          "companyId": "",
          "apiBase": "",
          "apiPath": "",
          "model": null,
          "keyId": null,
          "rawBLEIdentifier": \(raw.isEmpty ? "null" : "\"\(raw)\""),
          "pairCodeType": \(pairType),
          "bleNameType": \(nameType),
          "dkFingerprint": null,
          "dkParamKey": null,
          "exp": 4102444800
        }
        """
    }

    private func saveConfig() {
        guard let data = configText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DKProfile.self, from: data) else {
            configMessage = "JSON 解析失败，检查格式是否完整。"
            return
        }
        do {
            try DKProfileStore.saveLocal(decoded, expectedVIN: vin)
            refreshTick += 1
            configMessage = decoded.hasProvisioningInterop
                ? "配置已保存，领料参数齐全，可以进入第 ② 步。"
                : "配置已保存，但缺少领料参数（apiBase / appId / dkFingerprint / dkParamKey），领取时会明确报错。"
        } catch {
            configMessage = (error as? LocalizedError)?.errorDescription ?? "保存失败：\(error)"
        }
    }

    // MARK: - ② 领取钥匙

    private var claimSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("② 领取钥匙")
                .font(.headline)
            Text(service.message)
                .font(.callout)
            HStack(spacing: 10) {
                Button(service.hasMaterial ? "重新领取" : "领取钥匙") {
                    confirmingClaim = true
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(service.busy || vin.isEmpty || profile == nil)
                Button("检查状态") {
                    Task {
                        await service.syncAccount(vin: vin)
                        if service.step != .idle, service.step != .uncertain {
                            await service.queryKeyStatus(vin: vin)
                        }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(service.busy || vin.isEmpty || profile == nil)
                if service.busy { ProgressView().controlSize(.small) }
            }
        }
    }

    /// 一键走完 初始化 → 查询 → 领取（与上游「领取钥匙」一致的顺序）。
    private func claimAll() async {
        await service.syncAccount(vin: vin)
        if service.step == .idle {
            await service.initializeIdentity(vin: vin)
        }
        if service.step == .ready || service.step == .statusRead {
            await service.queryKeyStatus(vin: vin)
        }
        if service.allowsDownload {
            await service.claimKey(vin: vin)
        }
        service.loadLocalState()
    }

    // MARK: - ③ 连接车辆

    private var connectSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("③ 连接车辆（会话即解锁）")
                .font(.headline)
            Text("站在车边 2–3 米内连接。会话建立后车门可直接拉开；断开连接后恢复上锁。首次连接可能弹出系统配对请求，输入上方显示的六位配对码。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if channel.running || channel.daemonRunning {
                    Button("断开连接", role: .destructive) {
                        channel.stopDaemon()
                        channel.stop()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("连接车辆") {
                        channel.start(expectedName: expectedName, vin: vin)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(vin.isEmpty || profile == nil || !service.hasMaterial)
                }
                if channel.daemonRunning {
                    Button("关闭后台常驻") { channel.stopDaemon() }
                        .buttonStyle(.bordered)
                } else {
                    Button("后台常驻（走近自动解锁）") {
                        channel.startDaemon(expectedName: expectedName, vin: vin)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vin.isEmpty || profile == nil || !service.hasMaterial)
                }
            }
            Text("阶段：\(channel.phase.title) · \(channel.detail)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 日志

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showLog.toggle()
            } label: {
                HStack {
                    Text("连接日志").font(.headline).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: showLog ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if showLog {
                Text(channel.lines.suffix(80).joined(separator: "\n"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.appCard, in: RoundedRectangle(cornerRadius: 12))
                Text("日志可能包含车辆标识信息，分享前请先脱敏。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
