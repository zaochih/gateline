import Testing
@testable import TransitKit

@Suite struct 拼音检索 {
    private func finds(_ text: String, _ input: String) -> Bool {
        PinyinKey.query(input).map(PinyinKey(text).matches) ?? false
    }

    @Test(arguments: ["chongqingbeizhan", "beizhan", "beizh", "cqbz", "bz", "CQ", "bei'zhan"])
    func 全拼与首字母(input: String) { #expect(finds("重庆北站北广场", input)) }

    @Test(arguments: ["beiqing", "qc", "b", "北站", "1", ""])
    func 找不到(input: String) { #expect(!finds("重庆北站北广场", input)) }

    @Test(arguments: [("长安", "changan"), ("厦门北站", "xiamen"), ("世纪大厦", "dasha"), ("成都东客站", "chengdu"), ("番禺", "panyu"),
                      ("音乐学院", "yinyue"), ("欢乐谷", "huanle"), ("朝阳门", "chaoyang"), ("朝天门", "ctm"), ("支行", "zhihang"),
                      ("闵行开发区", "minhang"), ("西藏南路", "xizang"), ("弹子石", "danzishi"), ("绿博园", "lvbo"), ("女人街", "nvren")])
    func 多音字(text: String, input: String) { #expect(finds(text, input)) }

    @Test func 不是汉字的跳过() {
        #expect(finds("K101 路", "lu"))
        #expect(!finds("K101", "ka"))
    }

    @Test func 分词() {
        #expect(PinyinKey.words("bei\u{2006}zhan 2号线") == ["beizhan", "2号线"])
        #expect(PinyinKey.words("  ") == [])
    }
}
