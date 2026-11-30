import Foundation
import Testing
@testable import SongforMeKit

let NOW = 1_795_478_400_000.0 // 2026-11-24T00:00:00Z
let DAY = 86_400_000.0

func song(_ mid: String, _ artist: String, name: String? = nil, language: Int = 0, date: String = "2015-01-01") -> Song {
    Song(mid: mid, name: name ?? "歌-\(mid)", singers: [Singer(mid: artist, name: artist)], duration: 200, language: language, genre: 1, publishTime: date, mediaMid: mid)
}

func ev(_ mid: String, _ seed: String, _ via: Evidence.Via = .similar, _ ref: String? = nil) -> Evidence {
    Evidence(mid: mid, via: via, ref: ref ?? seed, seed: seed, ts: NOW)
}

func event(_ mid: String, _ type: EventType, _ ratio: Double = 1, _ daysAgo: Double = 1, _ source: PlaySource = .reco) -> PlayEvent {
    PlayEvent(mid: mid, type: type, ratio: ratio, source: source, ts: NOW - daysAgo * DAY)
}

func run(
    _ songs: [Song], liked: [String], _ evidence: [Evidence], events: [PlayEvent] = [], recent: [String: Double] = [:],
    _ tweak: (inout RecoSettings) -> Void = { _ in }
) -> RecoResult {
    var s = RecoSettings()
    s.familiarRatio = 0
    tweak(&s)
    return RecoEngine.recommend(RecoInput(
        songs: Dictionary(uniqueKeysWithValues: songs.map { ($0.mid, $0) }), likedMids: liked, events: events, evidence: evidence,
        recentlyRecommended: recent, settings: s, now: NOW, random: { 0.5 }
    ))
}

extension RecoResult {
    var mids: [String] { items.map(\.song.mid) }
}

@Suite("喜爱度")
struct AffinityTests {
    @Test("听完加分，早早切歌减分，不喜欢直接屏蔽")
    func scores() {
        let a = RecoEngine.affinity(likedMids: ["L1"], events: [event("A", .complete), event("B", .skip, 0.1), event("C", .skip, 0.9), event("D", .dislike)], now: NOW)
        #expect(a["L1"]!.score == 1)
        #expect(a["A"]!.score > 0)
        #expect(a["B"]!.score < 0)
        #expect(a["C"]!.score == 0) // 快听完才切，不算负反馈
        #expect(a["D"]!.blocked)
    }

    @Test("很久以前的行为影响更小")
    func decay() {
        let a = RecoEngine.affinity(likedMids: [], events: [event("A", .complete, 1, 1), event("B", .complete, 1, 360)], now: NOW)
        #expect(a["A"]!.score > a["B"]!.score * 3)
    }

    @Test("没扩充过的喜欢歌曲优先当种子，被屏蔽的不选")
    func seeds() {
        let a = RecoEngine.affinity(likedMids: ["A", "B", "C"], events: [event("C", .dislike)], now: NOW)
        #expect(RecoEngine.pickSeeds(a, expandedAt: ["A": NOW - DAY], count: 1, now: NOW, random: { 0.5 }) == ["B"])
    }
}

@Suite("推荐")
struct RecommendTests {
    let songs = [song("L1", "x"), song("L2", "y"), song("C1", "p"), song("C2", "q"), song("C3", "r")]

    @Test("被更多喜欢的歌指向的候选排在前面，且不推荐已喜欢的歌")
    func ranks() {
        #expect(run(songs, liked: ["L1", "L2"], [ev("C1", "L1"), ev("C1", "L2"), ev("C2", "L1"), ev("L2", "L1")]).mids == ["C1", "C2"])
    }

    @Test("不喜欢、听腻了、最近推荐过的歌都不会出现")
    func excluded() {
        let r = run(
            songs, liked: ["L1"], [ev("C1", "L1"), ev("C2", "L1"), ev("C3", "L1")],
            events: [event("C1", .dislike), event("C2", .tired)], recent: ["C3": NOW - 2 * DAY]
        )
        #expect(r.items.isEmpty)
        #expect(r.candidateCount == 3)
    }

