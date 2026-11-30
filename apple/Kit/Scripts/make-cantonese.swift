// 从 rime-cantonese 的粵拼詞庫生成 Sources/SongforMeKit/Resources/cantonese.txt（粤语歌词注音用）。
//
// 词库：https://github.com/rime/rime-cantonese ，CC BY 4.0。用法：
//   swift Scripts/make-cantonese.swift <放着 jyut6ping3.chars.dict.yaml 和 jyut6ping3.words.dict.yaml 的文件夹> <commit>
//
// 生成的文件只留两样东西：
//   每个字最常用的读音；
//   逐字读出来不对的词（多音字在词里读另一个音），注音时按最长的词优先匹配。
// 原文是繁体，另外按简体写法再存一份，简体歌词也能查到。

import Foundation

let args = CommandLine.arguments
guard args.count == 3 else {
    print("用法：swift Scripts/make-cantonese.swift <词库文件夹> <commit>")
    exit(1)
}
let dir = URL(filePath: args[1])
let out = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/SongforMeKit/Resources/cantonese.txt")

/// 词库正文：跳过 “...” 之前的文件头和注释
func rows(_ name: String) throws -> [[String]] {
    let text = try String(contentsOf: dir.appending(path: name), encoding: .utf8)
    guard let body = text.range(of: "\n...\n") else { throw NSError(domain: "格式不对：\(name)", code: 1) }
    return text[body.upperBound...].split(separator: "\n").compactMap { line in
        if line.hasPrefix("#") { return nil }
        let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        return cols.count >= 2 && !cols[0].isEmpty && !cols[1].isEmpty ? cols : nil
    }
}

func simplified(_ s: String) -> String { s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s }

func weight(_ cols: [String]) -> Double {
    guard cols.count >= 3, cols[2].hasSuffix("%"), let p = Double(cols[2].dropLast()) else { return 100 }
    return p
}

let charRows = try rows("jyut6ping3.chars.dict.yaml")
let wordRows = try rows("jyut6ping3.words.dict.yaml").filter { $0[0].count > 1 && $0[0].count == $0[1].split(separator: " ").count }

// 每个读音在词里出现了多少次（繁体、简体写法合在一起算）。挑一个字的默认读音主要看它：
// 比如简体“种”既是“種”又是一个读 cung4 的姓，词里几乎都是“種”的读音
var usage: [String: Int] = [:]
for w in wordRows {
    for (c, r) in zip(w[0], w[1].split(separator: " ")) {
        for key in Set([String(c), simplified(String(c))]) { usage["\(key) \(r)", default: 0] += 1 }
    }
}

// 每个字（繁体和简体写法）→ 候选读音和分数
var candidates: [String: [(reading: String, score: Double)]] = [:]
for (i, row) in charRows.enumerated() {
    let reading = row[1]
    // 扩展区的生僻字歌词里用不到，不占地方
    for key in Set([row[0], simplified(row[0])]) where key.count == 1 && key.unicodeScalars.first!.value < 0x10000 {
        // 词里出现得多的优先；词里都没有时看词库标的常用程度，再一样就按词库里的先后
        let score = Double(usage["\(key) \(reading)"] ?? 0) * 1000 + weight(row) - Double(i) * 1e-6
        candidates[key, default: []].append((reading, score))
    }
}
var chars: [String: String] = [:]
for (c, list) in candidates { chars[c] = list.max { $0.score < $1.score }!.reading }
// 简体一个字对应好几个繁体字时，歌词里单独出现多半是这个意思：“只”是“只有”的只不是“一隻”，“里”是“裏”不是“公里”
let lyricsSense = ["只": "zi2", "里": "leoi5"]
chars.merge(lyricsSense) { $1 }

// 逐字读法和词里的读法不一样的词才留下
var words: [String: String] = [:]
for w in wordRows {
    for key in [w[0], simplified(w[0])] where key.count == w[0].count && words[key] == nil {
        let plain = key.map { chars[String($0)] ?? "?" }
        if !plain.contains("?"), plain.joined(separator: " ") != w[1] { words[key] = w[1] }
    }
}

var text = """
# 粤语读音，由 Scripts/make-cantonese.swift 生成，不要手改。
# 来源：rime-cantonese（https://github.com/rime/rime-cantonese ，commit \(args[2])），CC BY 4.0（https://creativecommons.org/licenses/by/4.0/）。
# 改动：只留常用字区每个字最常用的读音和逐字读法不对的词，另加简体写法。
# 每行：字或词<Tab>粤拼（带声调，空格隔开）

"""
for (k, v) in chars.sorted(by: { $0.key < $1.key }) { text += "\(k)\t\(v)\n" }
for (k, v) in words.sorted(by: { $0.key < $1.key }) { text += "\(k)\t\(v)\n" }
try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try text.write(to: out, atomically: true, encoding: .utf8)
print("字 \(chars.count)，词 \(words.count)，\(text.utf8.count / 1024) KB → \(out.path)")
