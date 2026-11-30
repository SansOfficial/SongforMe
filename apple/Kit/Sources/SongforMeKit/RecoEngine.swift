import Foundation

// 推荐算法本体：纯函数，不碰网络和数据库，方便单独测试和改。
//
// 思路分四步：
//   1. 喜爱度：由“我喜欢 / 自建歌单 / 导入歌单”+ 播放器记录的行为（听完 / 连续早切 / 不喜欢 / 听腻了）算出每首歌的分
//   2. 口味画像：按喜爱度加权统计语种、流派、年代、语种×年代组合、专辑、歌手的分布
//   3. 候选打分：每首候选歌带着“它是怎么被找到的”证据，结合画像、热门度折减、短期会话意图和可调权重打分；
//      推荐出去的歌后来被喜欢还是被嫌弃，会反过来调整当初找到它的那个歌单 / 相似列表的可信度
//   4. 选歌：过滤、去重、限制同一歌手数量，按“探索”分好陌生歌手和熟悉歌手的名额，并用轻量级多样性重排，再混入一定比例的熟歌
//
// 改动前后用 Tests/SongforMeKitTests/RecoEvalTests.swift 在真实曲库的拷贝上比一比。

public struct RecoSettings: Codable, Hashable, Sendable {
    /// 每批推荐多少首
    public var batchSize = 30
    /// 每批新歌里留给没怎么听过的歌手的比例：0 = 只要熟悉的歌手，1 = 尽量推没听过的歌手
    public var exploration = 0.5
    /// 0 = 不在乎新旧，1 = 明显偏向新发行的歌
    public var freshness = 0.2
    /// 0 = 偏向大众热门，1 = 偏向冷门
    public var obscurity = 0.5
    /// 0 = 不管我平时听什么语种 / 流派 / 年代，1 = 严格贴合
    public var tasteMatch = 0.6
    /// 每批里有多大比例是“已经喜欢、但很久没听”的熟歌，0~0.5
    public var familiarRatio = 0.2
    /// 同一歌手每批最多几首
    public var maxPerArtist = 2
    /// 只推这些语种（编号见 Languages）；nil 表示不限
    public var languages: [Int]?
    /// 推荐过的歌多少天内不再重复出现
    public var repeatCooldownDays = 14

    public init() {}

    /// 存下来的设置可能是旧版本的，缺的项用默认值
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RecoSettings()
        batchSize = try c.decodeIfPresent(Int.self, forKey: .batchSize) ?? d.batchSize
        exploration = try c.decodeIfPresent(Double.self, forKey: .exploration) ?? d.exploration
        freshness = try c.decodeIfPresent(Double.self, forKey: .freshness) ?? d.freshness
        obscurity = try c.decodeIfPresent(Double.self, forKey: .obscurity) ?? d.obscurity
        tasteMatch = try c.decodeIfPresent(Double.self, forKey: .tasteMatch) ?? d.tasteMatch
        familiarRatio = try c.decodeIfPresent(Double.self, forKey: .familiarRatio) ?? d.familiarRatio
        maxPerArtist = try c.decodeIfPresent(Int.self, forKey: .maxPerArtist) ?? d.maxPerArtist
        languages = try c.decodeIfPresent([Int].self, forKey: .languages) ?? d.languages
        repeatCooldownDays = try c.decodeIfPresent(Int.self, forKey: .repeatCooldownDays) ?? d.repeatCooldownDays
    }
}

public struct SongAffinity: Sendable {
    /// >0 表示喜欢，可作为种子；<0 表示不喜欢
    public var score = 0.0
    /// 明确点了不喜欢：永不推荐
    public var blocked = false
    /// 听腻了：在这个时间之前不推荐
    public var coolUntil = 0.0
    public var lastPlayed = 0.0
    public var plays = 0
}

public struct TasteProfile: Sendable {
    public var language: [Int: Double] = [:]
    public var genre: [Int: Double] = [:]
    public var decade: [Int: Double] = [:]
    /// 语种×年代组合（"\(language)|\(decade)"）→ 权重（已归一化）
    public var langDecade: [String: Double] = [:]
    /// 专辑 mid → 权重（已归一化）
    public var album: [String: Double] = [:]
    /// 歌手（Singer.key）→ 权重（已归一化，最喜欢的歌手为 1）
    public var artist: [String: Double] = [:]
    /// 被明确讨厌的歌手（Singer.key）→ 惩罚强度 0~1
    public var artistDislike: [String: Double] = [:]
    public var seedCount = 0
}

public struct Recommendation: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case new, familiar
    }

    public var song: Song
    public var score: Double
    public var kind: Kind
    public var id: String { song.mid }

    public init(song: Song, score: Double, kind: Kind) {
        self.song = song
        self.score = score
        self.kind = kind
    }
}

public struct RecoInput {
    public var songs: [String: Song]
    /// 有先后顺序，不重复
    public var likedMids: [String]
    /// 按歌单来源区分的种子权重（我喜欢 > 自建歌单 > 导入歌单）；未指定时默认 1.0
    public var seedWeights: [String: Double] = [:]
    /// 仅来自手动导入歌单的歌（没实际听过时不进熟歌回放通道）
    public var importedMids: Set<String> = []
    public var events: [PlayEvent]
    public var evidence: [Evidence]
    /// 公开歌单的真实歌曲总数（比截断后的采样数更准确）
    public var playlistSizes: [String: Int] = [:]
    /// 最近推荐过的歌 mid → 上次推荐时间
    public var recentlyRecommended: [String: Double]
    public var settings: RecoSettings
    public var now: Double
    /// 传入固定的随机源可以让结果可复现（测试用）
    public var random: RandomSource
    /// 现在放得了的歌才推荐（比如它的音源已经退出登录就不推）
    public var playable: (Song) -> Bool = { _ in true }
    /// 这些歌即使刚推荐过也照样参与（重排当前这一批时用）
    public var keep: Set<String> = []
    /// 当前这一批里已经播过的歌（重排剩余部分时延续同歌手上限、去重和探索名额）
    public var playedInBatch: [Song] = []
    /// 给了就按歌算固定的随机扰动：同一批推荐重排时，没受影响的歌名次不乱跳
    public var seed: UInt64?
    var tuning = RecoTuning()

    public init(
        songs: [String: Song], likedMids: [String], events: [PlayEvent], evidence: [Evidence], recentlyRecommended: [String: Double] = [:],
        settings: RecoSettings, now: Double, random: @escaping RandomSource = { .random(in: 0..<1) }
    ) {
        self.songs = songs
        self.likedMids = likedMids
        self.events = events
        self.evidence = evidence
        self.recentlyRecommended = recentlyRecommended
        self.settings = settings
        self.now = now
        self.random = random
    }
}