    @Test("种子歌被取消喜欢后，它带来的候选也随之消失")
    func unliked() {
        #expect(run(songs, liked: [], [ev("C1", "L1")], events: [event("L1", .unlike)]).items.isEmpty)
    }

    @Test("“探索”拉满时陌生歌手优先，拉到 0 时熟悉歌手优先")
    func exploration() {
        let pool = [song("L1", "x"), song("K", "x"), song("N", "z")]
        let evidence = [ev("K", "L1"), ev("N", "L1")]
        #expect(run(pool, liked: ["L1"], evidence) { $0.exploration = 1 }.mids.first == "N")
        #expect(run(pool, liked: ["L1"], evidence) { $0.exploration = 0 }.mids.first == "K")
    }

    @Test("语种过滤和同歌手上限生效")
    func limits() {
        let pool = [song("L1", "x"), song("A1", "a"), song("A2", "a"), song("A3", "a"), song("E1", "e", language: 5)]
        let r = run(pool, liked: ["L1"], ["A1", "A2", "A3", "E1"].map { ev($0, "L1") }) {
            $0.maxPerArtist = 2
            $0.languages = [0]
        }
        #expect(r.items.count { $0.song.singers[0].mid == "a" } == 2)
        #expect(!r.mids.contains("E1"))
    }

    @Test("“新歌”权重拉高后新发行的歌排到前面")
    func freshness() {
        let pool = [song("L1", "x"), song("OLD", "p", date: "2001-01-01"), song("NEW", "q", date: "2026-10-01")]
        let r = run(pool, liked: ["L1"], [ev("OLD", "L1"), ev("NEW", "L1")]) {
            $0.freshness = 1
            $0.tasteMatch = 0
        }
        #expect(r.mids.first == "NEW")
    }

    @Test("冷门 / 热门旋钮按“被多少歌单收录”区分")
    func obscurity() {
        let pool = [song("L1", "x"), song("HOT", "p"), song("RARE", "q")]
        let evidence = [
            ev("HOT", "L1", .playlist, "pl1"), ev("HOT", "L1", .playlist, "pl2"), ev("HOT", "L1", .playlist, "pl3"),
            ev("RARE", "L1"), ev("RARE", "L1", .playlist, "pl1"), ev("RARE", "L1", .singer, "sg"),
        ]
        #expect(run(pool, liked: ["L1"], evidence) { $0.obscurity = 1 }.mids.first == "RARE")
        #expect(run(pool, liked: ["L1"], evidence) { $0.obscurity = 0 }.mids.first == "HOT")
    }

    @Test("同一首歌的不同版本只出现一次，已喜欢的歌的其他版本不当新歌推")
    func versions() {
        let pool = [song("L1", "x", name: "晴天"), song("L1b", "x", name: "晴天 (Live)"), song("V1", "p", name: "痴心绝对"), song("V2", "p", name: "痴心绝对（DJ版）")]
        let r = run(pool, liked: ["L1"], [ev("L1b", "L1"), ev("V1", "L1"), ev("V2", "L1")]) { $0.maxPerArtist = 5 }
        #expect(r.mids == ["V1"])
    }

    @Test("听过的歌不当新歌推；没点喜欢但反复听过的歌进入熟歌通道")
    func familiar() {
        let pool = [song("L1", "x"), song("HEARD", "p"), song("OFTEN", "q"), song("NEW", "r")]
        let old = { (mid: String, type: EventType) in event(mid, type, 1, 30, .library) }
        let r = run(
            pool, liked: ["L1"], [ev("HEARD", "L1"), ev("OFTEN", "L1"), ev("NEW", "L1")],
            events: [old("HEARD", .play), old("OFTEN", .play), old("OFTEN", .complete), old("OFTEN", .complete), old("OFTEN", .complete)]
        ) {
            $0.batchSize = 10
            $0.familiarRatio = 0.5
        }
        #expect(r.items.filter { $0.kind == .new }.map(\.song.mid) == ["NEW"])
        #expect(r.items.filter { $0.kind == .familiar }.map(\.song.mid).sorted() == ["L1", "OFTEN"])
    }

