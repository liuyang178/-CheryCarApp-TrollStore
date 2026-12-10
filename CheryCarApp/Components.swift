//
//  Components.swift
//  CheryCarApp
//
//  三个 Tab 共用的视觉组件与主题色。
//  兼容性：全部 API 限制在 iOS 15 可用。
//

import SwiftUI
import UIKit

// MARK: - SF Symbol 兼容

/// 当前系统上某个 SF Symbol 是否真的存在。
///
/// iOS 17 才引入的符号在 iOS 15/16 上 `UIImage(systemName:)` 返回 nil，
/// SwiftUI 的 `Image(systemName:)` 会静默渲染成空白 —— 表现就是圆钮里什么都没有。
/// 所以图标名统一走 `SymbolFallback`（见 Shared/WidgetSnapshot.swift）做运行时回退。
func symbolAvailable(_ name: String) -> Bool {
    UIImage(systemName: name) != nil
}

/// 尾门图标名（自动回退到当前系统可用的符号）。
func tailgateSymbol(open: Bool) -> String {
    SymbolFallback.tailgate(open: open, isAvailable: symbolAvailable)
}

/// 寻车闪灯图标名（自动回退）。
func beaconSymbol() -> String {
    SymbolFallback.beacon(isAvailable: symbolAvailable)
}

/// 座椅加热图标名（自动回退）。
func seatHeatingSymbol() -> String {
    SymbolFallback.seatHeating(isAvailable: symbolAvailable)
}

/// 座椅通风图标名（自动回退）。
func seatVentilationSymbol() -> String {
    SymbolFallback.seatVentilation(isAvailable: symbolAvailable)
}

// MARK: - 主题色

extension Color {
    /// 外观感知颜色：深色外观取 dark，浅色外观取 light。
    /// 白色主题只要把 App 切到浅色外观，整套背景/卡片/描边/次要文字就自动变浅，
    /// 不需要改任何视图代码。
    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    /// 页面底色：深色近黑，浅色为浅灰白。
    static let appBackground = adaptive(
        dark: UIColor(red: 0.043, green: 0.055, blue: 0.071, alpha: 1),
        light: UIColor(red: 0.949, green: 0.953, blue: 0.969, alpha: 1)
    )
    /// 卡片底色：深色为深灰蓝，浅色为纯白。
    static let appCard = adaptive(
        dark: UIColor(red: 0.098, green: 0.118, blue: 0.145, alpha: 1),
        light: UIColor(red: 1, green: 1, blue: 1, alpha: 1)
    )
    /// 分隔线 / 进度条底槽。
    static let appStroke = adaptive(
        dark: UIColor(white: 1, alpha: 0.08),
        light: UIColor(white: 0, alpha: 0.08)
    )
    /// 次要文字与未激活图标。
    static let appSubtle = adaptive(
        dark: UIColor(red: 0.620, green: 0.667, blue: 0.722, alpha: 1),
        light: UIColor(red: 0.400, green: 0.435, blue: 0.502, alpha: 1)
    )
    static let appWarn = Color(red: 0.961, green: 0.620, blue: 0.043)
}

// MARK: - 底部 TabBar

struct AppTabBar: View {
    @EnvironmentObject private var app: AppState

    private let items: [(AppState.Tab, String, String)] = [
        (.home, "首页", "house.fill"),
        (.vehicle, "车辆", "car.fill"),
        (.profile, "我的", "person.fill")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0.rawValue) { item in
                let selected = app.tab == item.0
                Button {
                    app.tab = item.0
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.2)
                            .font(.system(size: 20, weight: selected ? .semibold : .regular))
                        Text(item.1)
                            .font(.caption2)
                    }
                    .foregroundStyle(selected ? app.theme.accent : Color.appSubtle)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 18)
                            .fill(selected ? app.theme.accent.opacity(0.14) : Color.clear)
                            .padding(.horizontal, 12)
                    )
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(Color.appCard.ignoresSafeArea(edges: .bottom))
    }
}

// MARK: - 状态胶囊

struct StatusPill: View {
    @Environment(\.appAccent) private var accent
    let icon: String
    let text: String
    var active: Bool = false
    var tint: Color = .appSubtle

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
            Text(text)
                .font(.caption)
        }
        .foregroundStyle(active ? tint : Color.appSubtle)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(active ? tint.opacity(0.14) : Color.appCard)
        )
    }
}

// MARK: - 卡片容器

struct Card<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(16)
            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 18))
    }
}

// MARK: - 区块标题

struct SectionHeader: View {
    @Environment(\.appAccent) private var accent
    let title: String
    var trailing: String?
    var onTap: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: 3, height: 16)
            Text(title)
                .font(.subheadline.bold())
            Spacer()
            if let trailing {
                if let onTap {
                    Button(action: onTap) {
                        HStack(spacing: 4) {
                            Text(trailing)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    Text(trailing)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 圆形控制按钮（首页快捷控制）

struct RoundControl: View {
    @Environment(\.appAccent) private var accent
    let icon: String
    let title: String
    let state: String
    var active: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(active ? accent.opacity(0.18) : Color.appBackground)
                        .frame(width: 56, height: 56)
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(active ? accent : Color.appSubtle)
                }
                // 横向滑动时每个圆钮只有约 1/4 屏宽，
                // 4 个字的标题（如「座椅加热」）在窄屏上必须压成一行，否则会撑高整行。
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(state)
                    .font(.caption2)
                    .foregroundStyle(active ? accent : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 入口卡（车辆页 2×2）

struct EntryTile: View {
    @Environment(\.appAccent) private var accent
    let icon: String
    let title: String
    let value: String
    var action: (() -> Void)?

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(accent.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: icon)
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }
}

// MARK: - 键值行

struct InfoRow: View {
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

// MARK: - 列表行（我的页）

struct MenuRow: View {
    @Environment(\.appAccent) private var accent
    let icon: String
    let title: String
    var value: String?
    var action: (() -> Void)?

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(accent.opacity(0.12))
                        .frame(width: 34, height: 34)
                    Image(systemName: icon)
                        .font(.system(size: 15))
                        .foregroundStyle(accent)
                }
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let value {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 11)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }
}

// MARK: - 主题强调色

/// 主题强调色通过 Environment 传递，这样切换皮肤时所有组件自动跟随，
/// 不需要每个视图都持有 AppState。
private struct AccentColorKey: EnvironmentKey {
    static let defaultValue: Color = AppState.Theme.iceBlue.accent
}

extension EnvironmentValues {
    var appAccent: Color {
        get { self[AccentColorKey.self] }
        set { self[AccentColorKey.self] = newValue }
    }
}

/// 便捷访问当前主题强调色。
extension Color {
    /// 在视图内请改用 `@Environment(\.appAccent)`，这个静态值只作为兜底。
    static var appAccent: Color { AppState.Theme.iceBlue.accent }
}
