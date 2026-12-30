import Testing
@testable import TransitKit

@Suite struct 英文站名 {
    private let database = StationDatabase.shared

    @Test func 按城市代码或城市名查() {
        #expect(database.englishName("朝天门", city: "6900") == "Chaotianmen")
        #expect(database.englishName("大礼堂", city: "重庆") == "Chongqing People's Auditorium")
        #expect(database.englishName("环线", city: "6900") == "Loop Line")
    }

    @Test func 线路号不必逐城列() {
        #expect(database.englishName("10号线", city: "1000") == "Line 10")
        #expect(database.englishName("S1号线", city: nil) == "Line S1")
        #expect(database.englishName("898路", city: "6900") == "Bus 898")
        #expect(database.englishName("夜23路", city: "2900") == "Night Bus 23")
        #expect(database.englishName("上海", city: "") == "Shanghai")
        #expect(database.englishName("八达通", city: "") == "Octopus")
        #expect(database.englishName("1号線(御堂筋線)", city: nil) == nil)
    }

    @Test func 拼音相同的城市写明省份() {
        #expect(database.englishName("福州", city: "") == "Fuzhou (Fujian)")
        #expect(database.englishName("抚州", city: "") == "Fuzhou (Jiangxi)")
        #expect(database.englishName("台州通", city: "") == "Taizhou Tong (Zhejiang)")
        #expect(database.englishName("泰州通", city: "") == "Taizhou Tong (Jiangsu)")
        #expect(database.englishName("武汉", city: "") == "Wuhan")
    }

    @Test func 数据日期() { #expect(database.date.wholeMatch(of: /20\d\d-\d\d-\d\d/) != nil) }

    @Test func 线路标志色() {
        #expect(database.lineColor("环线", city: "6900") == 0xF2A900)
        #expect(database.lineColor("3号线", city: "重庆") == 0x003DA5)
        #expect(database.lineColor("3号线", city: "上海") == 0xFCD600)
        #expect(database.lineColor("5号线", city: "2210") == nil) // 只有一处来源，没有收
        #expect(database.lineColor("3号线", city: nil) == nil)
    }

    /// 别的城市的同名站不能套用
    @Test func 没有的返回空() {
        #expect(database.englishName("朝天门", city: "1000") == nil)
        #expect(database.englishName("日根野", city: nil) == nil)
    }
}
