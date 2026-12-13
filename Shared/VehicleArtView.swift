//
//  VehicleArtView.swift
//  CheryCarApp / CheryCarWidget 共用
//
//  内置车辆图：10 款豪车 / 超跑的写实侧面车模图（透明底 PNG，
//  放在 Shared/CarModels/，主 App 与小组件两个 target 都会打包）。
//  原图统一为金属蓝，改色靠色相旋转 + 饱和度 / 明度调整实现，
//  所以任意车色都能即时生效，轮胎和车窗的深色基本不受影响。
//  用户自定义照片仍然优先于内置车图。
//
//  兼容性：只用 iOS 15 可用的 SwiftUI API。
//

import SwiftUI
import UIKit

/// 可选豪车车模（3D 前四分之三视角图）。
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

    /// Shared/CarModels/ 下的图片文件名（不含扩展名）。
    var assetName: String {
        switch self {
        case .porsche: return "CarPorsche"
        case .lamborghini: return "CarLamborghini"
        case .ferrari: return "CarFerrari"
        case .mclaren: return "CarMcLaren"
        case .bugatti: return "CarBugatti"
        case .pagani: return "CarPagani"
        case .astonMartin: return "CarAstonMartin"
        case .bentley: return "CarBentley"
        case .rollsRoyce: return "CarRollsRoyce"
        case .koenigsegg: return "CarKoenigsegg"
        }
    }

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

/// 内置车漆表，命名参考常见车漆名。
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

/// 写实车模图 + 改色。原图车头朝右；flipped 为 true 时水平翻转（车头朝左）。
struct VehicleIllustration: View {
    var modelRaw: String?
    var colorRGB: [Double]
    var flipped: Bool = false
    var scale: Double = 1.0
    /// 自定义车牌号，显示在车头前方（车头朝右时在右下，朝左时在左下）；空串不显示。
    var plateText: String? = nil

    private var model: CarModelStyle { CarModelStyle.from(modelRaw) }

    /// 原图是金属蓝，色相约 205°，改色以此为基准旋转。
    private static let baseHueDegrees = 205.0

    private var targetRGB: [Double] {
        colorRGB.count == 3 ? colorRGB : CarPalette.all[3].rgb
    }

    /// 目标色的 HSV（h 为 0–360 度，s / v 为 0–1）。
    private var targetHSV: (h: Double, s: Double, v: Double) {
        let r = targetRGB[0], g = targetRGB[1], b = targetRGB[2]
        let mx = max(r, g, b), mn = min(r, g, b)
        let d = mx - mn
        var h = 0.0
        if d > 0.0001 {
            if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = 60 * ((b - r) / d + 2) }
            else { h = 60 * ((r - g) / d + 4) }
        }
        if h < 0 { h += 360 }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }

    /// 白 / 黑 / 银这类低饱和色不转色相，只去色 + 调明度。
    private var isNeutral: Bool { targetHSV.s < 0.12 }

    private var hueShift: Double {
        isNeutral ? 0 : targetHSV.h - Self.baseHueDegrees
    }

    private var saturationFactor: Double {
        isNeutral ? 0 : min(1.4, max(0.25, targetHSV.s / 0.75))
    }

    private var brightnessAdjust: Double {
        if isNeutral {
            return min(0.34, max(-0.38, (targetHSV.v - 0.70) * 1.1))
        }
        return (targetHSV.v - 0.72) * 0.35
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Group {
                    if let image = Self.image(named: model.assetName) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .hueRotation(.degrees(hueShift))
                            .saturation(saturationFactor)
                            .brightness(brightnessAdjust)
                    } else {
                        Image(systemName: "car.fill")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                }
                // 车头朝向只翻转车图本身，车牌文字不镜像。
                .scaleEffect(x: flipped ? -1 : 1, y: 1)
                if let plate = plateText, !plate.isEmpty {
                    Text(plate)
                        .font(.system(size: max(7, geo.size.width * 0.045), weight: .bold))
                        .foregroundColor(Color(red: 0.05, green: 0.25, blue: 0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, max(4, geo.size.width * 0.012))
                        .padding(.vertical, max(2, geo.size.width * 0.006))
                        .background(Color.white)
                        .cornerRadius(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color(red: 0.05, green: 0.25, blue: 0.75), lineWidth: 1.5)
                        )
                        .position(
                            x: geo.size.width * (flipped ? 0.28 : 0.72),
                            y: geo.size.height * 0.72
                        )
                }
            }
        }
        .scaleEffect(CGFloat(scale))
    }

    // MARK: - 图片加载（带缓存，避免每次刷新都读盘）

    private static var cache: [String: UIImage] = [:]

    private static func image(named name: String) -> UIImage? {
        if let cached = cache[name] { return cached }
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
              let image = UIImage(contentsOfFile: path) else { return nil }
        cache[name] = image
        return image
    }
}