/// 算法内部的几个系数，平时不用动；离线评估时拿来对比各项改动的效果
struct RecoTuning: Sendable {
    /// 按推荐出去的歌的结果调整每个歌单 / 相似列表的可信度
    var reliability = true
    /// 用名额而不是加分来实现“探索”
    var quota = true
    /// 名额模式下熟悉歌手的加分
    var artistWeight = 0.6
    /// 熟悉程度低于这个值算陌生歌手
    var unknownBelow = 0.2
    /// 口味里语种、流派、年代各占多少
    var language = 0.5, genre = 0.1, decade = 0.4
    /// 很少听的特殊版本扣多少分
    var version = 0.4
    /// 一个公开歌单对一首歌只算一票（以前里面有几首你喜欢的歌就算几票，几百首的热歌合集能把整张单子顶上来），
    /// 而且歌单越大这一票越轻
    var listVote = true
    /// 不超过这么多首的歌单，这一票算满
    var listFull = 100.0
    /// 陌生歌手的推荐总被嫌弃时，自动少给陌生歌手名额
    var adaptExplore = true
    /// 挑陌生歌手时，被越多公开歌单收录的（成名歌手）越靠前，少挑只火了一首的网络歌
    var depth = 0.3
    /// 连续切歌惩罚曲线 + 搜索主动听完加权 + 避免本地喜欢双倍计分
    var continuousSkip = true
    /// 修复探索自适应里的幸存者偏差，并引入时间衰减
    var fixExploreBias = true
    /// 来源靠谱度仅归因推荐反馈、排除种子自归因并做时间衰减
    var causalReliability = true
    /// 给反馈样本很少的新来源一点探索加成（UCB 思想）
    var ucbExplore = 0.08
    /// 协同过滤热门度温和折减（本地小候选池下默认关闭，避免误伤多歌单共同印证的好歌）
    var itemIUF = 0.0
    /// 语种×年代交叉口味（在真实曲库消融中会稀释主语种/年代权重，默认关闭，留作离线实验开关）
    var crossTaste = false
    /// 同一张专辑里已有喜欢的歌时给同专辑曲目的加分（默认关闭，留作离线实验开关）
    var albumWeight = 0.0
    /// 缺失的元数据不按 0 分惩罚（在真实曲库上缺失元数据的往往是低质翻唱/非正式发行，默认关闭）
    var missingNeutral = false
    /// 最近 30 分钟内的推荐反馈实时影响当前会话剩余候选
    var sessionBoost = true
    /// 选歌阶段轻量级多样性重排（避免同专辑、同歌单或同歌手扎堆）
    var diversify = true

    /// 最早的基线算法
    static let baseline = RecoTuning(
        reliability: false, quota: false, language: 0.5, genre: 0.25, decade: 0.25, version: 0, listVote: false, adaptExplore: false, depth: 0,
        continuousSkip: false, fixExploreBias: false, causalReliability: false, ucbExplore: 0, itemIUF: 0, crossTaste: false, albumWeight: 0,
        missingNeutral: false, sessionBoost: false, diversify: false
    )

    /// 上一版算法（用于和本轮优化做离线对比）
    static let previous = RecoTuning(
        continuousSkip: false, fixExploreBias: false, causalReliability: false, ucbExplore: 0, itemIUF: 0, crossTaste: false, albumWeight: 0,
        missingNeutral: false, sessionBoost: false, diversify: false
    )
}

public struct RecoResult: Sendable {
    public var items: [Recommendation]
    public var profile: TasteProfile
    /// 过滤前的候选总数，候选池太小时需要扩充
    public var candidateCount: Int
    /// 过滤后可供本批挑选的新歌候选余量
    public var eligibleCount: Int
}

public enum RecoEngine {
    static let day = 86_400_000.0
    /// 行为的影响随时间减半的周期
    static let halfLifeDays = 180.0
    /// “听腻了”之后多久不再出现
    static let tiredCooldownDays = 45.0
    /// 短期会话意图窗口（30 分钟）
    static let sessionWindowMs = 30.0 * 60.0 * 1000.0
    /// 播放不到这个比例就切歌，算作负反馈
    public static let earlySkipRatio = 0.3

    /// 早切负反馈强度：越早切扣得越狠，临近阈值则很轻
    static func earlySkipPenalty(_ ratio: Double, continuous: Bool) -> Double {
        guard continuous else { return 0.4 }
        let clamped = max(0, min(earlySkipRatio, ratio))
        return 0.6 - 0.45 * (clamped / earlySkipRatio)
    }

    /// 第 1 步：每首歌的喜爱度
    public static func affinity(
        likedMids: [String], events: [PlayEvent], now: Double,
        seedWeights: [String: Double] = [:], continuousSkip: Bool = true
    ) -> OrderedMap<String, SongAffinity> {
        var out = OrderedMap<String, SongAffinity>()
        var hasLikeBonus: Set<String> = []
        for mid in likedMids {
            let w = seedWeights[mid] ?? 1.0
            out[mid, default: SongAffinity()].score += w
            hasLikeBonus.insert(mid)
        }

        for e in events.sorted(by: { $0.ts < $1.ts }) {
            let w = pow(0.5, max(0, now - e.ts) / (halfLifeDays * day))
            var a = out[e.mid, default: SongAffinity()]
            switch e.type {
            case .play:
                a.plays += 1
                a.lastPlayed = max(a.lastPlayed, e.ts)
            case .complete:
                // 主动搜索并完整听完代表很强的正向意图
                let gain = (continuousSkip && e.source == .search) ? 0.45 : 0.3
                a.score += gain * w
            case .skip:
                // 只有推荐队列里的早切才算负反馈；在自己的歌单里翻找时切歌不代表不喜欢
                if e.ratio < earlySkipRatio, e.source == .reco {
                    a.score -= earlySkipPenalty(e.ratio, continuous: continuousSkip) * w
                }
            case .like:
                if a.blocked {
                    a.blocked = false
                    a.score = max(0, a.score)
                }
                if continuousSkip {
                    // 已经在 likedMids 里算过一次基础分，不再重复加分
                    if !hasLikeBonus.contains(e.mid) {
                        a.score += 1
                        hasLikeBonus.insert(e.mid)
                    }
                } else {
                    a.score += 1
                }
            case .unlike:
                if continuousSkip {
                    // 取消喜欢只撤销原本的喜欢加分，不直接打成“讨厌”
                    if hasLikeBonus.contains(e.mid) {
                        a.score -= (seedWeights[e.mid] ?? 1.0)
                        hasLikeBonus.remove(e.mid)
                    }
                } else {
                    a.score -= 1
                }
            case .dislike:
                a.blocked = true
                a.score -= 2
                hasLikeBonus.remove(e.mid)
            case .tired:
                a.coolUntil = max(a.coolUntil, e.ts + tiredCooldownDays * day)
            }
            out[e.mid, default: SongAffinity()] = a
        }
        out.updateEach { $0.score = max(-3, min(3, $0.score)) }
        return out
    }

    static func decade(of publishTime: String) -> Int? {
        guard let year = Int(publishTime.prefix(4)), year > 1900 else { return nil }
        return year / 10 * 10
    }