    @Test("按比例混入很久没听的熟歌")
    func familiarRatio() {
        let pool = [song("L1", "x"), song("L2", "y")] + (0..<10).map { song("C\($0)", "a\($0)") }
        let r = run(
            pool, liked: ["L1", "L2"], pool.dropFirst(2).map { ev($0.mid, "L1") },
            events: [event("L1", .play, 0, 1)] // L1 昨天刚听过，不该被当熟歌再推
        ) {
            $0.batchSize = 10
            $0.familiarRatio = 0.2
        }
        #expect(r.items.filter { $0.kind == .familiar }.map(\.song.mid) == ["L2"])
        #expect(r.items.count { $0.kind == .new } == 8)
    }

    @Test("发行日期换算")
    func dates() {
        #expect(RecoEngine.published("1970-01-01") == 0)
        #expect(RecoEngine.published("2026-11-24") == NOW)
        #expect(RecoEngine.published("2024-02-29") == 1_709_164_800_000)
        #expect(RecoEngine.published("") == nil)
    }
}

@Suite("推荐的细节")
struct RecoDetailTests {
    @Test("“探索”是名额：一半给陌生歌手、一半给熟悉歌手，交错排开；一边不够用另一边补")
    func quota() {
        let pool = [song("L1", "x"), song("L2", "y")] + (1...4).map { song("K\($0)", $0 % 2 == 0 ? "x" : "y") } + (1...4).map { song("N\($0)", "n\($0)") }
        let evidence = (1...4).flatMap { [ev("K\($0)", "L1"), ev("N\($0)", "L1")] }
        let half = run(pool, liked: ["L1", "L2"], evidence) { $0.batchSize = 4; $0.exploration = 0.5; $0.maxPerArtist = 5 }.mids
        #expect(half.filter { $0.hasPrefix("N") }.count == 2)
        #expect(half.filter { $0.hasPrefix("K") }.count == 2)
        #expect(half[0].prefix(1) != half[1].prefix(1))
        let none = run(pool, liked: ["L1", "L2"], evidence) { $0.batchSize = 4; $0.exploration = 0 }.mids
        #expect(none.filter { $0.hasPrefix("K") }.count == 4)
        // 陌生歌手只有 4 首，名额要 6 个时用熟悉歌手补满
        let all = run(pool, liked: ["L1", "L2"], evidence) { $0.batchSize = 6; $0.exploration = 1; $0.maxPerArtist = 5 }.mids
        #expect(all.count == 6 && all.prefix(4).allSatisfy { $0.hasPrefix("N") })
    }

    @Test("推荐出去被点了不喜欢的歌单，里面的其他歌排到后面")
    func reliability() {
        let pool = [song("L1", "x"), song("BAD1", "a"), song("GOOD1", "b"), song("C1", "c"), song("C2", "d")]
        let evidence = [
            ev("BAD1", "L1", .playlist, "bad"), ev("C1", "L1", .playlist, "bad"),
            ev("GOOD1", "L1", .playlist, "good"), ev("C2", "L1", .playlist, "good"),
        ]
        let events = [event("BAD1", .play), event("BAD1", .dislike), event("GOOD1", .play), event("GOOD1", .like)]
        let mids = run(pool, liked: ["L1", "GOOD1"], evidence, events: events) { $0.exploration = 1 }.mids
        #expect(mids == ["C2", "C1"])
        #expect(RecoEngine.reliability(evidence: evidence, outcomes: RecoEngine.outcomes(events))["p:bad"]! < 1)
    }

