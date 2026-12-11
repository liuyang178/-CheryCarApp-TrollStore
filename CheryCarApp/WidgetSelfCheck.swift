//
//  WidgetSelfCheck.swift
//  CheryCarApp
//
//  小组件自检：在手机上直接检查小组件扩展是否被打包、是否签名、
//  系统是否已经注册它、App Group 是否可读写。
//
//  为什么需要这个：
//  桌面「添加小组件」搜不到，原因只可能出在四个环节里的某一个，
//  靠猜很容易反复折腾。这里把每个环节的实际情况直接读出来，
//  哪一环断了就一目了然。
//
//  兼容性：全部 API 限制在 iOS 14+ 可用。
//

import Foundation
import WidgetKit

/// 自检单项结果。
struct WidgetCheckItem: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let passed: Bool

    /// 结论图标。
    var symbol: String { passed ? "checkmark.circle.fill" : "xmark.circle.fill" }
}

/// 小组件自检。
enum WidgetSelfCheck {

    /// 扩展在 App 包内的相对路径。
    private static let appexPath = "PlugIns/CheryCarWidget.appex"

    /// 读扩展的 Info.plist。
    /// 打包后的 Info.plist 是二进制格式，PropertyListSerialization 两种都能读。
    private static func readAppexInfo(_ appexURL: URL) -> [String: Any]? {
        let infoURL = appexURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        else { return nil }
        return raw as? [String: Any]
    }

    /// 运行全部检查。
    /// - Parameter completion: 在主线程回调完整结果列表。
    static func run(completion: @escaping ([WidgetCheckItem]) -> Void) {
        var items: [WidgetCheckItem] = []

        let bundleURL = Bundle.main.bundleURL
        let appexURL = bundleURL.appendingPathComponent(appexPath)

        // 1. 扩展是否被打包进 PlugIns
        let appexExists = FileManager.default.fileExists(atPath: appexURL.path)
        items.append(WidgetCheckItem(
            title: "扩展已打包",
            detail: appexExists
                ? "PlugIns/CheryCarWidget.appex 存在"
                : "App 包内找不到 PlugIns/CheryCarWidget.appex —— 安装的 IPA 很可能是不含小组件的旧版本",
            passed: appexExists
        ))

        // 2. 扩展是否有签名（没有 _CodeSignature，iOS 不会注册它，桌面就搜不到）
        var signatureOK = false
        var signatureDetail = "扩展未打包，无法检查签名"
        if appexExists {
            let sigURL = appexURL.appendingPathComponent("_CodeSignature/CodeResources")
            signatureOK = FileManager.default.fileExists(atPath: sigURL.path)
            signatureDetail = signatureOK
                ? "_CodeSignature/CodeResources 存在"
                : "扩展缺少 _CodeSignature —— iOS 不会注册未签名的扩展，这就是桌面搜不到的直接原因"
        }
        items.append(WidgetCheckItem(
            title: "扩展已签名",
            detail: signatureDetail,
            passed: signatureOK
        ))

        // 3. 扩展点声明是否正确
        var extensionPointOK = false
        var extensionPointDetail = "扩展未打包，无法检查 Info.plist"
        if appexExists {
            if let plist = readAppexInfo(appexURL),
               let ext = plist["NSExtension"] as? [String: Any],
               let point = ext["NSExtensionPointIdentifier"] as? String {
                extensionPointOK = (point == "com.apple.widgetkit-extension")
                extensionPointDetail = "NSExtensionPointIdentifier = \(point)"
            } else {
                extensionPointDetail = "扩展 Info.plist 读不到 NSExtension 声明"
            }
        }
        items.append(WidgetCheckItem(
            title: "扩展点正确",
            detail: extensionPointDetail,
            passed: extensionPointOK
        ))

        // 4. 扩展显示名（桌面搜索框匹配的就是它）
        var displayNameOK = false
        var displayNameDetail = "扩展未打包，无法检查显示名"
        if appexExists {
            if let plist = readAppexInfo(appexURL) {
                let widgetName = plist["CFBundleDisplayName"] as? String ?? "（未设置）"
                let appName = Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "（未设置）"
                displayNameOK = (widgetName == appName)
                displayNameDetail = displayNameOK
                    ? "显示名「\(widgetName)」与 App 一致，搜索「\(widgetName)」即可"
                    : "扩展显示名「\(widgetName)」与 App「\(appName)」不一致 —— 桌面搜索框匹配的是扩展显示名"
            } else {
                displayNameDetail = "扩展 Info.plist 读不到 CFBundleDisplayName"
            }
        }
        items.append(WidgetCheckItem(
            title: "显示名一致",
            detail: displayNameDetail,
            passed: displayNameOK
        ))

        // 5. App Group 容器是否可用
        let container = WidgetShared.containerURL
        items.append(WidgetCheckItem(
            title: "App Group 可用",
            detail: container != nil
                ? "容器路径可读取，小组件能读到车况快照"
                : "拿不到 group.local.chery.carapp 容器 —— 小组件即使添加成功也只会显示占位文案",
            passed: container != nil
        ))

        // 6. 快照是否已经写入
        let snapshot = WidgetShared.load()
        items.append(WidgetCheckItem(
            title: "车况快照已写入",
            detail: snapshot != nil
                ? "快照存在（\(snapshot?.loggedIn == true ? "已登录" : "未登录占位")）"
                : "App Group 里还没有快照 —— 在首页下拉刷新一次车况即可写入",
            passed: snapshot != nil
        ))

        // 7. 桌面上是否已经放了这个小组件
        //    注意：getCurrentConfigurations 返回的是「用户已经添加到桌面的小组件」，
        //    不是「系统能提供的全部小组件」。所以这里只能确认有没有添加过，
        //    无法单独证明扩展是否已注册 —— 扩展是否可注册看上面第 1–4 项。
        //
        //    闭包里不能再改外面的 items（逃逸闭包捕获可变局部变量在并发检查下会报错），
        //    所以这里用 baseItems 拼出新数组。
        let baseItems = items
        WidgetCenter.shared.getCurrentConfigurations { result in
            // getCurrentConfigurations 回调的是 Result<[WidgetInfo], Error>，
            // 不是直接的数组；先解包，失败时按「桌面未添加」处理。
            let configurations = (try? result.get()) ?? []
            let kinds = configurations.map { $0.kind }
            let added = kinds.contains("CheryCarWidget")
            let addedItem = WidgetCheckItem(
                title: "桌面已添加",
                detail: added
                    ? "桌面上已有本 App 的小组件（种类：\(kinds.joined(separator: "、"))）"
                    : (configurations.isEmpty
                        ? "桌面上还没有添加过本 App 的小组件。若上面 1–4 项全部通过，直接去桌面搜索「奇瑞车控」添加即可"
                        : "桌面上已添加的种类：\(kinds.joined(separator: "、"))"),
                passed: added
            )

            DispatchQueue.main.async {
                completion(baseItems + [addedItem])
            }
        }
    }
}
