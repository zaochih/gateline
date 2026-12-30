import Testing
@testable import TransitKit

@Suite struct 繁体站名 {
    private let database = StationDatabase.shared

    @Test func 逐字转换() {
        #expect(database.traditionalName("重庆北站南广场", city: "6900") == "重慶北站南廣場")
        #expect(database.traditionalName("10号线", city: "重庆") == "10號線")
        #expect(database.traditionalName("凯旋路电梯", city: "6900") == "凱旋路電梯")
        #expect(database.traditionalName("九公里", city: "6900") == "九公里")
    }

    @Test func 一对多的字按地名写() {
        #expect(database.traditionalName("沈阳站", city: "沈阳") == "瀋陽站")
        #expect(database.traditionalName("沈杜公路", city: "上海") == "沈杜公路")
        #expect(database.traditionalName("台州西", city: "台州") == "台州西")
        #expect(database.traditionalName("丰台站", city: "北京") == "豐臺站")
        #expect(database.traditionalName("咸水沽北", city: "天津") == "鹹水沽北")
        #expect(database.traditionalName("咸阳路", city: "天津") == "咸陽路")
    }

    /// 没考证过的不猜，日文不动
    @Test func 不能转的返回空() {
        #expect(database.traditionalName("没有的后站", city: "6900") == nil)
        #expect(database.traditionalName("国際センター", city: nil) == nil)
        #expect(database.traditionalName("国際センター", city: "日本") == nil)
    }
}