    @Test("一个公开歌单只算一票：几百首的热歌合集里收了好几首你喜欢的歌，也比不过一条“相似歌曲”")
    func listVote() {
        let liked = (1...5).map { "L\($0)" }
        let filler = (1...300).map { song("F\($0)", "f\($0)") }
        let pool = liked.map { song($0, "x") } + [song("BIG", "a"), song("SIM", "b")] + filler
        // BIG 在一个 300 多首的合集里，合集里有 5 首你喜欢的歌；SIM 是其中一首的相似歌曲
        let big = (["BIG"] + filler.map(\.mid)).flatMap { m in liked.map { ev(m, $0, .playlist, "hits") } }
        let mids = run(pool, liked: liked, big + [ev("SIM", "L1")]) { $0.exploration = 1; $0.batchSize = 3 }.mids
        #expect(mids.first == "SIM")
    }

    @Test("陌生歌手的推荐总被嫌弃、熟悉歌手的常被喜欢时，自动少给陌生歌手名额")
    func adaptExplore() {
        let pool = [song("L1", "x"), song("L2", "y")] + (1...6).map { song("K\($0)", $0 % 2 == 0 ? "x" : "y") }
            + (1...6).map { song("N\($0)", "n\($0)") } + (1...6).map { song("D\($0)", "d\($0)") } + (1...3).map { song("G\($0)", "x") }
        let evidence = (1...6).flatMap { [ev("K\($0)", "L1"), ev("N\($0)", "L1")] }
        let half = { (events: [PlayEvent]) in run(pool, liked: ["L1", "L2"], evidence, events: events) { $0.batchSize = 6; $0.exploration = 0.5; $0.maxPerArtist = 9 }.mids }
        #expect(half([]).filter { $0.hasPrefix("N") }.count == 3)
        // 推荐过 6 首陌生歌手的歌全被点了不喜欢，3 首熟悉歌手的被点了喜欢
        let feedback = (1...6).flatMap { [event("D\($0)", .play), event("D\($0)", .dislike)] } + (1...3).map { event("G\($0)", .like) }
        #expect(half(feedback).filter { $0.hasPrefix("N") }.count <= 1)
    }

    @Test("挑陌生歌手时，被很多公开歌单收录的成名歌手排在只火了一首的网络歌前面")
    func depth() {
        let pool = [song("L1", "x"), song("NET", "net"), song("STAR", "star")] + (1...8).map { song("S\($0)", "star") }
        // NET 的证据更强一点，但它的歌手只出现在一个歌单里；STAR 的歌手出现在 8 个歌单里
        let evidence = [ev("NET", "L1", .playlist, "p0"), ev("NET", "L1"), ev("STAR", "L1")] + (1...8).map { ev("S\($0)", "L1", .playlist, "p\($0)") }
        let mids = run(pool, liked: ["L1"], evidence) { $0.exploration = 1; $0.batchSize = 2; $0.maxPerArtist = 1 }.mids
        #expect(mids == ["STAR", "NET"])
    }

    @Test("很少听 Live、DJ 之类的版本时少推这些；喜欢的歌里常有就不扣分")
    func versions() {
        #expect(RecoEngine.versions(of: "七里香 (Live)") == [.live])
        #expect(RecoEngine.versions(of: "晴天（DJ版）") == [.remix])
        #expect(RecoEngine.versions(of: "后来 (0.8x)") == [.altered])
        #expect(RecoEngine.versions(of: "Alive").isEmpty && RecoEngine.versions(of: "海阔天空").isEmpty)

        let pool = [song("L1", "x", name: "甲"), song("L2", "x", name: "乙 (Live)"), song("A", "p", name: "丙 (Live)"), song("B", "q", name: "丁")]
        let evidence = [ev("A", "L1"), ev("A", "L1", .playlist, "pl"), ev("B", "L1")]
        #expect(run(pool, liked: ["L1"], evidence).mids.first == "B")
        #expect(run(pool, liked: ["L1", "L2"], evidence).mids.first == "A")
    }

