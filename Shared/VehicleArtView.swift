//
//  VehicleArtView.swift
//  CheryCarApp / CheryCarWidget 共用
//
//  内置车辆图：矢量绘制的豪车 / 超跑侧面车身，10 款车模支持换车色。
//  车模为风格化示意（保时捷 911、兰博基尼、法拉利、迈凯伦、布加迪、
//  帕加尼、阿斯顿·马丁、宾利、劳斯莱斯、科尼赛克），
//  不是品牌官方车模图，也不带任何品牌标识。矢量图换色即时生效，
//  首页、车辆页和小组件用同一套绘制，颜色永远一致。
//  用户自定义照片仍然优先于内置车图。
//
//  兼容性：只用 iOS 15 可用的 SwiftUI API。
//

import SwiftUI

/// 可选豪车车模（侧面轮廓不同，风格化示意）。
enum CarModelStyle: String, CaseIterable, Identifiable {
    case porsche = "保时捷 911"
    case lamborghini = "兰博基尼"
    case ferrari = "法拉利"
    case mclaren = "迈凯伦"
    case bugatti = "布加迪"
    case pagani = "帕加尼"
    case astonMartin = "阿斯顿·马丁"
    case bentley = "宾利"
    case rollsRoyce = "劳斯莱斯"
    case koenigsegg = "科尼赛克"

    var id: String { rawValue }

