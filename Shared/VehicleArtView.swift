//
//  VehicleArtView.swift
//  CheryCarApp / CheryCarWidget 共用
//
//  内置车辆图：矢量绘制的侧面车身，支持换车型（SUV / 轿车 / MPV / 皮卡）
//  和换车色。矢量图的好处是不用下载车模图片、换色即时生效，
//  首页、车辆页和小组件用的是同一套绘制，颜色永远一致。
//  用户自定义照片仍然优先于内置车图。
//
//  兼容性：只用 iOS 15 可用的 SwiftUI API。
//

import SwiftUI

/// 可选车型（侧面轮廓不同）。
enum CarModelStyle: String, CaseIterable, Identifiable {
    case suv = "SUV"
    case sedan = "轿车"
    case mpv = "MPV"
    case pickup = "皮卡"

    var id: String { rawValue }

    static func from(_ raw: String?) -> CarModelStyle {
        CarModelStyle(rawValue: raw ?? "") ?? .suv
    }
}

/// 一个车色选项。
struct CarColorOption: Identifiable, Equatable {
    let name: String
    /// RGB 分量，0–1。
    let rgb: [Double]

    var id: String { name }

    var color: Color {
        guard rgb.count == 3 else { return .gray }
        return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }
}

/// 内置车色表，命名参考常见车漆名。
enum CarPalette {
    static let all: [CarColorOption] = [
        CarColorOption(name: "冰晶白", rgb: [0.93, 0.95, 0.97]),
        CarColorOption(name: "石墨黑", rgb: [0.13, 0.14, 0.16]),
        CarColorOption(name: "极光银", rgb: [0.72, 0.75, 0.79]),
        CarColorOption(name: "星空蓝", rgb: [0.10, 0.25, 0.62]),
        CarColorOption(name: "熔岩红", rgb: [0.72, 0.10, 0.12]),
        CarColorOption(name: "石绿", rgb: [0.35, 0.55, 0.45]),
        CarColorOption(name: "逍遥紫", rgb: [0.45, 0.32, 0.62]),
        CarColorOption(name: "月牙青", rgb: [0.55, 0.78, 0.72]),
        CarColorOption(name: "曜金", rgb: [0.78, 0.62, 0.32]),
        CarColorOption(name: "东方青", rgb: [0.16, 0.42, 0.48])
    ]

    static func option(named name: String?) -> CarColorOption {
        all.first { $0.name == name } ?? all[3] // 默认星空蓝
    }
}

/// 矢量车辆侧面图。设计坐标 320×140，按实际尺寸等比缩放，车头朝右。
struct VehicleIllustration: View {
    var modelRaw: String?
    var colorRGB: [Double]

    private var model: CarModelStyle { CarModelStyle.from(modelRaw) }

    private var base: [Double] {
        colorRGB.count == 3 ? colorRGB : CarPalette.all[3].rgb
    }