    static func langDecadeKey(_ song: Song) -> String? {
        guard song.language >= 0, let d = decade(of: song.publishTime) else { return nil }
        return "\(song.language)|\(d)"
    }

    /// 发行日期的毫秒时间戳（按 UTC 零点）
    static func published(_ text: String) -> Double? {
        let parts = text.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), (1...12).contains(m), (1...31).contains(d) else { return nil }
        // 公历日期换算成距 1970-01-01 的天数
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Double(era * 146_097 + doe - 719_468) * day
    }

    private static func normalized<K>(_ m: [K: Double]) -> [K: Double] {
        let top = m.values.max() ?? 0
        return top > 0 ? m.mapValues { $0 / top } : [:]
    }

    /// 第 2 步：口味画像
    public static func profile(songs: [String: Song], affinity: OrderedMap<String, SongAffinity>) -> TasteProfile {
        var p = TasteProfile()
        var artist: [String: Double] = [:]
        var album: [String: Double] = [:]
        var disliked: [String: Double] = [:]
        for (mid, a) in affinity.pairs {
            guard let s = songs[mid] else { continue }
            if a.score > 0 {
                p.seedCount += 1
                if s.language >= 0 { p.language[s.language, default: 0] += a.score }
                // genre == 0 往往表示数据源未提供流派信息，不计入流派分布
                if s.genre > 0 { p.genre[s.genre, default: 0] += a.score }
                if let d = decade(of: s.publishTime) {
                    p.decade[d, default: 0] += a.score
                    if s.language >= 0 { p.langDecade["\(s.language)|\(d)", default: 0] += a.score }
                }
                if !s.albumMid.isEmpty { album[s.albumMid, default: 0] += a.score }
                for sg in s.singers { artist[sg.key, default: 0] += a.score }
            } else if a.score < 0 {
                for sg in s.singers { disliked[sg.key, default: 0] -= a.score }
            }
        }
        for (k, v) in disliked {
            // 同一歌手累计负反馈足够多、且没有与之相当的正反馈时才算讨厌这个歌手
            let net = v - (artist[k] ?? 0)
            if net >= 1.5 { p.artistDislike[k] = min(1, net / 4) }
        }
        p.language = normalized(p.language)
        p.genre = normalized(p.genre)
        p.decade = normalized(p.decade)
        p.langDecade = normalized(p.langDecade)
        p.album = normalized(album.mapValues { $0.squareRoot() })
        // 用开方压一压，避免某个歌手的歌特别多时把画像完全带偏
        p.artist = normalized(artist.mapValues { $0.squareRoot() })
        return p
    }

    /// 同一首歌常有多个版本（原版、Live、DJ 版、不同专辑收录），编号各不相同。
    /// 用“去掉括号内容的歌名 + 第一位歌手”当作同一首歌的标识，用来去重。
    public static func workKey(_ song: Song) -> String {
        let open: Set<Character> = ["（", "(", "【", "["]
        let close: Set<Character> = ["）", ")", "】", "]"]
        let chars = Array(song.name)
        var name = ""
        var i = 0
        while i < chars.count {
            if open.contains(chars[i]), let j = chars[(i + 1)...].firstIndex(where: close.contains) {
                i = j + 1
                continue
            }
            if !chars[i].isWhitespace { name.append(chars[i]) }
            i += 1
        }
        name = name.lowercased()
        return "\(name.isEmpty ? song.name : name)|\(song.singers.first?.key ?? "")"
    }

    private static func weight(_ via: Evidence.Via) -> Double {
        switch via {
        case .similar: 1
        case .playlist: 0.6
        case .singer: 0.4
        }
    }

    // MARK: 版本类型

    /// 歌名里看得出来的特殊版本
    enum Version: CaseIterable, Sendable {
        case live, remix, cover, instrumental, altered
    }

    private static let versionPatterns: [(Version, NSRegularExpression)] = ([
        (.live, #"\blive\b|现场|演唱会|音乐会"#),
        (.remix, #"\bdj\b|dj版|remix|混音|电音|\bedm\b|摇滚版"#),
        (.cover, #"翻唱|翻自|\bcover\b|原唱[:：]|弹唱版?|吉他弹唱"#),
        (.instrumental, #"伴奏|纯音乐|\binstrumental\b|\binst\.?\b|钢琴版|吉他版|八音盒|music box|\bkaraoke\b"#),
        (.altered, #"\d(\.\d+)?x\b|倍速|加速|降调|升调|慢速|变速|\bsped up\b|\bslowed\b|女版|男版|抖音|片段|精简版|\bremaster"#),
    ] as [(Version, String)]).map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: [.caseInsensitive])) }

    static func versions(of name: String) -> Set<Version> {
        let range = NSRange(name.startIndex..., in: name)
        return Set(versionPatterns.filter { $0.1.firstMatch(in: name, range: range) != nil }.map(\.0))
    }

    // MARK: 来源靠谱度

    /// 推荐出去的歌后来怎么样了：点喜欢 / 听完是好结果，点不喜欢 / 很快切掉是坏结果
    static func outcomes(_ events: [PlayEvent]) -> [String: Double] {
        var out: [String: Double] = [:]
        for e in events {
            switch e.type {
            case .like: out[e.mid, default: 0] += 1
            case .unlike: out[e.mid, default: 0] -= 1
            case .dislike: out[e.mid, default: 0] -= 1.5
            case .complete where e.source == .reco: out[e.mid, default: 0] += 0.15
            case .skip where e.source == .reco && e.ratio < earlySkipRatio: out[e.mid, default: 0] -= 0.6
            default: break
            }
        }
        return out
    }

    /// 仅统计来自推荐通道的反馈并做时间衰减，避免在搜索/歌单里的点赞污染推荐归因
    static func recoOutcomes(_ events: [PlayEvent], now: Double, continuousSkip: Bool) -> [String: (score: Double, ts: Double)] {
        var out: [String: (score: Double, ts: Double)] = [:]
        for e in events {
            let w = pow(0.5, max(0, now - e.ts) / (halfLifeDays * day))
            let delta: Double
            switch e.type {
            case .like where e.source == .reco: delta = 1.0 * w
            case .unlike where e.source == .reco: delta = -1.0 * w
            case .dislike: delta = -1.5 * w
            case .complete where e.source == .reco: delta = 0.15 * w
            case .skip where e.source == .reco && e.ratio < earlySkipRatio:
                delta = -(continuousSkip ? 1.5 * earlySkipPenalty(e.ratio, continuous: true) : 0.6) * w
            default: continue
            }
            var cur = out[e.mid] ?? (0, 0)
            cur.score += delta
            cur.ts = max(cur.ts, e.ts)
            out[e.mid] = cur
        }
        return out
    }

    /// 证据来自哪里：某个公开歌单，或者某首歌的“相似歌曲” / 歌手
    static func origin(_ e: Evidence) -> String { e.via == .playlist ? "p:\(e.ref)" : "\(e.via.rawValue):\(e.seed)" }

    /// 每个来源推荐过的歌的结果合在一起，好结果多就更信它，坏结果多就少信
    static func reliability(evidence: [Evidence], outcomes: [String: Double]) -> [String: Double] {
        reliabilityDetail(evidence: evidence, outcomes: outcomes, excludeSeeds: false, ucb: 0)
    }

    static func reliabilityDetail(
        evidence: [Evidence], outcomes: [String: Double], excludeSeeds: Bool, ucb: Double
    ) -> [String: Double] {
        var originSeeds: [String: Set<String>] = [:]
        if excludeSeeds {
            for e in evidence {
                originSeeds[origin(e), default: []].insert(e.seed)
            }
        }
        var pos: [String: Double] = [:], neg: [String: Double] = [:]
        var seen: Set<String> = []
        for e in evidence {
            guard let o = outcomes[e.mid], o != 0 else { continue }
            let key = origin(e)
            // 歌单里原本就是种子的歌，不应该反过来给这个歌单刷正反馈
            if excludeSeeds, originSeeds[key]?.contains(e.mid) == true { continue }
            guard seen.insert("\(e.mid)|\(key)").inserted else { continue }
            if o > 0 { pos[key, default: 0] += o } else { neg[key, default: 0] -= o }
        }
        var out: [String: Double] = [:]
        for key in Set(pos.keys).union(neg.keys) {
            let p = pos[key] ?? 0
            let n = neg[key] ?? 0
            let ratio = (2 + p) / (2 + n)
            let bonus = ucb > 0 ? ucb / (1 + p + n).squareRoot() : 0
            out[key] = min(2, max(0.25, ratio + bonus))
        }
        return out
    }

    // MARK: 打分

    /// 短期会话信号（最近 30 分钟内的实时反馈）
    struct SessionContext: Sendable {
        var artist: [String: Double] = [:]
        var album: [String: Double] = [:]
        var origin: [String: Double] = [:]
        var langDecade: [String: Double] = [:]
        var active: Bool { !artist.isEmpty || !album.isEmpty || !origin.isEmpty || !langDecade.isEmpty }
    }

    /// 打分要用到的东西，一次算好；单独拿出来是为了离线评估能直接给任意一首歌打分
    struct Model {
        var settings: RecoSettings
        var tuning: RecoTuning
        var now: Double
        var affinity: OrderedMap<String, SongAffinity>
        var profile: TasteProfile
        /// 候选歌 → 证据强度
        var raw: OrderedMap<String, Double>
        /// 候选歌 → 被多少个公开歌单收录
        var playlistCount: [String: Int]
        var maxPlaylists: Int
        /// 候选歌 → 贡献最大的公开歌单（多样性重排用）
        var primaryPlaylist: [String: String]
        /// 候选歌 → 所有证据来源键（会话提权用）
        var songOrigins: [String: Set<String>]
        /// 喜欢的歌里各种特殊版本占多少
        var versionShare: [Version: Double]
        /// 歌手（Singer.key）→ 被多少个公开歌单收录过
        var artistLists: [String: Int]
        /// 探索名额打几折：陌生歌手的推荐结果比熟悉歌手的差得越多，给得越少
        var exploreFactor = 1.0
        /// 短期会话偏好
        var session = SessionContext()

        init(_ input: RecoInput) {
            settings = input.settings
            tuning = input.tuning
            now = input.now
            affinity = RecoEngine.affinity(
                likedMids: input.likedMids, events: input.events, now: input.now,
                seedWeights: input.seedWeights, continuousSkip: tuning.continuousSkip
            )
            profile = RecoEngine.profile(songs: input.songs, affinity: affinity)

            let recoOut = RecoEngine.recoOutcomes(input.events, now: input.now, continuousSkip: tuning.continuousSkip)
            let trust: [String: Double]
            let unseenTrust: Double
            if tuning.reliability {
                if tuning.causalReliability {
                    trust = RecoEngine.reliabilityDetail(
                        evidence: input.evidence, outcomes: recoOut.mapValues(\.score), excludeSeeds: true, ucb: tuning.ucbExplore
                    )
                    unseenTrust = 1 + tuning.ucbExplore
                } else {
                    trust = RecoEngine.reliability(evidence: input.evidence, outcomes: outcomes(input.events))
                    unseenTrust = 1
                }
            } else {
                trust = [:]
                unseenTrust = 1
            }

            var raw = OrderedMap<String, Double>()
            var lists: [String: Set<String>] = [:]
            var origins: [String: Set<String>] = [:]
            /// （歌，歌单）→ 这个歌单里你喜欢的歌加起来多少分；歌单 → 收了多少首候选
            var votes = OrderedMap<Pair, Double>()
            var listSize: [String: Set<String>] = [:]
            for e in input.evidence {
                let key = origin(e)
                origins[e.mid, default: []].insert(key)
                let seedScore = affinity[e.seed]?.score ?? 0
                if seedScore <= 0 { continue } // 种子歌已经不被喜欢了，这条证据作废
                if e.via == .playlist { lists[e.mid, default: []].insert(e.ref) }
                if tuning.listVote, e.via == .playlist {
                    votes[Pair(mid: e.mid, ref: e.ref), default: 0] += min(seedScore, 2)
                    listSize[e.ref, default: []].insert(e.mid)
                    raw[e.mid, default: 0] += 0 // 先占住先后顺序
                } else {
                    raw[e.mid, default: 0] += weight(e.via) * min(seedScore, 2) * (trust[key] ?? unseenTrust)
                }
            }
            var bestList: [String: (ref: String, score: Double)] = [:]
            for (k, v) in votes.pairs {
                // 优先使用歌单真实歌曲数，避免被 200 首的抓取上限低估大杂烩歌单的体积
                let size = Double(max(input.playlistSizes[k.ref] ?? 0, listSize[k.ref]?.count ?? 1))
                let contrib = weight(.playlist) * min(v, 2) * min(1, (tuning.listFull / size).squareRoot()) * (trust["p:\(k.ref)"] ?? unseenTrust)
                raw[k.mid, default: 0] += contrib
                if contrib > (bestList[k.mid]?.score ?? -1) {
                    bestList[k.mid] = (k.ref, contrib)
                }
            }
            playlistCount = lists.mapValues(\.count)
            maxPlaylists = max(1, playlistCount.values.max() ?? 1)
            primaryPlaylist = bestList.mapValues(\.ref)
            songOrigins = origins

            // 协同过滤热门度温和折减（ItemCF-IUF）：避免全网热歌在默认热度下凭收录次数垄断头部
            if tuning.itemIUF > 0 {
                for mid in raw.keys {
                    if let pc = playlistCount[mid], pc > 1, let cur = raw[mid] {
                        raw[mid, default: 0] = cur / (1 + tuning.itemIUF * log1p(Double(pc - 1)))
                    }
                }
            }
            // 跨音源继承：只把当前不可播放的老音源证据，传递给同作品同版本的可播放歌曲（避免污染同源版本或重复计票）
            struct WorkKey: Hashable { var work: String; var versions: Set<Version> }
            var orphanRawMax: [WorkKey: Double] = [:]
            var orphanListMax: [WorkKey: Int] = [:]
            var orphanPrimaryList: [WorkKey: String] = [:]
            for mid in raw.keys {
                guard let s = input.songs[mid], !input.playable(s), let r = raw[mid] else { continue }
                let wk = WorkKey(work: workKey(s), versions: versions(of: s.name))
                if r > (orphanRawMax[wk] ?? -1) {
                    orphanRawMax[wk] = r
                    if let pl = bestList[mid]?.ref { orphanPrimaryList[wk] = pl }
                }
                orphanListMax[wk] = max(orphanListMax[wk] ?? 0, playlistCount[mid] ?? 0)
            }
            if !orphanRawMax.isEmpty {
                for (mid, s) in input.songs where input.playable(s) {
                    let wk = WorkKey(work: workKey(s), versions: versions(of: s.name))
                    guard let wr = orphanRawMax[wk] else { continue }
                    if (raw[mid] ?? -1) < wr {
                        raw[mid, default: 0] = wr
                        if bestList[mid] == nil, let pl = orphanPrimaryList[wk] { bestList[mid] = (pl, wr) }
                    }
                    if let wl = orphanListMax[wk], wl > (playlistCount[mid] ?? 0) {
                        playlistCount[mid] = wl
                    }
                }
            }
            maxPlaylists = max(1, playlistCount.values.max() ?? 1)
            primaryPlaylist = bestList.mapValues(\.ref)
            self.raw = raw

            var share: [Version: Double] = [:]
            var total = 0.0
            for (mid, a) in affinity.pairs where a.score > 0 {
                guard let s = input.songs[mid] else { continue }
                total += 1
                for v in versions(of: s.name) { share[v, default: 0] += 1 }
            }
            versionShare = total > 0 ? share.mapValues { $0 / total } : [:]

            var artistRefs: [String: Set<String>] = [:]
            for e in input.evidence where e.via == .playlist {
                for g in input.songs[e.mid]?.singers ?? [] { artistRefs[g.key, default: []].insert(e.ref) }
            }
            artistLists = artistRefs.mapValues(\.count)

            if tuning.adaptExplore {
                // 推荐出去的歌按歌手熟不熟分两边，各自算“好结果 / 坏结果”的比值
                var pos = [0.0, 0.0], neg = [0.0, 0.0]
                if tuning.fixExploreBias {
                    // 修复幸存者偏差：判断这首歌被推荐时歌手是否熟悉，要排除它自身以及之后才通过推荐喜欢的歌
                    var recoLikeTs: [String: Double] = [:]
                    for e in input.events where e.type == .like && e.source == .reco {
                        recoLikeTs[e.mid] = min(recoLikeTs[e.mid] ?? .infinity, e.ts)
                    }
                    // 每位歌手的原始正分列表（mid, score, 最早通过推荐喜欢的时刻）
                    var artistSongs: [String: [(mid: String, score: Double, recoTs: Double?)]] = [:]
                    var artistRawTotal: [String: Double] = [:]
                    for (mid, a) in affinity.pairs where a.score > 0 {
                        guard let s = input.songs[mid] else { continue }
                        for sg in s.singers {
                            artistSongs[sg.key, default: []].append((mid, a.score, recoLikeTs[mid]))
                            artistRawTotal[sg.key, default: 0] += a.score
                        }
                    }
                    let maxArtistSqrt = max(1e-9, artistRawTotal.values.map { $0.squareRoot() }.max() ?? 0)
                    func knownBefore(_ song: Song, at ts: Double) -> Double {
                        var best = 0.0
                        for sg in song.singers {
                            var sum = 0.0
                            for item in artistSongs[sg.key] ?? [] {
                                if item.mid == song.mid { continue }
                                if let rts = item.recoTs, rts >= ts { continue }
                                sum += item.score
                            }
                            best = max(best, sum.squareRoot() / maxArtistSqrt)
                        }
                        return best
                    }
                    for (mid, item) in recoOut where item.score != 0 {
                        guard let song = input.songs[mid] else { continue }
                        let i = knownBefore(song, at: item.ts) < tuning.unknownBelow ? 1 : 0
                        if item.score > 0 { pos[i] += item.score } else { neg[i] -= item.score }
                    }
                } else {
                    for (mid, o) in outcomes(input.events.filter { $0.source == .reco || $0.type == .dislike }) {
                        guard let song = input.songs[mid] else { continue }
                        let i = known(song) < tuning.unknownBelow ? 1 : 0
                        if o > 0 { pos[i] += o } else { neg[i] -= o }
                    }
                }
                let rate = { (i: Int) in (2 + pos[i]) / (2 + neg[i]) }
                exploreFactor = min(1, max(0.15, rate(1) / rate(0)))
            }

            if tuning.sessionBoost {
                // 汇总近 30 分钟的推荐会话反馈，让“实时重排”立刻体现当下听歌心境
                var ctx = SessionContext()
                for e in input.events where e.ts <= input.now && input.now - e.ts <= RecoEngine.sessionWindowMs {
                    guard let s = input.songs[e.mid] else { continue }
                    let signal: Double
                    switch e.type {
                    case .like where e.source == .reco: signal = 1.0
                    case .complete where e.source == .reco: signal = 0.35
                    case .dislike: signal = -1.0
                    case .tired: signal = -0.4
                    case .skip where e.source == .reco && e.ratio < earlySkipRatio:
                        signal = -earlySkipPenalty(e.ratio, continuous: tuning.continuousSkip)
                    default: continue
                    }
                    let decay = 1 - 0.5 * max(0, input.now - e.ts) / RecoEngine.sessionWindowMs
                    let v = signal * decay
                    for sg in s.singers { ctx.artist[sg.key, default: 0] += v }
                    if !s.albumMid.isEmpty { ctx.album[s.albumMid, default: 0] += v }
                    for o in origins[e.mid] ?? [] { ctx.origin[o, default: 0] += v }
                    if let ld = langDecadeKey(s) { ctx.langDecade[ld, default: 0] += v }
                }
                session = ctx
            }
        }

        /// 歌手有多“成名”：被多少个公开歌单收录，0~1
        func depth(_ song: Song) -> Double {
            let n = song.singers.map { artistLists[$0.key] ?? 0 }.max() ?? 0
            return min(1, log1p(Double(n)) / log1p(15))
        }

        struct Pair: Hashable { var mid, ref: String }

        /// 这首歌在多大程度上是“熟悉的歌手”，0~1
        func known(_ song: Song) -> Double { song.singers.reduce(0.0) { max($0, profile.artist[$1.key] ?? 0) } }

        /// 结合可用元数据的口味匹配分（缺失字段不直接按 0 分惩罚）
        private func tasteScore(_ song: Song) -> Double {
            let t = tuning
            let d = decade(of: song.publishTime)
            if t.crossTaste {
                var sum = 0.0
                var wSum = 0.0
                if song.language >= 0, !profile.language.isEmpty {
                    let w = t.language * 0.8
                    sum += w * (profile.language[song.language] ?? 0)
                    wSum += w
                }
                if song.genre > 0, !profile.genre.isEmpty {
                    sum += t.genre * (profile.genre[song.genre] ?? 0)
                    wSum += t.genre
                }
                if let d, !profile.decade.isEmpty {
                    let w = t.decade * 0.75
                    sum += w * (profile.decade[d] ?? 0)
                    wSum += w
                }
                if let ld = langDecadeKey(song), !profile.langDecade.isEmpty {
                    let w = t.language * 0.2 + t.decade * 0.25
                    sum += w * (profile.langDecade[ld] ?? 0)
                    wSum += w
                }
                return wSum > 0 ? sum / wSum : 0
            }
            if t.missingNeutral {
                var sum = 0.0
                var wSum = 0.0
                if song.language >= 0, !profile.language.isEmpty {
                    sum += t.language * (profile.language[song.language] ?? 0)
                    wSum += t.language
                }
                if song.genre > 0, !profile.genre.isEmpty {
                    sum += t.genre * (profile.genre[song.genre] ?? 0)
                    wSum += t.genre
                }
                if let d, !profile.decade.isEmpty {
                    sum += t.decade * (profile.decade[d] ?? 0)
                    wSum += t.decade
                }
                return wSum > 0 ? sum / wSum : 0
            }
            return t.language * (profile.language[song.language] ?? 0)
                + t.genre * (profile.genre[song.genre] ?? 0)
                + t.decade * (d.flatMap { profile.decade[$0] } ?? 0)
        }

        /// 短期会话调整值，限制在 [-0.45, +0.45] 避免喧宾夺主
        private func sessionDelta(_ song: Song) -> Double {
            guard tuning.sessionBoost, session.active else { return 0 }
            var delta = 0.0
            let artistSig = song.singers.reduce(0.0) { acc, sg in
                let v = session.artist[sg.key] ?? 0
                return abs(v) > abs(acc) ? v : acc
            }
            delta += 0.30 * max(-1, min(1, artistSig))
            if !song.albumMid.isEmpty, let av = session.album[song.albumMid] {
                delta += 0.20 * max(-1, min(1, av))
            }
            if let os = songOrigins[song.mid], !os.isEmpty {
                let ov = os.reduce(0.0) { $0 + (session.origin[$1] ?? 0) } / Double(os.count)
                delta += 0.18 * max(-1, min(1, ov))
            }
            if let ld = langDecadeKey(song), let lv = session.langDecade[ld] {
                delta += 0.12 * max(-1, min(1, lv))
            }
            return max(-0.25, min(0.25, delta))
        }

        /// 不做任何过滤的分数；没有证据的歌返回 nil
        func score(_ song: Song) -> Double? {
            guard let raw = raw[song.mid] else { return nil }
            let (t, settings) = (tuning, settings)
            let relate = 1 - exp(-raw / 2)
            let known = known(song)
            let artist = t.quota ? t.artistWeight * known
                : 0.6 * ((1 - settings.exploration) * known + settings.exploration * (1 - known))
            let taste = tasteScore(song)
            let albumBonus = (t.albumWeight > 0 && !song.albumMid.isEmpty) ? t.albumWeight * (profile.album[song.albumMid] ?? 0) : 0
            let fresh = published(song.publishTime).map { exp(-max(0, now - $0) / (365 * day)) } ?? 0
            let rarity = 1 - log1p(Double(playlistCount[song.mid] ?? 0)) / log1p(Double(maxPlaylists))

            var penalty = 0.0
            if let a = affinity[song.mid], a.score < 0 { penalty += -a.score * 0.5 } // 这首歌自己被切过
            penalty += song.singers.reduce(0.0) { max($0, profile.artistDislike[$1.key] ?? 0) } * 0.8
            // 你很少听 Live、DJ、伴奏之类的版本，就少推这些
            for v in versions(of: song.name) { penalty += t.version * max(0, 1 - (versionShare[v] ?? 0) / 0.05) }

            return relate
                + artist
                + albumBonus
                + 0.6 * settings.tasteMatch * taste
                + 0.8 * settings.freshness * fresh
                // 以 0.5 为中点：往右偏冷门，往左偏热门
                + 0.6 * (settings.obscurity - 0.5) * 2 * (rarity - 0.5)
                + sessionDelta(song)
                - penalty
        }
    }

    /// 第 3、4 步：给候选打分并选出一批
    public static func recommend(_ input: RecoInput) -> RecoResult {
        let (songs, settings, now) = (input.songs, input.settings, input.now)
        let noise = { (mid: String) in input.seed.map { RecoEngine.noise(mid, $0) } ?? input.random() }
        let liked = Set(input.likedMids)
        let model = Model(input)
        let affinity = model.affinity

        // 已经喜欢或听过的歌（含它们的其他版本），不再当作“新歌”推荐；它们走“熟歌”通道
        // 拉黑、听腻、冷却期同样按作品（workKey）跨音源生效，避免老音源里拉黑的歌换个前缀又被推出来
        var knownWorks: Set<String> = []
        var blockedWorks: Set<String> = []
        var cooledWorks: Set<String> = []
        var recentWorks: Set<String> = []
        for mid in input.likedMids { if let s = songs[mid] { knownWorks.insert(workKey(s)) } }
        for (mid, a) in affinity.pairs {
            guard let s = songs[mid] else { continue }
            let wk = workKey(s)
            if a.plays > 0 { knownWorks.insert(wk) }
            if a.blocked { blockedWorks.insert(wk) }
            if a.coolUntil > now { cooledWorks.insert(wk) }
        }
        let keepWorks = Set(input.keep.compactMap { songs[$0].map(workKey) })
        for (mid, last) in input.recentlyRecommended where last > 0 && now - last < Double(settings.repeatCooldownDays) * day {
            guard !input.keep.contains(mid), let s = songs[mid] else { continue }
            let wk = workKey(s)
            if !keepWorks.contains(wk) { recentWorks.insert(wk) }
        }

        let allowed = { (s: Song) in input.playable(s) && (settings.languages?.contains(s.language) ?? true) }
        var scored: [Recommendation] = []

        for mid in model.raw.keys {
            guard let song = songs[mid] else { continue }
            let a = affinity[mid]
            let wk = workKey(song)
            if let a, a.blocked || a.coolUntil > now { continue }
            if blockedWorks.contains(wk) || cooledWorks.contains(wk) { continue }
            if liked.contains(mid) || (a?.plays ?? 0) > 0 || knownWorks.contains(wk) { continue }
            if !allowed(song) { continue }
            if !input.keep.contains(mid) {
                if let last = input.recentlyRecommended[mid], last > 0, now - last < Double(settings.repeatCooldownDays) * day { continue }
                if recentWorks.contains(wk) { continue }
            }
            guard let base = model.score(song) else { continue }
            // 加法随机扰动（负分时不会反转方向），让每一批不会一模一样
            let jitter = 0.12 * (noise(mid) - 0.5)
            scored.append(Recommendation(song: song, score: base + jitter, kind: .new))
        }
        scored.sort { $0.score > $1.score }

        let familiarCount = (Double(settings.batchSize) * min(0.5, max(0, settings.familiarRatio))).jsRounded
        let newCount = settings.batchSize - familiarCount

        var perArtist: [String: Int] = [:]
        var pickedWorks: Set<String> = []
        var pickedAlbums: [String: Int] = [:]
        var pickedLists: [String: Int] = [:]
        var pickedBuckets: [String: Int] = [:]
        var playedUnknown = 0
        // 实时重排时继承这一批里已经播过的约束，防止同歌手超限或探索比例跑偏
        for s in input.playedInBatch {
            pickedWorks.insert(workKey(s))
            for sg in s.singers { perArtist[sg.key, default: 0] += 1 }
            if !s.albumMid.isEmpty { pickedAlbums[s.albumMid, default: 0] += 1 }
            if let pl = model.primaryPlaylist[s.mid] { pickedLists[pl, default: 0] += 1 }
            if let ld = langDecadeKey(s) { pickedBuckets[ld, default: 0] += 1 }
            if model.known(s) < input.tuning.unknownBelow { playedUnknown += 1 }
        }

        func take(_ list: [Recommendation], _ n: Int, scores: [String: Double]? = nil) -> [Recommendation] {
            guard n > 0, !list.isEmpty else { return [] }
            if !input.tuning.diversify {
                var picked: [Recommendation] = []
                for r in list {
                    if picked.count >= n { break }
                    let work = workKey(r.song)
                    if pickedWorks.contains(work) { continue }
                    if r.song.singers.contains(where: { (perArtist[$0.key] ?? 0) >= settings.maxPerArtist }) { continue }
                    pickedWorks.insert(work)
                    for s in r.song.singers { perArtist[s.key, default: 0] += 1 }
                    picked.append(r)
                }
                return picked
            }
            // 轻量级贪心多样性（MMR）：在头部候选窗口内平衡分数与同专辑/同歌单/同歌手/同风格扎堆
            var pool = list
            var picked: [Recommendation] = []
            while picked.count < n, !pool.isEmpty {
                let window = min(pool.count, max(n * 8, 120))
                var bestIdx: Int?
                var bestVal = -Double.infinity
                for i in 0..<window {
                    let r = pool[i]
                    let work = workKey(r.song)
                    if pickedWorks.contains(work) { continue }
                    if r.song.singers.contains(where: { (perArtist[$0.key] ?? 0) >= settings.maxPerArtist }) { continue }
                    let base = scores?[r.song.mid] ?? r.score
                    var div = 0.0
                    if !r.song.albumMid.isEmpty, let ac = pickedAlbums[r.song.albumMid], ac > 0 { div += 0.18 * Double(ac) }
                    if let pl = model.primaryPlaylist[r.song.mid], let lc = pickedLists[pl], lc > 0 { div += 0.08 * Double(lc) }
                    let sameArtist = r.song.singers.map { perArtist[$0.key] ?? 0 }.max() ?? 0
                    if sameArtist > 0 { div += 0.10 * Double(sameArtist) }
                    if let ld = langDecadeKey(r.song), let bc = pickedBuckets[ld], bc >= 2 { div += 0.03 * Double(bc - 1) }
                    let val = base - div
                    if val > bestVal {
                        bestVal = val
                        bestIdx = i
                    }
                }
                guard let idx = bestIdx else {
                    // 窗口内已无合法项时再向后扫描剩余候选
                    if window < pool.count {
                        pool.removeFirst(window)
                        continue
                    }
                    break
                }
                let chosen = pool.remove(at: idx)
                pickedWorks.insert(workKey(chosen.song))
                for s in chosen.song.singers { perArtist[s.key, default: 0] += 1 }
                if !chosen.song.albumMid.isEmpty { pickedAlbums[chosen.song.albumMid, default: 0] += 1 }
                if let pl = model.primaryPlaylist[chosen.song.mid] { pickedLists[pl, default: 0] += 1 }
                if let ld = langDecadeKey(chosen.song) { pickedBuckets[ld, default: 0] += 1 }
                picked.append(chosen)
            }
            return picked
        }

        var fresh: [Recommendation]
        if input.tuning.quota {
            // “探索”决定这一批里有多少名额留给没怎么听过的歌手，其余给熟悉的歌手；哪边不够就用另一边补
            let totalNew = newCount + input.playedInBatch.count
            let totalExplore = (Double(totalNew) * min(1, max(0, settings.exploration)) * model.exploreFactor).jsRounded
            let explore = max(0, min(newCount, totalExplore - playedUnknown))
            let isNew = { (r: Recommendation) in model.known(r.song) < input.tuning.unknownBelow }
            let familiarArtists = take(scored.filter { !isNew($0) }, newCount - explore)
            // 陌生歌手里先挑成名歌手的歌
            let unknownPairs = scored.filter(isNew).map { ($0, $0.score + input.tuning.depth * model.depth($0.song)) }
            let unknownSorted = unknownPairs.sorted { $0.1 > $1.1 }
            let unknownScores = Dictionary(uniqueKeysWithValues: unknownSorted.map { ($0.0.song.mid, $0.1) })
            let newArtists = take(unknownSorted.map(\.0), explore, scores: unknownScores)
            fresh = blend(familiarArtists, newArtists)
            // 一边不够用另一边补：先补熟悉歌手，再按成名度 depth 排序补陌生歌手，避免单歌单网络杂烩歌顶上来
            if fresh.count < newCount {
                fresh += take(scored.filter { !isNew($0) }, newCount - fresh.count)
            }
            if fresh.count < newCount {
                fresh += take(unknownSorted.map(\.0), newCount - fresh.count, scores: unknownScores)
            }
        } else {
            fresh = take(scored, newCount)
        }
        let familiar = take(
            familiarPool(
                songs: songs, liked: liked, imported: input.importedMids, affinity: affinity,
                blockedWorks: blockedWorks, cooledWorks: cooledWorks, recentWorks: recentWorks,
                recentlyRecommended: input.recentlyRecommended, keep: input.keep,
                cooldownDays: settings.repeatCooldownDays, now: now, allowed: allowed, noise: noise
            ),
            familiarCount
        )
        return RecoResult(items: interleave(fresh, familiar), profile: model.profile, candidateCount: model.raw.count, eligibleCount: scored.count)
    }

    /// 由歌和种子决定的 0~1 之间的数
    static func noise(_ mid: String, _ seed: UInt64) -> Double {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ seed
        for b in mid.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        h ^= h >> 33
        h &*= 0xff51_afd7_ed55_8ccd
        h ^= h >> 33
        return Double(h >> 11) / Double(UInt64(1) << 53)
    }

    /// 按各自的长度比例交错合并两列，保持各自内部的先后
    static func blend<T>(_ a: [T], _ b: [T]) -> [T] {
        var out: [T] = []
        var (i, j) = (0, 0)
        while i < a.count || j < b.count {
            let useA = j >= b.count || (i < a.count && (Double(i) + 0.5) / Double(a.count) <= (Double(j) + 0.5) / Double(b.count))
            if useA { out.append(a[i]); i += 1 } else { out.append(b[j]); j += 1 }
        }
        return out
    }

    /// 熟歌通道：已经喜欢、或者反复听过的歌里，很久没听的那些；越久没听越靠前
    private static func familiarPool(
        songs: [String: Song], liked: Set<String>, imported: Set<String>, affinity: OrderedMap<String, SongAffinity>,
        blockedWorks: Set<String>, cooledWorks: Set<String>, recentWorks: Set<String>,
        recentlyRecommended: [String: Double], keep: Set<String>, cooldownDays: Int,
        now: Double, allowed: (Song) -> Bool, noise: (String) -> Double
    ) -> [Recommendation] {
        var out: [Recommendation] = []
        for (mid, a) in affinity.pairs {
            // 仅来自导入歌单且从未听过的歌不算“熟歌”
            if imported.contains(mid), a.plays == 0 { continue }
            // 没点过喜欢的歌，要有足够的正反馈（大致相当于完整听过两三次）才算常听
            guard let song = songs[mid], !a.blocked, a.coolUntil <= now, a.score >= (liked.contains(mid) ? 0.01 : 0.5), allowed(song) else { continue }
            let wk = workKey(song)
            if blockedWorks.contains(wk) || cooledWorks.contains(wk) { continue }
            if !keep.contains(mid) {
                if let last = recentlyRecommended[mid], last > 0, now - last < Double(cooldownDays) * day { continue }
                if recentWorks.contains(wk) { continue }
            }
            // 从未记录过播放时间的收藏歌给中等默认空闲天数，避免永远压过真正听过但很久没听的歌
            let idleDays = a.lastPlayed > 0 ? (now - a.lastPlayed) / day : 90
            if idleDays < 7 { continue }
            out.append(Recommendation(song: song, score: min(1, idleDays / 180) + 0.3 * a.score + 0.5 * noise(mid), kind: .familiar))
        }
        return out.sorted { $0.score > $1.score }
    }

    /// 把熟歌均匀地插进新歌里，而不是堆在最后
    private static func interleave(_ fresh: [Recommendation], _ familiar: [Recommendation]) -> [Recommendation] {
        if familiar.isEmpty { return fresh }
        var out: [Recommendation] = []
        let step = max(1, fresh.count / familiar.count)
        var f = 0
        for (i, r) in fresh.enumerated() {
            out.append(r)
            if (i + 1) % step == 0, f < familiar.count {
                out.append(familiar[f])
                f += 1
            }
        }
        out += familiar[f...]
        return out
    }

    /// 选哪些歌作为种子去扩充候选池：喜爱度高、最近有正反馈的优先，
    /// 已经扩充过的往后排，保证候选池随着使用逐渐覆盖整个曲库口味。
    public static func pickSeeds(
        _ affinity: OrderedMap<String, SongAffinity>, expandedAt: [String: Double], count: Int, now: Double, random: RandomSource = { .random(in: 0..<1) }
    ) -> [String] {
        pickSeeds(affinity, songs: [:], expandedAt: expandedAt, count: count, now: now, random: random)
    }

    /// 带歌曲元信息的种子采样：同一次扩充按歌手去重，并为小众子口味（语种×年代）保留覆盖名额
    public static func pickSeeds(
        _ affinity: OrderedMap<String, SongAffinity>, songs: [String: Song], expandedAt: [String: Double],
        count: Int, now: Double, random: RandomSource = { .random(in: 0..<1) }
    ) -> [String] {
        guard count > 0 else { return [] }
        var ranked: [(mid: String, rank: Double)] = []
        for (mid, a) in affinity.pairs where a.score > 0 && !a.blocked {
            let staleness = expandedAt[mid].map { min(1, (now - $0) / (30 * day)) } ?? 1.5
            ranked.append((mid, a.score * staleness * (0.5 + random())))
        }
        ranked.sort { $0.rank > $1.rank }
        guard !songs.isEmpty else { return Array(ranked.prefix(count).map(\.mid)) }

        var chosen: [String] = []
        var chosenSet: Set<String> = []
        var usedArtists: Set<String> = []

        func artistKey(_ mid: String) -> String { songs[mid]?.singers.first?.key ?? "" }
        func bucketKey(_ mid: String) -> String {
            guard let s = songs[mid] else { return "" }
            return langDecadeKey(s) ?? (s.language >= 0 ? "l:\(s.language)" : "")
        }

        // 先为小众子口味留出最多 1/3 的名额，避免体量大的主流语种/年代把小口味挤没
        var buckets: [String: [(mid: String, rank: Double)]] = [:]
        for item in ranked {
            let b = bucketKey(item.mid)
            if !b.isEmpty { buckets[b, default: []].append(item) }
        }
        if count >= 4, buckets.count >= 2 {
            let minorQuota = max(1, count / 3)
            // 按桶大小从小到大遍历，给体量较小的子口味各分一首
            let orderedBuckets = buckets.sorted {
                if $0.value.count != $1.value.count { return $0.value.count < $1.value.count }
                return ($0.value.first?.rank ?? 0) > ($1.value.first?.rank ?? 0)
            }
            for (_, items) in orderedBuckets where chosen.count < minorQuota {
                if let pick = items.first(where: { item in
                    let ak = artistKey(item.mid)
                    return !chosenSet.contains(item.mid) && (ak.isEmpty || !usedArtists.contains(ak))
                }) {
                    chosen.append(pick.mid)
                    chosenSet.insert(pick.mid)
                    let ak = artistKey(pick.mid)
                    if !ak.isEmpty { usedArtists.insert(ak) }
                }
            }
        }

        // 其余名额按综合分补齐，优先每位歌手最多选 1 首
        for item in ranked where chosen.count < count {
            if chosenSet.contains(item.mid) { continue }
            let ak = artistKey(item.mid)
            if !ak.isEmpty, usedArtists.contains(ak) { continue }
            chosen.append(item.mid)
            chosenSet.insert(item.mid)
            if !ak.isEmpty { usedArtists.insert(ak) }
        }
        // 歌手数不够时放宽限制补满
        for item in ranked where chosen.count < count {
            if chosenSet.contains(item.mid) { continue }
            chosen.append(item.mid)
            chosenSet.insert(item.mid)
        }
        return chosen
    }
}