    @Test("重排当前这一批时，刚推荐过的这批歌照样能留下")
    func keep() {
        let pool = [song("L1", "x"), song("A", "p"), song("B", "q")]
        let evidence = [ev("A", "L1"), ev("B", "L1")]
        var s = RecoSettings()
        s.familiarRatio = 0
        var input = RecoInput(
            songs: Dictionary(uniqueKeysWithValues: pool.map { ($0.mid, $0) }), likedMids: ["L1"], events: [], evidence: evidence,
            recentlyRecommended: ["A": NOW, "B": NOW], settings: s, now: NOW, random: { 0.5 }
        )
        #expect(RecoEngine.recommend(input).items.isEmpty)
        input.keep = ["A"]
        #expect(RecoEngine.recommend(input).items.map(\.song.mid) == ["A"])
    }

    @Test("给了种子时扰动按歌固定：去掉一首，其余的先后不变")
    func seeded() {
        let pool = [song("L1", "x")] + (1...12).map { song("C\($0)", "a\($0)") }
        let evidence = (1...12).map { ev("C\($0)", "L1") }
        func order(_ drop: Set<String>, random: Double) -> [String] {
            var s = RecoSettings()
            s.familiarRatio = 0
            var input = RecoInput(
                songs: Dictionary(uniqueKeysWithValues: pool.filter { !drop.contains($0.mid) }.map { ($0.mid, $0) }), likedMids: ["L1"], events: [],
                evidence: evidence, settings: s, now: NOW, random: { random }
            )
            input.seed = 42
            return RecoEngine.recommend(input).items.map(\.song.mid)
        }
        let all = order([], random: 0.1)
        #expect(Set(all).count == 12 && all != (1...12).map { "C\($0)" })
        #expect(order(["C3"], random: 0.9) == all.filter { $0 != "C3" })
    }

    @Test("按比例交错合并")
    func blend() {
        #expect(RecoEngine.blend([1, 2, 3, 4], [9, 8]) == [1, 9, 2, 3, 8, 4])
        #expect(RecoEngine.blend([1, 2], []) == [1, 2])
        #expect(RecoEngine.blend([], [7]) == [7])
    }

    @Test("本地点赞不双倍计分，取消喜欢不打成负分，秒切比晚切扣分更重")
    func affinityFixes() {
        let a = RecoEngine.affinity(
            likedMids: ["L1", "L2"],
            events: [
                event("L1", .like), // 已在 likedMids 里，不应叠成 2 分
                event("L3", .unlike), // 原本同步后取消喜欢，不应扣成 -1 伤及歌手
                event("FAST", .skip, 0.02), // 秒切
                event("LATE", .skip, 0.28), // 临近 0.3 才切
                event("SRCH", .complete, 1, 1, .search), // 主动搜索听完
                event("LIB", .complete, 1, 1, .library),
            ],
            now: NOW
        )
        #expect(a["L1"]!.score == 1)
        #expect(a["L2"]!.score == 1)
        #expect(a["L3"]!.score == 0)
        #expect(a["FAST"]!.score < a["LATE"]!.score && a["LATE"]!.score < 0)
        #expect(a["SRCH"]!.score > a["LIB"]!.score)
    }

