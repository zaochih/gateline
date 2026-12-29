import Foundation

/// 按拼音找汉字，做法同脚上公交：全拼从任一字开头匹配，首字母可从中间开始。"beizhan"、"bz" 都能找到「重庆北站」。
public struct PinyinKey: Sendable {
    /// 每个字的读音，多数只有一种
    private let options: [[String]]

    public init(_ text: String) {
        let characters = text.filter { $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } }
        options = characters.map { character in
            if let readings = Self.readings[character] { return readings }
            let latin = String(character).applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)
            return [(latin ?? "").lowercased()]
        }
    }

    /// 站名里常见的多音字，哪种读法都能找到。系统给的读音不在其中的也列在这里。
    private static let readings: [Character: [String]] = [
        "重": ["chong", "zhong"], "长": ["chang", "zhang"], "行": ["hang", "xing"], "乐": ["le", "yue"], "厦": ["xia", "sha"],
        "都": ["du", "dou"], "朝": ["chao", "zhao"], "番": ["pan", "fan"], "藏": ["zang", "cang"], "六": ["liu", "lu"],
        "蚌": ["beng", "bang"], "堡": ["bao", "pu", "bu"], "埔": ["pu", "bu"], "单": ["dan", "shan"], "圩": ["wei", "xu"],
        "陂": ["bei", "pi", "po"], "弹": ["dan", "tan"], "会": ["hui", "kuai"], "浒": ["hu", "xu"], "泊": ["bo", "po"],
        "洞": ["dong", "tong"], "车": ["che", "ju"], "传": ["chuan", "zhuan"], "大": ["da", "dai"], "柏": ["bai", "bo"],
        "地": ["di", "de"], "校": ["xiao", "jiao"], "便": ["bian", "pian"], "调": ["diao", "tiao"],
    ]

    /// `letters` 须先经 `query` 整理
    public func matches(_ letters: String) -> Bool {
        options.indices.contains { initials(from: $0, letters) || spells(from: $0, letters[...]) }
    }

    private func initials(from start: Int, _ letters: String) -> Bool {
        letters.count <= options.count - start && zip(letters, options[start...]).allSatisfy { letter, readings in readings.contains { $0.first == letter } }
    }

    private func spells(from index: Int, _ letters: Substring) -> Bool {
        guard index < options.count else { return letters.isEmpty }
        return options[index].contains { reading in
            !reading.isEmpty && (reading.hasPrefix(letters) || letters.hasPrefix(reading) && spells(from: index + 1, letters.dropFirst(reading.count)))
        }
    }

    /// 输入的是拼音时返回小写字母，否则为空。只有一个字母时命中太多，不算；ü 在输入法里打 v，读音里写成 u。
    public static func query(_ text: some StringProtocol) -> String? {
        let letters = String(text.lowercased().filter { !"'’".contains($0) }.map { "vü".contains($0) ? "u" : $0 })
        return letters.count > 1 && letters.allSatisfy { ("a"..."z").contains($0) } ? letters : nil
    }

    /// 按空格分词。输入法组字途中在音节间放的是 U+2006，不算分词。
    public static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\u{2006}", with: "").split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
