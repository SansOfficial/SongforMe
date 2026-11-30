import Testing
@testable import SongforMeKit

@Suite("粤语注音")
struct CantoneseTests {
    @Test("按字注粤拼，繁体简体都认，英文原样留着、标点去掉")
    func romanize() {
        #expect(Cantonese.romanize("我哋一齊走過") == "ngo dei jat cai zau gwo")
        #expect(Cantonese.romanize("我哋一齐走过") == "ngo dei jat cai zau gwo")
        #expect(Cantonese.romanize("我哋一齊", tones: true) == "ngo5 dei6 jat1 cai4")
        #expect(Cantonese.romanize("Hello，你好！") == "Hello nei hou")
    }

    @Test("多音字按词分辨")
    func polyphones() {
        #expect(Cantonese.romanize("行街") == "haang gaai")
        #expect(Cantonese.romanize("银行") == "ngan hong")
        #expect(Cantonese.romanize("长大") == "zoeng daai")
        #expect(Cantonese.romanize("音乐") == "jam ngok")
        #expect(Cantonese.romanize("快乐") == "faai lok")
    }

    @Test("署名行不注音；有粤语用字的歌词认得出来")
    func annotate() {
        let lines = Lyrics.parse("[00:00.00]囍帖街 - 谢安琪\n[00:01.00]词：黄伟文\n[00:05.00]忘掉种过的花\n[00:09.00]Oh yeah")
        let done = Cantonese.annotate(lines)
        #expect(done.map(\.roma) == [nil, nil, "mong diu zung gwo dik faa", nil])
        #expect(!Cantonese.looksCantonese(lines))
        #expect(Cantonese.looksCantonese(Lyrics.parse("[00:01.00]你係唔係真嘅愛我")))
    }
}