    @Test("探索自适应无幸存者偏差：喜欢陌生歌手的推荐不会把探索名额误压缩")
    func adaptExploreNoSurvivorshipBias() {
        let pool = [song("L1", "x")] + (1...4).map { song("K\($0)", "x") } + (1...4).map { song("N\($0)", "n\($0)") }
            + [song("U1", "u1"), song("U2", "u2"), song("U3", "u3")]
        let evidence = (1...4).flatMap { [ev("K\($0)", "L1"), ev("N\($0)", "L1")] }
        // 用户喜欢了 3 首来自陌生歌手的推荐（因此这 3 首歌也进入了 likedMids）
        let events = ["U1", "U2", "U3"].flatMap { [event($0, .play), event($0, .like)] }
        let input = RecoInput(
            songs: Dictionary(uniqueKeysWithValues: pool.map { ($0.mid, $0) }),
            likedMids: ["L1", "U1", "U2", "U3"], events: events, evidence: evidence,
            settings: RecoSettings(), now: NOW, random: { 0.5 }
        )
        let model = RecoEngine.Model(input)
        // 陌生歌手全部命中喜欢，不应因为事后变熟而被误算进熟悉组导致 exploreFactor 下降
        #expect(model.exploreFactor == 1.0)
    }

    @Test("跨音源按作品继承证据与拉黑屏蔽，弹唱版识别为翻唱")
    func missingMetadataAndCrossSourceWorkKey() {
        let s1 = song("L1", "x", language: 1, date: "1995-01-01")
        // 老音源（无前缀）有证据和拉黑记录，新音源（p: 前缀）是同一首歌
        let oldGood = song("g1", "a", name: "好歌", language: 1, date: "1996-01-01")
        let newGood = song("p:g1", "a", name: "好歌", language: 1, date: "1996-01-01")
        let oldBad = song("b1", "d", name: "烂歌", language: 1, date: "1996-01-01")
        let newBad = song("p:b1", "d", name: "烂歌", language: 1, date: "1996-01-01")
        let pool = [s1, oldGood, newGood, oldBad, newBad]
        let evidence = [
            ev("g1", "L1"), ev("g1", "L1", .playlist, "pl1"),
            ev("p:b1", "L1"),
        ]
        var s = RecoSettings()
        s.familiarRatio = 0
        s.exploration = 1
        s.tasteMatch = 1
        s.freshness = 0
        var input = RecoInput(
            songs: Dictionary(uniqueKeysWithValues: pool.map { ($0.mid, $0) }),
            likedMids: ["L1"], events: [event("b1", .dislike)], evidence: evidence,
            settings: s, now: NOW, random: { 0.5 }
        )
        // 模拟切到新插件后老无前缀歌曲不可播放
        input.playable = { !$0.mid.hasPrefix("g") && !$0.mid.hasPrefix("b") }
        let r = RecoEngine.recommend(input)
        // p:g1 继承了老 g1 的证据进入推荐；p:b1 继承了老 b1 的拉黑被屏蔽
        #expect(r.mids.contains("p:g1"))
        #expect(!r.mids.contains("p:b1"))
        // 弹唱版被识别为翻唱版本
        #expect(RecoEngine.versions(of: "爱如潮水 (弹唱版)").contains(.cover))
    }

    @Test("短期会话实时重排：刚刚点赞的同风格/同来源立刻提权，且重排延续已播歌手上限")
    func sessionBoostAndPlayedInBatch() {
        let pool = [
            song("L1", "x"),
            song("JUST_LIKED", "hot", language: 1, date: "1996-01-01"),
            song("SIBLING", "hot2", language: 1, date: "1997-01-01"),
            song("PLAIN", "other", language: 0, date: "2015-01-01"),
            song("CAP1", "capped"), song("CAP2", "capped"), song("CAP3", "capped"),
        ]
        // JUST_LIKED 与 SIBLING 来自同一公开歌单且同为 90 年代粤语；PLAIN 同为陌生歌手但风格无关
        let evidence = [
            ev("JUST_LIKED", "L1", .playlist, "pl90"),
            ev("SIBLING", "L1", .playlist, "pl90"),
            ev("PLAIN", "L1", .playlist, "pl15"),
            ev("CAP2", "L1"), ev("CAP3", "L1"),
        ]
        var s = RecoSettings()
        s.familiarRatio = 0
        s.exploration = 1
        s.maxPerArtist = 1
        var input = RecoInput(
            songs: Dictionary(uniqueKeysWithValues: pool.map { ($0.mid, $0) }),
            likedMids: ["L1", "JUST_LIKED"],
            events: [PlayEvent(mid: "JUST_LIKED", type: .like, ratio: 0, source: .reco, ts: NOW - 60_000)], // 1 分钟前刚点赞
            evidence: evidence, settings: s, now: NOW, random: { 0.5 }
        )
        // CAP1 已经在当前这一批里播过了，maxPerArtist = 1 时剩余部分不应再排入 CAP2 / CAP3
        input.playedInBatch = [pool[4]]
        let r = RecoEngine.recommend(input)
        #expect(!r.mids.contains("CAP2") && !r.mids.contains("CAP3"))
        #expect(r.mids.first == "SIBLING")
    }

