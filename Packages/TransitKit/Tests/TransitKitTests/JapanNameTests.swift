import Testing
@testable import TransitKit

@Suite struct 日本站名 {
    private let database = StationDatabase.shared

    @Test func 三种译名() {
        let name = database.japanName("新御茶ノ水", context: "千代田線")
        #expect(name?.english == "Shin-Ochanomizu")
        #expect(name?.simplified == "新御茶之水")
        #expect(name?.traditional == "新御茶之水")
        #expect(database.japanName("渋谷", context: nil)?.simplified == "涩谷")
        #expect(database.japanName("渋谷", context: nil)?.traditional == "澀谷")
        #expect(database.japanName("東海道線", context: nil)?.english == "Tōkaidō Main Line")
    }

    /// 同名的车站读法不同，要看是哪条线；分不清时不写英文
    @Test func 同名不同读() {
        #expect(database.japanName("日本橋", context: "銀座線")?.english == "Nihombashi")
        #expect(database.japanName("日本橋", context: "6号線(堺筋線)")?.english == "Nippombashi")
        #expect(database.japanName("日本橋", context: nil)?.english == nil)
        #expect(database.japanName("日本橋", context: "銀座線")?.simplified == "日本桥")
        #expect(database.japanName("神戸", context: "わたらせ渓谷線")?.english == "Gōdo")
    }

    /// 假名站名用运营方官网的中文名，两家写法不同的按线路分
    @Test func 官方中文名() {
        #expect(database.japanName("すずかけ台", context: nil)?.simplified == "铃悬台")
        #expect(database.japanName("こどもの国", context: "こどもの国線")?.simplified == "儿童之国")
        #expect(database.japanName("こどもの国", context: "蒲郡線")?.simplified == "子供之国")
    }

    @Test func 公司() {
        let bus = database.japanName("神戸市バス", context: "")
        #expect(bus?.english == "Kobe City Bus")
        #expect(bus?.simplified == "神户市巴士")
        #expect(bus?.traditional == "神戶市巴士")
        #expect(database.japanName("東京地下鉄", context: nil)?.english == "Tokyo Metro")
    }

    /// 官网与逐字转换不同的，以官网为准；官网只写罗马字的用通行写法
    @Test func JR北海道() {
        #expect(database.japanName("余市", context: nil)?.traditional == "余市")
        #expect(database.japanName("ニセコ", context: nil)?.simplified == "新雪谷")
        #expect(database.japanName("新千歳空港", context: nil)?.simplified == "新千岁机场")
    }

    /// 官网没有中文名的，用通行写法
    @Test func 通行写法() {
        #expect(database.japanName("ほくほく線", context: nil)?.simplified == "北北线")
        #expect(database.japanName("ほっとゆだ", context: nil)?.traditional == "安心湯田")
    }

    @Test func 没有的返回空() {
        #expect(database.japanName("朝天门", context: nil) == nil)
    }
}
