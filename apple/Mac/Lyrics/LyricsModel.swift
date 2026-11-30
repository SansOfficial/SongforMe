import Foundation
import Observation
import SongforMeKit

/// 当前这首歌的歌词和唱到哪一行；桌面歌词和全屏页都看这里
@Observable
final class LyricsModel {
    /// 显示用的歌词：粤语歌开着粤拼时，每句下面那一行是粤拼（没有翻译时那一行本来就空着）
    private(set) var lines: [LyricLine] = []
    /// 粤语歌在每句下面显示粤拼
    var cantonese = UserDefaults.standard.object(forKey: "cantoneseRoma") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(cantonese, forKey: "cantoneseRoma")
            if let song { lines = shown(cache[song.mid] ?? []) }
        }
    }
    /// 还没到第一句时为 -1
    private(set) var index = -1
    private(set) var loading = false
    /// 这份歌词属于哪首歌
    private(set) var song: Song?

    @ObservationIgnored private let hub: SourceHub
    @ObservationIgnored private unowned let player: Player
    @ObservationIgnored private var cache: [String: [LyricLine]] = [:]
    @ObservationIgnored private var watchers: Set<String> = []
    @ObservationIgnored private var ticker: Task<Void, Never>?

    init(hub: SourceHub, player: Player) {
        self.hub = hub
        self.player = player
    }

    /// 有地方在显示歌词时才去取、才跟着走
    func watch(_ who: String, _ on: Bool) {
        if on { watchers.insert(who) } else { watchers.remove(who) }
        follow()
    }

    /// 换歌、播放暂停、拖动进度之后调用
    func follow() {
        ticker?.cancel()
        guard !watchers.isEmpty else { return }
        let current = player.current?.song
        if current?.mid != song?.mid { load(current) }
        tick()
    }

    private func load(_ next: Song?) {
        song = next
        lines = shown(next.flatMap { cache[$0.mid] } ?? [])
        index = -1
        guard let next, cache[next.mid] == nil else {
            loading = false
            return
        }
        loading = true
        Task {
            var got = try? await hub.owner(of: next)?.lyrics(next)
            if let lines = got, next.language == Languages.cantonese || Cantonese.looksCantonese(lines) {
                // 第一次要读一遍读音表，放到后台做
                got = await Task.detached { Cantonese.annotate(lines) }.value
            }
            if let got { cache[next.mid] = got }
            guard song?.mid == next.mid else { return }
            lines = shown(got ?? [])
            loading = false
            follow()
        }
    }

    private func shown(_ raw: [LyricLine]) -> [LyricLine] {
        guard cantonese else { return raw }
        return raw.map { line in
            var line = line
            if let roma = line.roma { line.trans = roma }
            return line
        }
    }

    /// 定位到当前行，并在下一行开始的那一刻再来一次
    private func tick() {
        // 提前一点点换行，看起来才和声音同步
        let now = player.time + 0.25
        let at = Lyrics.index(in: lines, at: now)
        if at != index { index = at }
        guard player.playing, lines.indices.contains(at + 1) else { return }
        let wait = max(0.03, lines[at + 1].t - now)
        ticker = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { tick() }
        }
    }
}
