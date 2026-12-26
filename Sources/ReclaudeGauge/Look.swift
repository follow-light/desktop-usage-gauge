import SwiftUI

/// IDs are persisted. Resolve the appearance per view so the gallery can show every style at once.
enum Skin: String, CaseIterable, Identifiable {
    case orbit, coast, crane, focus
    case mecha, eva, bujin, huolin
    case sakura, lavender, mint

    var id: String { rawValue }

    static func saved(in defaults: UserDefaults = .standard) -> Skin {
        defaults.string(forKey: "skin").flatMap(Skin.init(rawValue:)) ?? .mecha
    }

    var title: String {
        switch self {
        case .orbit: return "星轨夜航"
        case .coast: return "海风车站"
        case .crane: return "丹鹤听松"
        case .focus: return "静夜光环"
        case .mecha: return "白色机甲"
        case .eva: return "EVA 紫绿"
        case .bujin: return "漆黑武士"
        case .huolin: return "火麟飞 赤金"
        case .sakura: return "樱花粉"
        case .lavender: return "雷电将军"
        case .mint: return "薄荷青"
        }
    }

    var illustratedTheme: Bool {
        switch self {
        case .orbit, .coast, .crane, .focus: return false
        case .mecha, .eva, .bujin, .huolin, .sakura, .lavender, .mint: return true
        }
    }

    var hasCutCorners: Bool {
        switch self {
        case .mecha, .eva, .bujin, .huolin: return true
        default: return false
        }
    }

    var motif: String {
        switch self {
        case .orbit: return "夜航飞行员 · 分段仪表"
        case .coast: return "海边电车 · 车票"
        case .crane: return "水墨丹鹤 · 横尺"
        case .focus: return "双环 · 无插画"
        case .mecha: return "白色机甲 · 驾驶舱仪表"
        case .eva: return "初号机 · 七段时钟"
        case .bujin: return "假面骑士太狸 · 武神之刃"
        case .huolin: return "幻麟武装 · 赤金能量翼"
        case .sakura: return "樱花车窗 · 站点进度"
        case .lavender: return "原神 · 雷电将军 · 雷元素刻度"
        case .mint: return "薄荷掌机 · 像素电量"
        }
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}