    static func from(_ raw: String?) -> CarModelStyle {
        if let model = CarModelStyle(rawValue: raw ?? "") { return model }
        // 旧版本存的是 SUV / 轿车 / MPV / 皮卡，升级后映射到最接近的豪车车模。
        switch raw {
        case "轿车": return .ferrari
        case "MPV": return .bentley
        case "皮卡": return .lamborghini
        default: return .porsche
        }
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

/// 矢量豪车侧面图。设计坐标 320×140，按实际尺寸等比缩放，车头朝右。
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
                spoiler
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
        case .porsche:
            // 911：水滴形车顶、溜背到车尾、宽后轮拱、短前悬。
            p.move(to: CGPoint(x: 18, y: 102))
            p.addQuadCurve(to: CGPoint(x: 40, y: 68), control: CGPoint(x: 16, y: 80))
            p.addQuadCurve(to: CGPoint(x: 96, y: 54), control: CGPoint(x: 66, y: 58))
            p.addQuadCurve(to: CGPoint(x: 150, y: 33), control: CGPoint(x: 118, y: 36))
            p.addQuadCurve(to: CGPoint(x: 212, y: 54), control: CGPoint(x: 186, y: 34))
            p.addQuadCurve(to: CGPoint(x: 282, y: 76), control: CGPoint(x: 250, y: 62))
            p.addQuadCurve(to: CGPoint(x: 306, y: 100), control: CGPoint(x: 304, y: 88))
            p.addQuadCurve(to: CGPoint(x: 292, y: 112), control: CGPoint(x: 304, y: 110))
            p.addLine(to: CGPoint(x: 30, y: 112))
            p.addQuadCurve(to: CGPoint(x: 18, y: 102), control: CGPoint(x: 20, y: 112))
        case .lamborghini:
            // 兰博基尼：全楔形折线、尖车头、高腰线。
            p.move(to: CGPoint(x: 14, y: 104))
            p.addLine(to: CGPoint(x: 26, y: 70))
            p.addLine(to: CGPoint(x: 94, y: 60))
            p.addLine(to: CGPoint(x: 134, y: 34))
            p.addLine(to: CGPoint(x: 198, y: 34))
            p.addLine(to: CGPoint(x: 234, y: 58))
            p.addLine(to: CGPoint(x: 302, y: 80))
            p.addLine(to: CGPoint(x: 308, y: 102))
            p.addLine(to: CGPoint(x: 294, y: 112))
            p.addLine(to: CGPoint(x: 28, y: 112))
            p.addLine(to: CGPoint(x: 14, y: 104))
        case .ferrari:
            // 法拉利：长车头、座舱后置、流畅腰线。
            p.move(to: CGPoint(x: 16, y: 100))
            p.addQuadCurve(to: CGPoint(x: 44, y: 70), control: CGPoint(x: 20, y: 82))
            p.addQuadCurve(to: CGPoint(x: 88, y: 62), control: CGPoint(x: 66, y: 64))
            p.addQuadCurve(to: CGPoint(x: 128, y: 40), control: CGPoint(x: 104, y: 46))
            p.addQuadCurve(to: CGPoint(x: 182, y: 44), control: CGPoint(x: 156, y: 38))
            p.addQuadCurve(to: CGPoint(x: 248, y: 68), control: CGPoint(x: 218, y: 54))
            p.addQuadCurve(to: CGPoint(x: 306, y: 92), control: CGPoint(x: 286, y: 76))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 306, y: 106))
            p.addLine(to: CGPoint(x: 30, y: 112))
            p.addQuadCurve(to: CGPoint(x: 16, y: 100), control: CGPoint(x: 18, y: 110))
        case .mclaren:
            // 迈凯伦：水滴座舱、低趴车头、侧面大进气。
            p.move(to: CGPoint(x: 16, y: 102))
            p.addQuadCurve(to: CGPoint(x: 52, y: 66), control: CGPoint(x: 22, y: 78))
            p.addQuadCurve(to: CGPoint(x: 110, y: 44), control: CGPoint(x: 82, y: 50))
            p.addQuadCurve(to: CGPoint(x: 176, y: 42), control: CGPoint(x: 144, y: 34))
            p.addQuadCurve(to: CGPoint(x: 244, y: 66), control: CGPoint(x: 214, y: 48))
            p.addQuadCurve(to: CGPoint(x: 306, y: 94), control: CGPoint(x: 286, y: 76))
            p.addQuadCurve(to: CGPoint(x: 292, y: 112), control: CGPoint(x: 304, y: 108))
            p.addLine(to: CGPoint(x: 30, y: 112))
            p.addQuadCurve(to: CGPoint(x: 16, y: 102), control: CGPoint(x: 18, y: 112))
        case .bugatti:
            // 布加迪：饱满车身、高车顶、短而有力的车头。
            p.move(to: CGPoint(x: 18, y: 100))
            p.addQuadCurve(to: CGPoint(x: 36, y: 62), control: CGPoint(x: 18, y: 76))
            p.addQuadCurve(to: CGPoint(x: 92, y: 50), control: CGPoint(x: 60, y: 52))
            p.addQuadCurve(to: CGPoint(x: 138, y: 30), control: CGPoint(x: 112, y: 34))
            p.addQuadCurve(to: CGPoint(x: 202, y: 36), control: CGPoint(x: 172, y: 28))
            p.addQuadCurve(to: CGPoint(x: 258, y: 62), control: CGPoint(x: 234, y: 44))
            p.addQuadCurve(to: CGPoint(x: 304, y: 88), control: CGPoint(x: 290, y: 70))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 306, y: 104))
            p.addLine(to: CGPoint(x: 32, y: 112))
            p.addQuadCurve(to: CGPoint(x: 18, y: 100), control: CGPoint(x: 20, y: 110))
        case .pagani:
            // 帕加尼：泪滴座舱、长尾、夸张后扩散器。
            p.move(to: CGPoint(x: 14, y: 102))
            p.addQuadCurve(to: CGPoint(x: 34, y: 66), control: CGPoint(x: 16, y: 80))
            p.addQuadCurve(to: CGPoint(x: 92, y: 52), control: CGPoint(x: 62, y: 56))
            p.addQuadCurve(to: CGPoint(x: 140, y: 34), control: CGPoint(x: 114, y: 38))
            p.addQuadCurve(to: CGPoint(x: 196, y: 42), control: CGPoint(x: 170, y: 32))
            p.addQuadCurve(to: CGPoint(x: 258, y: 68), control: CGPoint(x: 230, y: 52))
            p.addQuadCurve(to: CGPoint(x: 306, y: 96), control: CGPoint(x: 290, y: 78))
            p.addQuadCurve(to: CGPoint(x: 292, y: 112), control: CGPoint(x: 304, y: 108))
            p.addLine(to: CGPoint(x: 28, y: 112))
            p.addQuadCurve(to: CGPoint(x: 14, y: 102), control: CGPoint(x: 16, y: 112))
        case .astonMartin:
            // 阿斯顿·马丁：优雅 GT，长车头、鸭尾、侧面鳃式通风。
            p.move(to: CGPoint(x: 16, y: 98))
            p.addQuadCurve(to: CGPoint(x: 30, y: 72), control: CGPoint(x: 18, y: 84))
            p.addQuadCurve(to: CGPoint(x: 84, y: 64), control: CGPoint(x: 56, y: 66))
            p.addQuadCurve(to: CGPoint(x: 126, y: 42), control: CGPoint(x: 102, y: 48))
            p.addQuadCurve(to: CGPoint(x: 184, y: 46), control: CGPoint(x: 154, y: 40))
            p.addQuadCurve(to: CGPoint(x: 254, y: 70), control: CGPoint(x: 222, y: 56))
            p.addQuadCurve(to: CGPoint(x: 306, y: 94), control: CGPoint(x: 288, y: 78))
            p.addQuadCurve(to: CGPoint(x: 292, y: 112), control: CGPoint(x: 304, y: 106))
            p.addLine(to: CGPoint(x: 30, y: 112))
            p.addQuadCurve(to: CGPoint(x: 16, y: 98), control: CGPoint(x: 18, y: 108))
        case .bentley:
            // 宾利：厚重双门轿跑、饱满后轮拱、直立车头。
            p.move(to: CGPoint(x: 18, y: 100))
            p.addQuadCurve(to: CGPoint(x: 34, y: 64), control: CGPoint(x: 18, y: 78))
            p.addQuadCurve(to: CGPoint(x: 88, y: 56), control: CGPoint(x: 58, y: 58))
            p.addQuadCurve(to: CGPoint(x: 130, y: 36), control: CGPoint(x: 106, y: 40))
            p.addQuadCurve(to: CGPoint(x: 196, y: 40), control: CGPoint(x: 164, y: 34))
            p.addQuadCurve(to: CGPoint(x: 254, y: 64), control: CGPoint(x: 228, y: 48))
            p.addQuadCurve(to: CGPoint(x: 304, y: 86), control: CGPoint(x: 290, y: 70))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 306, y: 102))
            p.addLine(to: CGPoint(x: 32, y: 112))
            p.addQuadCurve(to: CGPoint(x: 18, y: 100), control: CGPoint(x: 20, y: 110))
        case .rollsRoyce:
            // 劳斯莱斯：长车头、直立格栅、马车式车顶、短后悬。
            p.move(to: CGPoint(x: 18, y: 102))
            p.addLine(to: CGPoint(x: 22, y: 66))
            p.addQuadCurve(to: CGPoint(x: 72, y: 58), control: CGPoint(x: 44, y: 60))
            p.addQuadCurve(to: CGPoint(x: 112, y: 34), control: CGPoint(x: 92, y: 42))
            p.addQuadCurve(to: CGPoint(x: 184, y: 36), control: CGPoint(x: 148, y: 30))
            p.addQuadCurve(to: CGPoint(x: 228, y: 56), control: CGPoint(x: 210, y: 42))
            p.addLine(to: CGPoint(x: 286, y: 62))
            p.addQuadCurve(to: CGPoint(x: 306, y: 84), control: CGPoint(x: 302, y: 70))
            p.addLine(to: CGPoint(x: 304, y: 104))
            p.addQuadCurve(to: CGPoint(x: 292, y: 112), control: CGPoint(x: 302, y: 110))
            p.addLine(to: CGPoint(x: 32, y: 112))
            p.addQuadCurve(to: CGPoint(x: 18, y: 102), control: CGPoint(x: 20, y: 112))
        case .koenigsegg:
            // 科尼赛克：极低车身、环抱座舱、巨大尾翼（尾翼单独画）。
            p.move(to: CGPoint(x: 14, y: 104))
            p.addQuadCurve(to: CGPoint(x: 44, y: 70), control: CGPoint(x: 20, y: 84))
            p.addQuadCurve(to: CGPoint(x: 98, y: 52), control: CGPoint(x: 70, y: 58))
            p.addQuadCurve(to: CGPoint(x: 142, y: 36), control: CGPoint(x: 118, y: 40))
            p.addQuadCurve(to: CGPoint(x: 198, y: 44), control: CGPoint(x: 172, y: 34))
            p.addQuadCurve(to: CGPoint(x: 258, y: 70), control: CGPoint(x: 232, y: 54))
            p.addQuadCurve(to: CGPoint(x: 308, y: 98), control: CGPoint(x: 292, y: 80))
            p.addQuadCurve(to: CGPoint(x: 294, y: 112), control: CGPoint(x: 306, y: 108))
            p.addLine(to: CGPoint(x: 28, y: 112))
            p.addQuadCurve(to: CGPoint(x: 14, y: 104), control: CGPoint(x: 16, y: 112))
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
        case .porsche:
            return [
                poly([(104, 52), (128, 39), (152, 38), (152, 52)]),
                poly([(160, 38), (184, 40), (204, 52), (160, 52)])
            ]
        case .lamborghini:
            return [
                poly([(104, 58), (138, 39), (164, 39), (164, 58)]),
                poly([(171, 39), (194, 39), (222, 58), (171, 58)])
            ]
        case .ferrari:
            return [
                poly([(98, 60), (126, 46), (150, 45), (150, 60)]),
                poly([(157, 45), (178, 47), (206, 60), (157, 60)])
            ]
        case .mclaren:
            return [
                poly([(96, 58), (122, 44), (152, 42), (152, 58)]),
                poly([(159, 42), (184, 45), (212, 58), (159, 58)])
            ]
        case .bugatti:
            return [
                poly([(100, 50), (128, 36), (154, 35), (154, 50)]),
                poly([(161, 35), (192, 38), (220, 50), (161, 50)])
            ]
        case .pagani:
            return [
                poly([(100, 52), (128, 40), (152, 39), (152, 52)]),
                poly([(159, 39), (186, 42), (212, 52), (159, 52)])
            ]
        case .astonMartin:
            return [
                poly([(96, 62), (124, 48), (150, 47), (150, 62)]),
                poly([(157, 47), (180, 49), (208, 62), (157, 62)])
            ]
        case .bentley:
            return [
                poly([(98, 55), (126, 42), (152, 41), (152, 55)]),
                poly([(159, 41), (190, 43), (218, 55), (159, 55)])
            ]
        case .rollsRoyce:
            return [
                poly([(92, 57), (114, 40), (148, 38), (148, 57)]),
                poly([(155, 38), (182, 40), (210, 57), (155, 57)])
            ]
        case .koenigsegg:
            return [
                poly([(104, 52), (132, 41), (156, 40), (156, 52)]),
                poly([(163, 40), (190, 43), (218, 52), (163, 52)])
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

    /// 尾翼：兰博基尼 / 帕加尼 / 科尼赛克大尾翼，保时捷鸭尾小翼。
    @ViewBuilder
    private var spoiler: some View {
        switch model {
        case .lamborghini, .pagani, .koenigsegg:
            ZStack {
                Capsule()
                    .fill(shade(0.35))
                    .frame(width: model == .koenigsegg ? 76 : 62, height: 7)
                    .rotationEffect(.degrees(-7))
                    .offset(x: -126, y: model == .koenigsegg ? -30 : -22)
                Rectangle()
                    .fill(shade(0.35))
                    .frame(width: 6, height: model == .koenigsegg ? 30 : 22)
                    .offset(x: -110, y: model == .koenigsegg ? -12 : -8)
            }
        case .porsche:
            Capsule()
                .fill(shade(0.5))
                .frame(width: 44, height: 6)
                .rotationEffect(.degrees(-10))
                .offset(x: -132, y: -6)
        default:
            EmptyView()
        }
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

    /// 是否为中置 / 后置超跑（带侧面大进气）；GT 车型只有翼子板通风口。
    private var isSupercar: Bool {
        switch model {
        case .astonMartin, .bentley, .rollsRoyce: return false
        default: return true
        }
    }

    private var details: some View {
        ZStack {
            if isSupercar {
                // 侧面进气口（中置 / 后置超跑的标志）
                Capsule()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: model == .bugatti ? 30 : 44, height: 13)
                    .rotationEffect(.degrees(-6))
                    .offset(x: model == .ferrari ? -62 : -48, y: 14)
            } else {
                // GT 车型的翼子板通风口
                Capsule()
                    .fill(shade(1, towardWhite: 0.5).opacity(0.8))
                    .frame(width: 26, height: 5)
                    .offset(x: 66, y: 2)
            }

            // 布加迪标志性的 C 形侧线
            if model == .bugatti {
                Path { p in
                    p.addArc(
                        center: CGPoint(x: 158, y: 76),
                        radius: 34,
                        startAngle: .degrees(-70),
                        endAngle: .degrees(115),
                        clockwise: false
                    )
                }
                .stroke(shade(1, towardWhite: 0.55).opacity(0.85), lineWidth: 5)
            }

            // 劳斯莱斯直立格栅 / 宾利网状格栅
            if model == .rollsRoyce {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.82, green: 0.84, blue: 0.88))
                    .frame(width: 12, height: 34)
                    .offset(x: 140, y: 6)
            } else if model == .bentley {
                Ellipse()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: 14, height: 26)
                    .offset(x: 138, y: 8)
            }

            // 车门分缝与把手
            Rectangle()
                .fill(shade(0.4).opacity(0.35))
                .frame(width: 1.6, height: 44)
                .offset(x: 52, y: 20)
            Capsule()
                .fill(shade(0.35).opacity(0.6))
                .frame(width: 16, height: 4)
                .offset(x: 38, y: 0)

            // 侧裙
            Capsule()
                .fill(shade(0.4).opacity(0.6))
                .frame(width: 140, height: 6)
                .offset(x: 0, y: 40)

            // 大灯：保时捷 / 宾利圆灯，劳斯莱斯方灯，其余锐利灯带
            if model == .porsche || model == .bentley {
                Circle()
                    .fill(Color(red: 1, green: 0.94, blue: 0.70))
                    .frame(width: 15, height: 15)
                    .overlay(Circle().stroke(shade(0.4).opacity(0.6), lineWidth: 1.4))
                    .offset(x: model == .porsche ? 122 : 126, y: 6)
            } else if model == .rollsRoyce {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 1, green: 0.94, blue: 0.70))
                    .frame(width: 18, height: 10)
                    .offset(x: 124, y: 0)
            } else {
                Capsule()
                    .fill(Color(red: 1, green: 0.92, blue: 0.62))
                    .frame(width: 30, height: 7)
                    .rotationEffect(.degrees(-10))
                    .offset(x: 128, y: 8)
            }

            // 尾灯贯穿灯带
            Capsule()
                .fill(Color(red: 0.88, green: 0.14, blue: 0.18))
                .frame(width: 30, height: 6)
                .offset(x: -132, y: 2)

            // 帕加尼四出排气
            if model == .pagani {
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { _ in
                        Circle()
                            .fill(Color(red: 0.75, green: 0.77, blue: 0.80))
                            .frame(width: 6, height: 6)
                    }
                }
                .offset(x: -136, y: 36)
            }
        }
    }

    private var wheels: some View {
        ZStack {
            wheel(diameter: 52).offset(x: -88, y: 42)
            wheel(diameter: 46).offset(x: 88, y: 42)
        }
    }

    private func wheel(diameter: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.88)).frame(width: diameter + 8, height: diameter + 8)
            Circle().fill(Color(red: 0.08, green: 0.08, blue: 0.09)).frame(width: diameter, height: diameter)
            Circle()
                .stroke(Color(red: 0.78, green: 0.80, blue: 0.84), lineWidth: 4)
                .frame(width: diameter * 0.58, height: diameter * 0.58)
            Circle().fill(Color(red: 0.35, green: 0.37, blue: 0.40)).frame(width: 8, height: 8)
        }
    }
}
