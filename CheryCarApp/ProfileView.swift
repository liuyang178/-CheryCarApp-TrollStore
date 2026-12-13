//
//  ProfileView.swift
//  CheryCarApp
//
//  我的：账号信息、偏好设置、诊断信息、退出登录。
//
//  刻意不提供「会话导出」：导出的 token 文件等同于车钥匙，
//  存在泄露后无法撤销的风险。会话只存 Keychain / App 私有容器。
//

import SwiftUI
import CheryVehicleSDK
import UIKit
import Photos

struct ProfileView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.appAccent) private var accent
    @Environment(\.openURL) private var openURL

    @State private var showPhotoPicker = false
    @State private var showCarStyle = false
    @State private var showLogoutConfirm = false
    @State private var showAbout = false
    @State private var showDiagnostics = false
    @State private var showNameEditor = false
    @State private var showWidgetGuide = false
    @State private var showWidgetCheck = false
    @State private var showDonate = false

    /// 项目仓库地址，「有问题联系我仓库」直接跳这里。
    private static let repositoryURL = URL(string: "https://github.com/liuyang178/-CheryCarApp-TrollStore")

    /// 版本号从 Info.plist 读取，改 project.yml 的 MARKETING_VERSION 即可，不用改代码。
    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "v\(short) (\(build))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                accountCard
                preferenceCard
                diagnosticsCard
                aboutCard
                logoutButton
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker { image in
                app.setVehiclePhoto(image)
            }
        }
        .sheet(isPresented: $showCarStyle) {
            CarStyleSheet()
                .environmentObject(app)
        }
        .sheet(isPresented: $showAbout) {
            AboutSheet()
        }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsSheet()
        }
        .sheet(isPresented: $showNameEditor) {
            VehicleNameSheet(
                current: app.displayVehicleName,
                serverName: app.vehicleName
            ) { newName in
                app.setVehicleNickname(newName)
            }
        }
        .sheet(isPresented: $showWidgetGuide) {
            WidgetGuideSheet()
        }
        .sheet(isPresented: $showWidgetCheck) {
            WidgetCheckSheet()
        }
        .sheet(isPresented: $showDonate) {
            DonateSheet()
        }
        .confirmationDialog(
            Text("退出登录"),
            isPresented: $showLogoutConfirm,
            titleVisibility: .visible
        ) {
            Button("退出登录", role: .destructive) {
                Task { await app.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新登录。本机保存的待确认命令也会一并清除。")
        }
    }

    // MARK: - 账号

    private var accountCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(icon: "car.fill", title: "已绑定车辆", value: "\(app.vehicles.count) 台")
                Divider().overlay(Color.appStroke)
                MenuRow(icon: "cpu", title: "当前平台", value: app.platformName)
                Divider().overlay(Color.appStroke)
                MenuRow(icon: "number", title: "VIN 尾号", value: app.vinTail)
            }
        }
    }

    // MARK: - 偏好

    private var preferenceCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(
                    icon: "paintpalette",
                    title: "主题皮肤",
                    value: app.theme.rawValue
                ) { cycleTheme() }

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "textformat",
                    title: "车辆名称",
                    value: app.vehicleNickname == nil ? "默认" : "已自定义"
                ) { showNameEditor = true }

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "car.side.fill",
                    title: "车模与车色",
                    value: "\(app.carModelRaw) · \(app.carColorName)"
                ) { showCarStyle = true }

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "photo",
                    title: "车辆照片",
                    value: app.vehiclePhoto == nil ? "使用内置车图" : "已自定义"
                ) { showPhotoPicker = true }

                if app.vehiclePhoto != nil {
                    Divider().overlay(Color.appStroke)
                    MenuRow(icon: "trash", title: "恢复内置车图") {
                        app.setVehiclePhoto(nil)
                    }
                }

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "square.grid.2x2",
                    title: "桌面小组件",
                    value: "使用说明"
                ) { showWidgetGuide = true }

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "questionmark.circle",
                    title: "小组件自检",
                    value: "搜不到时点这里"
                ) { showWidgetCheck = true }
            }
        }
    }

    private func cycleTheme() {
        let all = AppState.Theme.allCases
        guard let index = all.firstIndex(of: app.theme) else { return }
        app.theme = all[(index + 1) % all.count]
    }

    // MARK: - 诊断

    private var diagnosticsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(
                    icon: "doc.text.magnifyingglass",
                    title: "诊断日志",
                    value: "\(app.pendingTickets.count) 条"
                ) { showDiagnostics = true }

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "clock.arrow.circlepath",
                    title: "车况上报时间",
                    value: app.reportTime
                )

                Divider().overlay(Color.appStroke)

                MenuRow(
                    icon: "exclamationmark.bubble",
                    title: "有问题联系我仓库",
                    value: "GitHub"
                ) {
                    if let url = Self.repositoryURL { openURL(url) }
                }
            }
        }
    }

    // MARK: - 关于

    private var aboutCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(icon: "info.circle", title: "关于本 App", value: versionText) {
                    showAbout = true
                }
                Divider().overlay(Color.appStroke)
                MenuRow(icon: "shield.lefthalf.filled", title: "免责声明", value: "查看") {
                    showAbout = true
                }
                Divider().overlay(Color.appStroke)
                MenuRow(icon: "heart", title: "自愿赞赏", value: "完全自愿") {
                    showDonate = true
                }
            }
        }
    }

    private var logoutButton: some View {
        Button {
            showLogoutConfirm = true
        } label: {
            HStack {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                Text("退出登录")
            }
            .font(.subheadline)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

// MARK: - 车辆名称编辑

private struct VehicleNameSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.appAccent) private var accent

    let current: String
    let serverName: String
    let onSave: (String?) -> Void

    @State private var draft: String = ""

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 14) {
                Text("首页和车辆页显示的名称。留空保存则恢复服务端返回的名称。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField("例如：风云A8L", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .disableAutocorrection(true)

                Text("服务端名称：\(serverName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(16)
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("车辆名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        onSave(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear { draft = current }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 小组件说明

private struct WidgetGuideSheet: View {
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("怎么添加") {
                        Text("""
                        长按桌面空白处 → 左上角「+」→ 搜索「奇瑞车控」→ 选择小号或中号小组件 → 添加。
                        """)
                    }

                    section("搜不到小组件？") {
                        Text("""
                        先回到「我的」页面，点「小组件自检」。\
                        它会逐项检查扩展是否打包、是否签名、显示名是否一致，\
                        哪一环断了直接写明原因。
                        """)
                        Text("""
                        装完新版本后如果仍然搜不到，请重启一次设备（不是只锁屏）—— \
                        系统需要重新扫描新安装的扩展。
                        """)
                    }

                    section("小组件显示什么") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach([
                                "车辆名与综合续航",
                                "门锁、车窗状态",
                                "电量或油量余量",
                                "距离上次刷新的时间"
                            ], id: \.self) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("·")
                                    Text(item)
                                }
                                .font(.subheadline)
                            }
                        }
                    }

                    section("点动作按钮会怎样") {
                        Text("""
                        中号小组件底部有「锁车 / 解锁 / 空调 / 尾门」四个按钮。\
                        点击后会打开 App 并弹出确认框，你点确认后才真正发送指令 —— \
                        小组件本身不会直接控车，这是出于安全考虑。
                        """)
                    }

                    section("数据怎么更新") {
                        Text("""
                        小组件无法自己联网（它拿不到登录会话）。\
                        它显示的是 App 最近一次刷新车况时写下的快照。\
                        所以想让小组件变新，需要先打开 App 下拉刷新一次。\
                        桌面上的「N 分钟前」就是这个快照的写入时间。
                        """)
                    }

                    section("如果小组件一直空白") {
                        Text("""
                        说明 App Group 权限在你的系统上没生效。\
                        可以在本页面下拉刷新车况后重新添加小组件试试；\
                        仍然不行请到仓库反馈，我会换一种共享方式。
                        """)
                    }
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("桌面小组件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.bold())
            content()
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 照片选择

// MARK: - 车模与车色

/// 车模设置：写实车模预览 + 车漆圆球 + 朝向与缩放 + 更换车模，
/// 点选即时生效并同步到首页、车辆页和桌面小组件。
/// 用户自定义照片仍然优先；想看改色效果先在下方「恢复内置车图」。
private struct CarStyleSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.appAccent) private var accent
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 实时预览
                    VStack(spacing: 6) {
                        VehicleIllustration(
                            modelRaw: app.carModelRaw,
                            colorRGB: app.carColor.rgb,
                            flipped: app.carFlipped,
                            scale: app.carScale,
                            plateText: app.carPlate
                        )
                        .frame(height: 160)
                        .frame(maxWidth: .infinity)
                        Text("\(app.carModelRaw) · \(app.carColorName)")
                            .font(.subheadline.bold())
                        if app.vehiclePhoto != nil {
                            Text("当前首页显示的是自定义照片，恢复内置车图后才会显示这里的车模与车漆。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .background(Color.appCard, in: RoundedRectangle(cornerRadius: 18))

                    // 车漆
                    HStack {
                        Text("车漆")
                            .font(.headline)
                        Spacer()
                        Text(app.carColorName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(CarPalette.all) { option in
                                paintBall(option)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 2)
                    }

                    // 车牌号
                    Text("车牌号")
                        .font(.headline)
                    TextField("例如 京A·12345，留空不显示", text: $app.carPlate)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.allCharacters)
                        .disableAutocorrection(true)
                    Text("填好后车牌会显示在车头前方，首页、车辆页和小组件一起变。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    // 朝向与缩放
                    Text("朝向与缩放")
                        .font(.headline)
                    HStack(spacing: 10) {
                        chip(title: "0° 车头朝右", selected: !app.carFlipped) {
                            app.carFlipped = false
                        }
                        chip(title: "180° 车头朝左", selected: app.carFlipped) {
                            app.carFlipped = true
                        }
                    }
                    HStack(spacing: 12) {
                        Text("缩放 \(Int((app.carScale * 100).rounded()))%")
                            .font(.subheadline)
                            .frame(width: 86, alignment: .leading)
                        Slider(value: $app.carScale, in: 0.8...1.3, step: 0.05)
                            .accentColor(accent)
                        Button("重置") {
                            app.carScale = 1.0
                            app.carFlipped = false
                        }
                        .font(.subheadline)
                        .foregroundStyle(accent)
                    }

                    // 更换车模
                    Text("更换车模")
                        .font(.headline)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(CarModelStyle.allCases) { model in
                            modelCard(model)
                        }
                    }

                    Text("10 款 3D 视角车模图，改色为色相变换、即时生效；车牌号填好后显示在车头前方。改完首页、车辆页和桌面小组件会一起变。小组件没立刻刷新时，打开一次 App 或等几分钟即可。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("车模与车色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(selected ? accent : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 999)
                        .fill(selected ? accent.opacity(0.16) : Color.appCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999)
                        .stroke(selected ? accent : Color.appStroke, lineWidth: selected ? 1.6 : 1)
                )
        }
        .buttonStyle(.plain)
    }

    /// 车漆圆球：高光球面 + 选中蓝圈，和参考图一样的选色方式。
    private func paintBall(_ option: CarColorOption) -> some View {
        let selected = app.carColorName == option.name
        return Button {
            app.carColorName = option.name
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.85), option.color, option.color.opacity(0.75)],
                            center: UnitPoint(x: 0.32, y: 0.28),
                            startRadius: 2,
                            endRadius: 34
                        )
                    )
                    .frame(width: 52, height: 52)
                    .overlay(
                        Circle().stroke(selected ? accent : Color.appStroke, lineWidth: selected ? 2.6 : 1)
                            .padding(selected ? -4 : 0)
                    )
                Text(option.name)
                    .font(.caption)
                    .foregroundStyle(selected ? accent : .secondary)
            }
            .frame(width: 64)
        }
        .buttonStyle(.plain)
    }

    /// 车模卡片：缩略预览（跟随当前车漆）+ 名称。
    private func modelCard(_ model: CarModelStyle) -> some View {
        let selected = app.carModelRaw == model.rawValue
        return Button {
            app.carModelRaw = model.rawValue
        } label: {
            VStack(spacing: 6) {
                VehicleIllustration(modelRaw: model.rawValue, colorRGB: app.carColor.rgb)
                    .frame(height: 52)
                    .frame(maxWidth: .infinity)
                Text(model.rawValue)
                    .font(.subheadline.bold())
                    .foregroundStyle(selected ? accent : .primary)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(selected ? accent.opacity(0.12) : Color.appCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(selected ? accent : Color.appStroke, lineWidth: selected ? 1.8 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct PhotoPicker: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void
    @Environment(\.presentationMode) private var presentationMode

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = info[.originalImage] as? UIImage
            parent.completion(image)
            parent.presentationMode.wrappedValue.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.completion(nil)
            parent.presentationMode.wrappedValue.dismiss()
        }
    }
}

// MARK: - 诊断日志

private struct DiagnosticsSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if app.pendingTickets.isEmpty {
                        Text("暂无待确认命令。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(app.pendingTickets.indices, id: \.self) { index in
                            let ticket = app.pendingTickets[index]
                            VStack(alignment: .leading, spacing: 6) {
                                Text(ticket.action)
                                    .font(.subheadline.bold())
                                Text("VIN 尾号 \(String(ticket.vin.suffix(4)))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("seq：\(ticket.seq.isEmpty ? "（服务端未返回）" : ticket.seq)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("平台：\(ticket.platform == 1 ? "DTSP" : "NTSP")")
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
                            .padding(14)
                            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }

                    Text("这些命令可能已送达车辆。查询回执不会重发指令。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("诊断日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 关于与免责

// MARK: - 自愿赞赏

/// 自愿赞赏页：支付宝 / 微信二维码，可保存到相册后扫码。
/// 赞赏完全自愿，不解锁功能，不代表购买服务或车型兼容承诺。
private struct DonateSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.appAccent) private var accent

    @State private var channel = 0 // 0 支付宝，1 微信
    @State private var saveText: String?

    private var imageName: String { channel == 0 ? "DonateAlipay" : "DonateWeChat" }
    private var channelName: String { channel == 0 ? "支付宝" : "微信" }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("如果这个 App 对你有帮助，你也愿意的话，可以自愿赞赏，支持后续协议适配和测试维护。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Text("赞赏完全自愿，不解锁任何功能，不代表购买服务，也不代表任何车型兼容承诺。不赞赏也完全不影响使用。")
                        .font(.subheadline.bold())
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))

                    Picker("赞赏方式", selection: $channel) {
                        Text("支付宝").tag(0)
                        Text("微信").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: channel) { _ in saveText = nil }

                    Image(imageName)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 460)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16))

                    Button {
                        saveQRCode()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.down")
                            Text("保存\(channelName)二维码到相册")
                        }
                        .font(.subheadline.bold())
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)

                    if let saveText {
                        Text(saveText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    Text("保存后打开支付宝或微信，用「扫一扫」从相册选择这张二维码即可。也可以用另一台手机直接扫上面的码。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("自愿赞赏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func saveQRCode() {
        guard let image = UIImage(named: imageName) else {
            saveText = "二维码图片读取失败"
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    saveText = "没有相册写入权限，请在系统设置里允许后重试"
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, _ in
                DispatchQueue.main.async {
                    saveText = success ? "已保存到相册" : "保存失败，请重试"
                }
            }
        }
    }
}

private struct AboutSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.openURL) private var openURL

    private static let repositoryURL = URL(string: "https://github.com/liuyang178/-CheryCarApp-TrollStore")

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "版本 \(short) (\(build)) · 非官方客户端"
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("奇瑞车控")
                            .font(.title3.bold())
                        Text(versionText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    section("有问题联系我仓库") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("""
                            功能报错、车型不支持、界面有问题，都请到仓库提 Issue，
                            附上车况截图和平台名（NTSP / DTSP / STSP）更容易定位。
                            """)
                            if let url = Self.repositoryURL {
                                Button {
                                    openURL(url)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "link")
                                        Text("github.com/liuyang178/-CheryCarApp-TrollStore")
                                            .underline()
                                    }
                                    .font(.subheadline)
                                }
                            }
                        }
                    }

                    section("项目说明") {
                        Text("""
                        本 App 是基于 chery-cloud-sdk 的 Swift Package 封装的 iOS 客户端。
                        非官方，仅供车主本人用自己账号使用自己的车。
                        """)
                    }

                    section("自愿赞赏") {
                        Text("""
                        如果你愿意，也可以自愿赞赏，支持后续协议适配和测试维护。
                        赞赏完全自愿，不解锁功能，不代表购买服务或车型兼容承诺。
                        二维码在「我的 → 自愿赞赏」里。
                        """)
                    }

                    section("免责声明") {
                        Text("""
                        本 App 与奇瑞汽车无任何隶属或授权关系，仅为个人自用工具。
                        使用的协议参数来自公开客户端，属于逆向工程的产物，
                        奇瑞服务端随时可能调整接口导致功能失效。
                        """)
                    }

                    section("尚未实车验证的功能") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach([
                                "解锁（会真实打开车门）",
                                "关闭发动机",
                                "空调开启 / 关闭",
                                "鸣笛闪灯寻车",
                                "车辆定位（仅读取车况坐标）",
                                "电动尾门开启 / 关闭",
                                "桌面小组件（依赖 App Group 权限）"
                            ], id: \.self) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("·")
                                    Text(item)
                                }
                                .font(.subheadline)
                            }
                        }
                    }

                    section("数据与隐私") {
                        Text("""
                        账号密码与验证码从不落盘。登录会话保存在本机钥匙串
                        （钥匙串不可用时降级为 App 私有容器内的 0600 权限文件），
                        不参与 iCloud 同步，也不随备份迁移到其他设备。
                        本 App 不提供会话导出功能。
                        """)
                    }

                    section("控制安全") {
                        Text("""
                        任何情况下都不会自动重发指令。网络异常时会保留票据，
                        请先查询回执或确认车辆实际状态，不要重复点击。
                        """)
                    }
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("关于")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.bold())
            content()
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - 小组件自检