    @Test("选歌多样性避免同歌单扎堆，熟歌通道遵守冷却且排除未听过的导入歌")
    func diversityAndFamiliarGuards() {
        // 4 首都在同一个歌单 plA，1 首在 plB（证据略低一点），多样性重排应避免前几首全挤在 plA
        var s1 = song("A1", "a1"); s1.albumMid = "albA"
        var s2 = song("A2", "a2"); s2.albumMid = "albA" // 同专辑
        let s3 = song("B1", "b1")
        let pool = [song("L1", "x"), song("IMP", "imp"), song("COOL", "cool"), s1, s2, s3]
        let evidence = [
            ev("A1", "L1", .playlist, "plA"), ev("A2", "L1", .playlist, "plA"), ev("B1", "L1", .playlist, "plB"),
        ]
        var settings = RecoSettings()
        settings.batchSize = 10
        settings.familiarRatio = 0.5
        settings.exploration = 1
        var input = RecoInput(
            songs: Dictionary(uniqueKeysWithValues: pool.map { ($0.mid, $0) }),
            likedMids: ["L1", "IMP", "COOL"], events: [], evidence: evidence,
            recentlyRecommended: ["COOL": NOW - 2 * DAY], settings: settings, now: NOW, random: { 0.5 }
        )
        input.importedMids = ["IMP"]
        let r = RecoEngine.recommend(input)
        let freshMids = r.items.filter { $0.kind == .new }.map(\.song.mid)
        // B1 来自不同歌单和不同专辑，应插到同专辑同歌单的 A2 之前
        #expect(freshMids.firstIndex(of: "B1")! < freshMids.firstIndex(of: "A2")!)
        let famMids = r.items.filter { $0.kind == .familiar }.map(\.song.mid)
        // IMP 仅在导入歌单且未听过、COOL 在冷却期内，都不应出现在熟歌通道
        #expect(famMids == ["L1"])
    }

    @Test("种子采样按歌手去重，并为小众子口味保留名额")
    func stratifiedSeeds() {
        var pool: [Song] = []
        var liked: [String] = []
        // 主流：10 首同年代国语（含同歌手多首）
        for i in 1...10 {
            let s = song("M\(i)", i <= 5 ? "jay" : "m\(i)", language: 0, date: "2015-01-01")
            pool.append(s)
            liked.append(s.mid)
        }
        // 小众：2 首日语 90 年代
        for i in 1...2 {
            let s = song("J\(i)", "jp\(i)", language: 3, date: "1995-01-01")
            pool.append(s)
            liked.append(s.mid)
        }
        let dict = Dictionary(uniqueKeysWithValues: pool.map { ($0.mid, $0) })
        let a = RecoEngine.affinity(likedMids: liked, events: [], now: NOW)
        let picked = RecoEngine.pickSeeds(a, songs: dict, expandedAt: [:], count: 4, now: NOW, random: { 0.5 })
        #expect(picked.count == 4)
        // 歌手 jay 最多只被抽中 1 首
        #expect(picked.filter { dict[$0]?.singers.first?.key == "jay" }.count <= 1)
        // 小众日语子口味至少拿到 1 个扩充名额
        #expect(picked.contains { $0.hasPrefix("J") })
    }
}
