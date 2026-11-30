import Foundation

// 粤语歌词注音：按字查粤拼，多音字靠词语分辨（同一个字在词里读另一个音时，词表里有这个词），
// 一句里按最长的词优先匹配。读音表是 Resources/cantonese.txt，由 Scripts/make-cantonese.swift 从 rime-cantonese 生成。

public enum Cantonese {
    /// 字或词 → 粤拼（带声调，空格隔开）
    private static let table: (readings: [String: String], longest: Int) = {
        guard let url = Bundle.module.url(forResource: "cantonese", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return ([:], 1) }
        var readings: [String: String] = [:]
        var longest = 1
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let key = String(line[..<tab])
            readings[key] = String(line[line.index(after: tab)...])
            longest = max(longest, key.count)
        }
        return (readings, longest)
    }()

    /// 粤语里才用的字，歌词里有这些多半是粤语歌
    private static let markers = Set("嘅咗哋冇喺啲嚟佢乜嘢畀俾睇攰唔噉咁嗰啱揾搵")

    /// 一句话的粤拼，字之间空格隔开；英文和数字原样留着，标点去掉。tones：带不带声调数字
    public static func romanize(_ text: String, tones: Bool = false) -> String {
        let (readings, longest) = table
        let chars = Array(text)
        var out: [String] = []
        var latin = ""
        func flush() {
            if !latin.isEmpty { out.append(latin) }
            latin = ""
        }
        func add(_ reading: Substring) {
            out.append(tones ? String(reading) : String(reading.filter { !$0.isNumber }))
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if readings[String(c)] != nil || c.unicodeScalars.first?.properties.isIdeographic == true {
                flush()
                var len = min(longest, chars.count - i)
                while len > 1, readings[String(chars[i..<i + len])] == nil { len -= 1 }
                if let r = readings[String(chars[i..<i + len])] {
                    r.split(separator: " ").forEach(add)
                } else {
                    out.append(String(c)) // 读音表里没有的字原样留着
                }
                i += len
            } else {
                if c.isLetter || c.isNumber || c == "'" { latin.append(c) } else { flush() }
                i += 1
            }
        }
        flush()
        return out.joined(separator: " ")
    }

    /// 歌词看起来是不是粤语写的（很多粤语歌用书面语写，这只是补充；主要靠歌曲本身标的语种）
    public static func looksCantonese(_ lines: [LyricLine]) -> Bool {
        lines.contains { $0.text.contains(where: markers.contains) }
    }

    /// 给每句带汉字的歌词加上粤拼；开头的“歌名 - 歌手”和“词：…”“曲：…”这类署名行不加
    public static func annotate(_ lines: [LyricLine]) -> [LyricLine] {
        let credit = /^[^：:]{1,8}[：:]/
        return lines.enumerated().map { i, line in
            var line = line
            let title = i == 0 && line.text.contains(" - ")
            if !title, line.text.contains(where: { $0.unicodeScalars.first?.properties.isIdeographic == true }), (try? credit.prefixMatch(in: line.text)) == nil {
                let roma = romanize(line.text)
                if !roma.isEmpty { line.roma = roma }
            }
            return line
        }
    }
}