/// 桌面搜不到小组件时，先看这一页。
/// 每一项对应一个可能断掉的环节，全部通过就说明 App 侧没问题。
private struct WidgetCheckSheet: View {
    @Environment(\.presentationMode) private var presentationMode

    @State private var items: [WidgetCheckItem] = []
    @State private var checking = false
    @State private var hasRun = false

    private var failedCount: Int { items.filter { !$0.passed }.count }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !hasRun {
                        Text("正在准备自检…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
                    } else if checking {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在检查…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
                    } else {
                        summaryCard

                        ForEach(items) { item in
                            itemCard(item)
                        }

                        if failedCount > 0 {
                            adviceCard
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("小组件自检")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("重新检查") { run() }
                        .disabled(checking)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .onAppear {
                if !hasRun { run() }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func run() {
        checking = true
        hasRun = true
        WidgetSelfCheck.run { results in
            items = results
            checking = false
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(failedCount == 0 ? "全部通过" : "有 \(failedCount) 项未通过")
                .font(.headline)
                .foregroundStyle(failedCount == 0 ? Color.green : Color.appWarn)
            Text(failedCount == 0
                 ? "App 侧配置正常。回到桌面长按空白处 → 左上角「+」→ 搜索「奇瑞车控」添加即可。"
                 : "下面每一项写明了原因和解决办法。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
    }

    private func itemCard(_ item: WidgetCheckItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 18))
                .foregroundStyle(item.passed ? Color.green : Color.appWarn)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.bold())
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
    }

    private var adviceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("还是搜不到怎么办")
                .font(.subheadline.bold())
            VStack(alignment: .leading, spacing: 6) {
                ForEach([
                    "确认装的是最新构建的 IPA：TrollStore 里看版本号是否为本页显示的版本。",
                    "卸载后重装一次，让系统重新扫描扩展。",
                    "装完重启一次设备（不是只锁屏），系统才会重新注册新装的扩展。",
                    "仍不行请到仓库提 Issue，把这一页的检查结果截图附上。"
                ], id: \.self) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Text("·")
                        Text(line)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
    }
}
