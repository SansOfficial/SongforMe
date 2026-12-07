import AppKit
import SwiftUI

/// 外观：浅色、深色、跟随系统
enum Appearance: String, CaseIterable {
    case light, dark, system

    var title: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .system: "跟随系统"
        }
    }

    static var current: Appearance {
        get { Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .light }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "appearance")
            newValue.apply()
        }
    }

    func apply() {
        NSApp.appearance = switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}

/// 配色：主题色、内容区的底色和封面占位色一起换。浅色、深色各一份
enum Palette: String, CaseIterable {
    case blue, mint, sunset, sakura, violet

    var title: String {
        switch self {
        case .blue: "靛蓝"
        case .mint: "薄荷"
        case .sunset: "日落"
        case .sakura: "樱花"
        case .violet: "暮紫"
        }
    }

    /// (浅色, 深色)。浅色的主题色要能在白底上当文字看清，深色的要能在深底上看清
    var accent: (UInt32, UInt32) {
        switch self {
        case .blue: (0x4058D6, 0x8AA4FF)
        case .mint: (0x1A8268, 0x5ED3AE)
        case .sunset: (0xC4531E, 0xFF9B63)
        case .sakura: (0xC63A6C, 0xFF8DB4)
        case .violet: (0x7148D0, 0xB39BFF)
        }
    }

    var sheet: (UInt32, UInt32) {
        switch self {
        case .blue: (0xFFFFFF, 0x15181E)
        case .mint: (0xFBFDFC, 0x131A18)
        case .sunset: (0xFFFCFA, 0x1B1714)
        case .sakura: (0xFFFBFC, 0x1B1518)
        case .violet: (0xFCFBFF, 0x17151E)
        }
    }

    var coverFill: (UInt32, UInt32) {
        switch self {
        case .blue: (0xDFE5F0, 0x2A3042)
        case .mint: (0xDAEAE4, 0x24342F)
        case .sunset: (0xF1E3D9, 0x3A2D25)
        case .sakura: (0xF2DFE6, 0x392630)
        case .violet: (0xE5DFF4, 0x2E2841)
        }
    }

    static var current: Palette {
        get { Look.shared.palette }
        set { Look.shared.palette = newValue }
    }
}

/// 当前配色放在一个可观察的对象里：界面读 Theme.accent 时就记下了依赖，换配色时自动重画，不用重建窗口
@Observable
final class Look {
    static let shared = Look()
    var palette: Palette { didSet { UserDefaults.standard.set(palette.rawValue, forKey: "palette") } }
    private init() { palette = Palette(rawValue: UserDefaults.standard.string(forKey: "palette") ?? "") ?? .blue }
}

enum Theme {
    static var accent: Color { dynamic(Palette.current.accent) }
    static let heart = dynamic((0xE0426B, 0xFF7A93))
    static var sheet: Color { dynamic(Palette.current.sheet) }
    static var coverFill: Color { dynamic(Palette.current.coverFill) }
    /// 设置里给每套配色画的小圆点
    static func swatch(_ p: Palette) -> Color { dynamic(p.accent) }
    /// 深色底上的主题色，不管浅色还是深色外观；桌面歌词这种浮在壁纸上的用它
    static var glow: Color { Color(nsColor: color(Palette.current.accent.1)) }

    private static func dynamic(_ pair: (UInt32, UInt32)) -> Color {
        let (light, dark) = pair
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }

    private nonisolated static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

func clock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return "\(s / 60):\(s % 60 < 10 ? "0" : "")\(s % 60)"
}
