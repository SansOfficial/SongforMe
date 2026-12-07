import AppKit
import CoreImage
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

/// 主题：配色、字体、图标画法和程序坞图标一起换。颜色浅色、深色各一份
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

    /// 设置里选中时的说明
    var blurb: String {
        switch self {
        case .blue: "靛蓝：原来的样子，系统字体、线条图标"
        case .mint: "薄荷：清爽的绿，圆体字、叶子和实心图标"
        case .sunset: "日落：暖橙，衬线字、落日和实心图标"
        case .sakura: "樱花：柔和的粉，圆体字、花朵和实心图标"
        case .violet: "暮紫：夜里的紫，系统字体、月亮和实心图标"
        }
    }

    var font: Font.Design {
        switch self {
        case .blue, .violet: .default
        case .mint, .sakura: .rounded
        case .sunset: .serif
        }
    }

    /// 侧边栏三个入口的图标：为你推荐、我喜欢、最近播放
    var nav: (reco: String, liked: String, recent: String) {
        switch self {
        case .blue: ("sparkles", "heart", "clock")
        case .mint: ("leaf.fill", "heart.fill", "clock.fill")
        case .sunset: ("sun.horizon.fill", "heart.fill", "clock.fill")
        case .sakura: ("camera.macro", "heart.fill", "clock.fill")
        case .violet: ("moon.stars.fill", "heart.fill", "clock.fill")
        }
    }

    /// 单色线条，或者主体实、辅助部分淡的双色
    var symbols: SymbolRenderingMode { self == .blue ? .monochrome : .hierarchical }

    /// 程序坞图标的两种颜色：暗部（底色）和中间调（光环、声波）；靛蓝用原图
    var icon: (UInt32, UInt32)? {
        switch self {
        case .blue: nil
        case .mint: (0x0B2E26, 0x5ED3AE)
        case .sunset: (0x3A1608, 0xFF9B63)
        case .sakura: (0x3A0E20, 0xFF8DB4)
        case .violet: (0x1D1240, 0xB39BFF)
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
    var palette: Palette {
        didSet {
            UserDefaults.standard.set(palette.rawValue, forKey: "palette")
            applyIcon()
        }
    }
    private init() { palette = Palette(rawValue: UserDefaults.standard.string(forKey: "palette") ?? "") ?? .blue }

    /// 程序坞里的图标换成这个主题的颜色。只改运行时的图标，应用包本身不动（改了签名就对不上）
    func applyIcon() {
        guard let (deep, mid) = palette.icon else {
            NSApp.applicationIconImage = nil
            return
        }
        // 从应用包取原图：NSApp 的图标可能已经是上一次染过色的
        var box = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        guard let base = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath).cgImage(forProposedRect: &box, context: nil, hints: nil),
            let cg = Self.tint(base, deep, mid)
        else { return }
        NSApp.applicationIconImage = NSImage(cgImage: cg, size: NSSize(width: 1024, height: 1024))
    }

    /// 把灰度图标按亮度映射成 黑 → 暗部 → 主题色 → 白 的渐变，造型和高光都留着
    private static func tint(_ icon: CGImage, _ deep: UInt32, _ mid: UInt32) -> CGImage? {
        func rgb(_ h: UInt32) -> [Double] { [Double(h >> 16 & 255) / 255, Double(h >> 8 & 255) / 255, Double(h & 255) / 255] }
        func mix(_ a: [Double], _ b: [Double], _ t: Double) -> [Double] { zip(a, b).map { $0 + ($1 - $0) * t } }
        let w = 256
        guard let ramp = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        for x in 0..<w {
            let t = Double(x) / Double(w - 1)
            // 最暗的一截留黑：图标外圈的投影是半透明黑，染成底色会在边上泛一圈色
            let c = t < 0.04 ? mix([0, 0, 0], rgb(deep), t / 0.04) : t < 0.55 ? mix(rgb(deep), rgb(mid), (t - 0.04) / 0.51) : mix(rgb(mid), [1, 1, 1], (t - 0.55) / 0.45)
            ramp.setColor(NSColor(deviceRed: c[0], green: c[1], blue: c[2], alpha: 1), atX: x, y: 0)
        }
        guard let gradient = CIImage(bitmapImageRep: ramp) else { return nil }
        let source = CIImage(cgImage: icon)
        let mapped = source.applyingFilter("CIPhotoEffectMono").applyingFilter("CIColorMap", parameters: ["inputGradientImage": gradient])
        return CIContext().createCGImage(mapped, from: source.extent)
    }
}

extension View {
    /// 每个窗口的根上都加：主题色、字体风格、图标画法跟着主题走
    func themed() -> some View { Themed(root: self) }
}

/// 包一层视图，在自己的 body 里读主题，换主题时这一层会重画（直接在 NSHostingView 创建时读就不会跟着变）
private struct Themed<Root: View>: View {
    let root: Root

    var body: some View {
        let p = Look.shared.palette
        root
            .tint(Theme.accent)
            .fontDesign(p.font)
            .symbolRenderingMode(p.symbols)
    }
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
