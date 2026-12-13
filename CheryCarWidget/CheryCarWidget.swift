//
//  CheryCarWidget.swift
//  CheryCarWidget
//
//  桌面小组件：展示车辆名、综合续航、门锁/车窗、能源余量，
//  底部四个动作（锁车 / 解锁 / 空调 / 尾门）点击跳回主 App 二次确认。
//
//  兼容性：全部 API 限制在 iOS 15 可用（不用 iOS 17 的 containerBackground）。
//

import WidgetKit
import SwiftUI
import UIKit

// MARK: - 时间线

struct VehicleEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct VehicleProvider: TimelineProvider {
    func placeholder(in context: Context) -> VehicleEntry {
        // 画廊预览用示例数据展示真实版式；真实时间线仍读 App Group 快照。
        VehicleEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (VehicleEntry) -> Void) {
        if context.isPreview {
            completion(VehicleEntry(date: Date(), snapshot: .preview))
        } else {
            completion(VehicleEntry(date: Date(), snapshot: WidgetShared.load() ?? .placeholder))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VehicleEntry>) -> Void) {
        let snapshot = WidgetShared.load() ?? .placeholder
        let entry = VehicleEntry(date: Date(), snapshot: snapshot)
        // 快照是主 App 写入的，小组件自己无法联网刷新。
        // 所以这里只保证 30 分钟后重新读一次 App Group，
        // 真正的数据更新由主 App 刷新车况后调用 WidgetCenter.reloadAllTimelines() 触发。
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - 入口

@main
struct CheryCarWidget: Widget {
    let kind = "CheryCarWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: VehicleProvider()) { entry in
            VehicleWidgetView(entry: entry)
        }
        // 显示名必须和主 App 一致（「奇瑞车控」）。
        // 桌面「添加小组件」的搜索框匹配的是这个显示名，
        // 之前叫「车辆状态」，用户搜「奇瑞车控」就什么都搜不到。
        .configurationDisplayName("奇瑞车控")
        .description("车辆状态：续航、门锁、车窗与能源余量，点击动作可跳回 App 操作。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - 视图

struct VehicleWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: VehicleEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }

    private var accent: Color {
        let rgb = snapshot.accentRGB
        guard rgb.count == 3 else { return Color(red: 0.325, green: 0.839, blue: 0.608) }
        return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    var body: some View {
        ZStack {
            // iOS 15/16 没有 containerBackground，用 ZStack 铺底色。
            Color.appWidgetBackground
            content
                .padding(14)
        }
        .widgetURL(WidgetAction.url(for: .refresh))
        .widgetContainerBackground()
    }

    @ViewBuilder
    private var content: some View {
        if !snapshot.loggedIn {
            loggedOutView
        } else if family == .systemSmall {
            smallView
        } else {
            mediumView
        }
    }

    // MARK: 未登录

    private var loggedOutView: some View {
        VStack(spacing: 6) {
            vehicleArt
            Text("请打开 App 登录")
                .font(.subheadline.bold())
            Text("奇瑞车控")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 小号

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(snapshot.vehicleName)
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            if snapshot.rangeValue.isEmpty {
                Text("暂无续航")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(snapshot.rangeValue)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(snapshot.rangeUnit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            vehicleArt
                .frame(maxWidth: .infinity, maxHeight: 52)

            Spacer(minLength: 0)

            statusLine(icon: "lock.fill", text: snapshot.doorText)
            if !snapshot.energyText.isEmpty {
                statusLine(icon: snapshot.energyIcon, text: snapshot.energyText)
            }
            Text(updatedText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: 中号

    private var mediumView: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.vehicleName)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    if snapshot.rangeValue.isEmpty {
                        Text("暂无续航")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(snapshot.rangeValue)
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Text(snapshot.rangeUnit)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    statusLine(icon: "lock.fill", text: statusSummary)
                    if !snapshot.energyText.isEmpty {
                        statusLine(icon: snapshot.energyIcon, text: snapshot.energyText)
                    }
                    if !snapshot.fuelText.isEmpty {
                        statusLine(icon: "gauge", text: "油耗 \(snapshot.fuelText)")
                    }
                }

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 6) {
                    Text(updatedText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    vehicleArt
                }
            }

            Spacer(minLength: 0)

            Divider()

            HStack(spacing: 0) {
                actionLink(.lock, icon: "lock.fill", title: "锁车")
                actionLink(.unlock, icon: "lock.open.fill", title: "解锁")
                actionLink(.air, icon: "snowflake", title: "空调")
                actionLink(.tailgate, icon: tailgateIcon, title: "尾门")
            }
        }
    }

    // MARK: 组件

    @ViewBuilder
    private var vehicleArt: some View {
        if snapshot.hasCustomPhoto,
           let data = WidgetShared.loadPhotoData(),
           let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 132, maxHeight: 62)
        } else {
            // 内置矢量车图：车型与车色跟随主 App「车模与车色」设置。
            VehicleIllustration(
                modelRaw: snapshot.carModel,
                colorRGB: snapshot.carColorRGB ?? CarPalette.all[3].rgb,
                flipped: snapshot.carFlipped ?? false,
                scale: snapshot.carScale ?? 1.0,
                plateText: snapshot.carPlate
            )
            .frame(width: 132, height: 58)
        }
    }

    private func statusLine(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(accent)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// 门锁 + 车窗合并成一行，和参考图一致。
    private var statusSummary: String {
        snapshot.windowText.isEmpty ? snapshot.doorText : "\(snapshot.doorText) · \(snapshot.windowText)"
    }

    private func actionLink(_ action: WidgetAction, icon: String, title: String) -> some View {
        Link(destination: WidgetAction.url(for: action)) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                Text(title)
                    .font(.caption2)
            }
            .foregroundStyle(accent)
            .frame(maxWidth: .infinity)
        }
    }

    /// 尾门图标。`car.side.rear.open.fill` 是 iOS 17 才有的符号，
    /// 在 iOS 15/16 上会渲染成空白，这里做运行时回退。
    private var tailgateIcon: String {
        SymbolFallback.tailgate(open: false) { UIImage(systemName: $0) != nil }
    }

    /// 快照写入时间到现在的相对描述。
    private var updatedText: String {
        let minutes = Int(Date().timeIntervalSince(snapshot.updatedAt) / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        return "\(hours / 24) 天前"
    }
}

// MARK: - 颜色

private extension Color {
    /// 小组件底色：跟随系统外观，深色近黑、浅色纯白。
    static var appWidgetBackground: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.043, green: 0.055, blue: 0.071, alpha: 1)
                : UIColor(white: 1, alpha: 1)
        })
    }
}


// MARK: - iOS 17 容器背景

private extension View {
    /// iOS 17 起小组件需要声明 containerBackground，否则系统会套默认背景与边距；
    /// iOS 15/16 没有这个 API，继续用视图里的 ZStack 铺底色。
    @ViewBuilder
    func widgetContainerBackground() -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(for: .widget) {
                Color.appWidgetBackground
            }
        } else {
            self
        }
    }
}