    private func shade(_ factor: Double, towardWhite: Double = 0) -> Color {
        let c = base.map { min(1, max(0, $0 * factor + (1 - $0) * towardWhite)) }
        return Color(red: c[0], green: c[1], blue: c[2])
    }

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / 320, geo.size.height / 140)
            ZStack {
                shadow
                bodyShape
                windowShape
                details
                wheels
            }
            .frame(width: 320, height: 140)
            .scaleEffect(scale)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: - 车身轮廓（320×140 设计坐标）

    private var bodyPath: Path {
        var p = Path()
        switch model {
        case .suv:
            p.move(to: CGPoint(x: 16, y: 106))
            p.addLine(to: CGPoint(x: 24, y: 80))
            p.addQuadCurve(to: CGPoint(x: 48, y: 64), control: CGPoint(x: 28, y: 68))
            p.addLine(to: CGPoint(x: 80, y: 58))
            p.addLine(to: CGPoint(x: 106, y: 34))
            p.addQuadCurve(to: CGPoint(x: 128, y: 26), control: CGPoint(x: 114, y: 27))
            p.addLine(to: CGPoint(x: 206, y: 26))
            p.addQuadCurve(to: CGPoint(x: 232, y: 38), control: CGPoint(x: 222, y: 28))
            p.addLine(to: CGPoint(x: 260, y: 58))
            p.addQuadCurve(to: CGPoint(x: 300, y: 70), control: CGPoint(x: 288, y: 62))
            p.addQuadCurve(to: CGPoint(x: 306, y: 100), control: CGPoint(x: 306, y: 84))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 304, y: 110))
            p.addLine(to: CGPoint(x: 28, y: 112))
            p.addQuadCurve(to: CGPoint(x: 16, y: 106), control: CGPoint(x: 18, y: 112))
        case .sedan:
            p.move(to: CGPoint(x: 14, y: 104))
            p.addQuadCurve(to: CGPoint(x: 34, y: 82), control: CGPoint(x: 18, y: 90))
            p.addLine(to: CGPoint(x: 78, y: 74))
            p.addQuadCurve(to: CGPoint(x: 118, y: 44), control: CGPoint(x: 98, y: 56))
            p.addQuadCurve(to: CGPoint(x: 176, y: 40), control: CGPoint(x: 146, y: 38))
            p.addQuadCurve(to: CGPoint(x: 238, y: 70), control: CGPoint(x: 214, y: 50))
            p.addQuadCurve(to: CGPoint(x: 300, y: 84), control: CGPoint(x: 272, y: 74))
            p.addQuadCurve(to: CGPoint(x: 306, y: 104), control: CGPoint(x: 306, y: 94))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 304, y: 110))
            p.addLine(to: CGPoint(x: 28, y: 112))
            p.addQuadCurve(to: CGPoint(x: 14, y: 104), control: CGPoint(x: 16, y: 112))
        case .mpv:
            p.move(to: CGPoint(x: 18, y: 106))
            p.addLine(to: CGPoint(x: 22, y: 44))
            p.addQuadCurve(to: CGPoint(x: 40, y: 28), control: CGPoint(x: 26, y: 30))
            p.addLine(to: CGPoint(x: 208, y: 28))
            p.addQuadCurve(to: CGPoint(x: 244, y: 52), control: CGPoint(x: 232, y: 34))
            p.addLine(to: CGPoint(x: 272, y: 66))
            p.addQuadCurve(to: CGPoint(x: 302, y: 80), control: CGPoint(x: 294, y: 72))
            p.addQuadCurve(to: CGPoint(x: 306, y: 102), control: CGPoint(x: 306, y: 90))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 304, y: 110))
            p.addLine(to: CGPoint(x: 30, y: 112))
            p.addQuadCurve(to: CGPoint(x: 18, y: 106), control: CGPoint(x: 20, y: 112))
        case .pickup:
            p.move(to: CGPoint(x: 16, y: 106))
            p.addLine(to: CGPoint(x: 18, y: 66))
            p.addLine(to: CGPoint(x: 118, y: 66))
            p.addLine(to: CGPoint(x: 132, y: 36))
            p.addQuadCurve(to: CGPoint(x: 152, y: 30), control: CGPoint(x: 140, y: 30))
            p.addLine(to: CGPoint(x: 196, y: 30))
            p.addQuadCurve(to: CGPoint(x: 218, y: 44), control: CGPoint(x: 210, y: 32))
            p.addLine(to: CGPoint(x: 238, y: 62))
            p.addQuadCurve(to: CGPoint(x: 298, y: 72), control: CGPoint(x: 272, y: 64))
            p.addQuadCurve(to: CGPoint(x: 306, y: 100), control: CGPoint(x: 306, y: 84))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 304, y: 110))
            p.addLine(to: CGPoint(x: 28, y: 112))
            p.addQuadCurve(to: CGPoint(x: 16, y: 106), control: CGPoint(x: 18, y: 112))
        }
        p.closeSubpath()
        return p
    }

    private var windowPaths: [Path] {
        func poly(_ points: [(CGFloat, CGFloat)]) -> Path {
            var p = Path()
            guard let first = points.first else { return p }
            p.move(to: CGPoint(x: first.0, y: first.1))
            for pt in points.dropFirst() { p.addLine(to: CGPoint(x: pt.0, y: pt.1)) }
            p.closeSubpath()
            return p
        }
        switch model {
        case .suv:
            return [
                poly([(92, 56), (112, 35), (148, 33), (148, 56)]),
                poly([(156, 33), (202, 33), (226, 56), (156, 56)])
            ]
        case .sedan:
            return [
                poly([(96, 70), (122, 50), (150, 47), (150, 70)]),
                poly([(158, 47), (184, 48), (222, 70), (158, 70)])
            ]
        case .mpv:
            return [
                poly([(36, 56), (38, 38), (96, 36), (96, 56)]),
                poly([(104, 36), (160, 36), (160, 56), (104, 56)]),
                poly([(168, 36), (204, 36), (232, 56), (168, 56)])
            ]
        case .pickup:
            return [
                poly([(138, 60), (146, 38), (164, 37), (164, 60)]),
                poly([(171, 37), (194, 37), (212, 60), (171, 60)])
            ]
        }
    }

    // MARK: - 各图层

    private var shadow: some View {
        Ellipse()
            .fill(Color.black.opacity(0.28))
            .frame(width: 292, height: 18)
            .offset(x: 0, y: 56)
    }

    private var bodyShape: some View {
        bodyPath
            .fill(
                LinearGradient(
                    colors: [shade(1, towardWhite: 0.38), shade(1), shade(0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(bodyPath.stroke(shade(0.45).opacity(0.55), lineWidth: 1.6))
    }

    private var windowShape: some View {
        ZStack {
            ForEach(Array(windowPaths.enumerated()), id: \.offset) { _, path in
                path.fill(
                    LinearGradient(
                        colors: [Color(red: 0.62, green: 0.76, blue: 0.88),
                                 Color(red: 0.16, green: 0.24, blue: 0.34)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
        }
    }

    private var details: some View {
        ZStack {
            // 车门分缝与把手
            ForEach([118, 168, 218], id: \.self) { x in
                Rectangle()
                    .fill(shade(0.4).opacity(0.35))
                    .frame(width: 1.6, height: 42)
                    .offset(x: CGFloat(x) - 160, y: 22)
            }
            ForEach([132, 182], id: \.self) { x in
                Capsule()
                    .fill(shade(0.35).opacity(0.6))
                    .frame(width: 16, height: 4)
                    .offset(x: CGFloat(x) - 160, y: 2)
            }
            // 侧裙
            Capsule()
                .fill(shade(0.45).opacity(0.55))
                .frame(width: 150, height: 6)
                .offset(x: 0, y: 40)
            // 大灯（车头朝右）与尾灯
            Capsule()
                .fill(Color(red: 1, green: 0.92, blue: 0.62))
                .frame(width: 26, height: 8)
                .rotationEffect(.degrees(-8))
                .offset(x: 132, y: 8)
            Capsule()
                .fill(Color(red: 0.85, green: 0.16, blue: 0.18))
                .frame(width: 18, height: 7)
                .offset(x: -138, y: 6)
        }
    }

    private var wheels: some View {
        ZStack {
            wheel.offset(x: -88, y: 42)
            wheel.offset(x: 88, y: 42)
        }
    }

    private var wheel: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.88)).frame(width: 48, height: 48)
            Circle().fill(Color(red: 0.08, green: 0.08, blue: 0.09)).frame(width: 40, height: 40)
            Circle().fill(Color(red: 0.78, green: 0.80, blue: 0.84)).frame(width: 20, height: 20)
            Circle().fill(Color(red: 0.35, green: 0.37, blue: 0.40)).frame(width: 8, height: 8)
        }
    }
}
