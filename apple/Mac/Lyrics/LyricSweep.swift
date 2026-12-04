import SongforMeKit
import SwiftUI

/// 正在唱的这一句：按播放进度从左到右扫亮（双色进度）。全屏、桌面、刘海歌词共用
struct SweepText: View {
    /// 已经设好字体和颜色的文字；扫过的部分就是这个颜色
    let text: Text
    /// 这句开始的时间；nil 表示显示的不是歌词（歌名、预览），不扫
    let start: Double?
    /// 下一句开始的时间；最后一句用歌曲时长
    let end: Double?
    /// 还没唱到的部分的不透明度
    var rest = 0.36
    /// 唱过的部分换成这个颜色（文字本身要是白色）；nil 就是文字原来的颜色
    var sung: Color?
    var edge: CGFloat = 20
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let start, !reduceMotion {
            // 暂停状态下拖动进度条也能及时同步
            let _ = app.player.position
            TimelineView(.animation(paused: !app.player.playing)) { _ in
                let span = max(0.05, (end ?? max(app.player.duration, start + 5)) - start)
                text.textRenderer(Sweep(progress: min(1, max(0, (app.player.time - start) / span)), edge: edge, rest: rest, sung: sung))
            }
        } else {
            text
        }
    }
}

/// 一句歌词折成几行时，按行从左到右依次扫亮，而不是几行一起扫
private struct Sweep: TextRenderer {
    let progress: Double
    let edge: CGFloat
    let rest: Double
    let sung: Color?

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let lines = Array(layout)
        var left = progress * lines.reduce(0) { $0 + $1.typographicBounds.width + edge }
        for line in lines {
            let box = line.typographicBounds.rect
            var dim = ctx
            dim.opacity = rest
            dim.draw(line)
            let x = min(left, box.width + edge)
            left -= box.width + edge
            guard x > 0 else { continue }
            var lit = ctx
            if let sung { lit.addFilter(.colorMultiply(sung)) }
            let area = CGRect(x: box.minX, y: box.minY - box.height, width: box.width, height: box.height * 3)
            lit.clipToLayer { mask in
                mask.fill(Path(area), with: .linearGradient(
                    Gradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 1)]),
                    startPoint: CGPoint(x: box.minX + x - edge, y: 0), endPoint: CGPoint(x: box.minX + x, y: 0)
                ))
            }
            lit.draw(line)
        }
    }
}

extension LyricsModel {
    /// 当前这句的起止时间，给 SweepText 用；没唱到第一句时都是 nil
    var currentSpan: (start: Double?, end: Double?) {
        guard lines.indices.contains(index) else { return (nil, nil) }
        return (lines[index].t, lines.indices.contains(index + 1) ? lines[index + 1].t : nil)
    }
}
