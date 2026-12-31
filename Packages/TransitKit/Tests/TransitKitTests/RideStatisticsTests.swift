import Foundation
import Testing
@testable import TransitKit

@Suite struct 乘车统计 {
    private func event(_ time: String, _ kind: String, _ line: String, _ station: String = "", _ direction: Direction? = nil, amount: Int = 0, city: String? = "6900") -> Event {
        Event(date: ChinaTime.date(time)!, amount: amount, balance: nil, isTopUp: kind == "充值", direction: direction,
              stop: Stop(city: city, kind: kind, line: line, station: station), isKnown: true, terminal: "", raw: [])
    }

    /// 从旧到新写，存成从新到旧
    private func wallet(_ events: [Event]) -> Wallet {
        Wallet(name: "", currency: "CNY", events: events.reversed())
    }

    @Test func 进出站算一趟() {
        let statistics = RideStatistics([[wallet([
            event("20261201080000", "地铁", "1号线", "甲", .entry),
            event("20261201083000", "地铁", "2号线", "乙", .exit, amount: 300),
            event("20261201090000", "公交", "126", amount: 200),
            event("20261201100000", "充值", "", amount: 5000),
            event("20261201180000", "地铁", "2号线", "乙", .entry),
        ])]], in: nil)
        #expect(statistics.rides == 3)
        #expect(statistics.spent == ["CNY": 500])
        #expect(statistics.stations.map(\.name) == ["乙", "甲"])
        #expect(statistics.stations.map(\.count) == [2, 1])
        #expect(statistics.lines.first?.name == "2号线")
        #expect(statistics.lines.contains { $0.name == "126路" })
        #expect(statistics.kinds.map(\.count) == [2, 1])
        #expect(statistics.cities.map(\.count) == [3])
    }

    @Test func 不是乘车的不算() {
        let statistics = RideStatistics([[wallet([
            event("20261201080000", "地铁", "1号线", "甲", .entry), // 没进成
            event("20261201080100", "地铁", "1号线", "甲"),
            event("20261201080200", "地铁", "1号线", "甲", .entry),
            event("20261201081000", "地铁", "1号线", "甲", .exit, amount: 300),
            event("20261201090000", "便利店", "", amount: 500),
        ])]], in: nil)
        #expect(statistics.rides == 1)
        #expect(statistics.stations.map(\.count) == [1])
        #expect(statistics.spent == ["CNY": 300])
    }

    /// 上海实卡：进站四分钟后在同一站取消
    @Test func 取消进站不算乘车() throws {
        let records = [
            "080000000018441802010018004400000000000000000009C420260210213414290012002900FFFFFFFF000000000000",
            "030000000018441A56010018004400000000000000000009C420260210213015290012002900FFFFFFFF000000000000",
        ].map { RawRecord(sfi: 0x1E, hex: $0) }
        let wallet = try #require(CardDecoder().wallets(CardSnapshot(readAt: Date(), wallets: [RawWallet(application: .tUnion, balance: 2500, records: records)])).first)
        #expect(wallet.events.map(\.direction) == [.cancelledEntry, .entry])
        #expect(wallet.events.map(\.stop.station) == ["上海财经大学", "上海财经大学"])
        #expect(wallet.otherEnd(of: 0) == wallet.events[1] && wallet.otherEnd(of: 1) == wallet.events[0])
        var elsewhere = wallet
        elsewhere.events[0].stop.station = "复旦大学"
        #expect(elsewhere.otherEnd(of: 0) == nil && elsewhere.otherEnd(of: 1) == nil)
        let statistics = RideStatistics([[wallet]], in: nil)
        #expect(statistics.rides == 0 && statistics.stations.isEmpty)
    }

    /// 核销那条的结构取自深圳实卡，时间已改，进站与出站是照它的写法编的
    @Test func 深圳商务车厢核销不算取消进站() throws {
        let exit = "040000000244014008010000000000003F0000012C000003E820261219164845584012215840FFFFFFFF000000000000"
        let check = "080000000244011008010000000000003F000000000000051420261219161207584012215840FFFFFFFF000000000000"
        let entry = "030000000244011001010000000000003F000000000000051420261219160845584012215840FFFFFFFF000000000000"
        func wallet(_ journeys: [String]) throws -> Wallet {
            let records = journeys.map { RawRecord(sfi: 0x1E, hex: $0) }
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: Date(), wallets: [RawWallet(application: .tUnion, balance: 1300, records: records)])).first)
        }
        let whole = try wallet([exit, check, entry])
        #expect(whole.events.map(\.direction) == [.exit, .businessCheck, .entry])
        #expect(whole.events.map(\.isMidRideCheck) == [false, true, false])
        #expect(whole.events[1].stop.station == "岗厦北" && whole.events[1].stop.line == "14号线")
        #expect(whole.otherEnd(of: 0) == whole.events[2] && whole.otherEnd(of: 2) == whole.events[0])
        #expect(whole.otherEnd(of: 1) == nil)
        #expect(RideStatistics([[whole]], in: nil).rides == 1)
        // 别的城市的 08 不标，也不打断配对
        let elsewhere = try wallet([exit, check, entry].map { $0.replacingOccurrences(of: "584012215840", with: "441012214410") })
        #expect(elsewhere.events[1].direction == nil)
        // 还没出站
        let riding = try wallet([check, entry])
        #expect(riding.otherEnd(of: 1) == nil)
        #expect(RideStatistics([[riding]], in: nil).rides == 1)
    }

    @Test func 取消进站只抵消同站的那次() {
        let statistics = RideStatistics([[wallet([
            event("20261201080000", "地铁", "1号线", "甲", .entry),
            event("20261201090000", "地铁", "2号线", "乙", .cancelledEntry), // 前面那次没读到
            event("20261201100000", "地铁", "2号线", "乙", .entry),
            event("20261201100400", "地铁", "2号线", "乙", .cancelledEntry),
            event("20261201101000", "地铁", "2号线", "乙", .entry),
            event("20261201103000", "地铁", "1号线", "丙", .exit, amount: 300),
        ])]], in: nil)
        #expect(statistics.rides == 2)
        #expect(Set(statistics.stations.map(\.name)) == ["甲", "乙", "丙"])
        #expect(statistics.stations.map(\.count) == [1, 1, 1])
    }

    @Test func 点开排名的趟数对得上() {
        let first = wallet([
            event("20261201080000", "地铁", "1号线", "甲", .entry), event("20261201083000", "地铁", "2号线", "乙", .exit, amount: 300),
            event("20261201090000", "公交", "126", amount: 200),
            event("20261201180000", "地铁", "2号线", "乙", .entry), event("20261201183000", "地铁", "1号线", "甲", .exit, amount: 300),
            event("20261202080000", "地铁", "11号线", "甲", .entry),
            event("20261202090000", "公交", "", amount: 200, city: nil),
        ])
        // 别的城市的同名线路与车站
        let second = wallet([event("20261203080000", "地铁", "1号线", "甲", .entry, city: "1000"), event("20261203083000", "地铁", "1号线", "丙", .exit, amount: 300, city: "1000")])
        let statistics = RideStatistics([[first, first], [second]], in: nil)
        for (category, ranks) in [(RideStatistics.Category.line, statistics.lines), (.station, statistics.stations), (.city, statistics.cities), (.kind, statistics.kinds)] {
            #expect(!ranks.isEmpty)
            for rank in ranks { #expect(statistics.trips(category, rank).count == rank.count) }
        }
        // 每一趟都认得出哪一头是本站
        for rank in statistics.stations {
            #expect(statistics.trips(.station, rank).allSatisfy { rank.isStation($0.start.stop) || rank.isStation($0.last.stop) })
        }
        #expect(statistics.lines.filter { $0.name == "1号线" }.count == 2)
        #expect(statistics.trips.map(\.card) == [0, 0, 0, 0, 0, 1])
        let route = statistics.favoriteRoute
        #expect(route.map { statistics.trips(between: $0.from, $0.to).count } == route?.count)
        let busiest = statistics.busiestDay
        #expect(busiest.map { statistics.trips(from: $0.day, to: $0.day).count } == busiest?.count)
    }

    @Test func 双钱包的同一笔只算一次() {
        let wallet = wallet([event("20261201090000", "公交", "126", amount: 200)])
        #expect(RideStatistics([[wallet, wallet]], in: nil).rides == 1)
        #expect(RideStatistics([[wallet], [wallet]], in: nil).rides == 2)
        #expect(RideStatistics([[wallet, wallet], [], [wallet]], in: nil).ridesByCard == [1, 0, 1])
    }

    @Test func 公司与认不出的不当线路() {
        let statistics = RideStatistics([[wallet([
            event("20261201090000", "公交", "西部公汽", amount: 200),
            event("20261201100000", "公交", "", amount: 200, city: nil),
            event("20261201110000", "公交", "凯旋路电梯", amount: 100),
        ])]], in: nil)
        #expect(statistics.rides == 3)
        #expect(statistics.lines.map(\.name) == ["凯旋路电梯"])
        #expect(statistics.cities.map(\.count) == [2])
        #expect(Set(statistics.kinds.map(\.name)) == ["公交", "电梯"])
    }

    @Test func 之最() {
        let statistics = RideStatistics([[wallet([
            event("20261201060000", "地铁", "1号线", "甲", .entry), event("20261201063000", "地铁", "1号线", "乙", .exit),
            event("20261201200000", "地铁", "1号线", "乙", .entry), event("20261201210000", "地铁", "1号线", "甲", .exit),
            event("20261203003000", "公交", "1"),
            event("20261205120000", "公交", "1"), event("20261206120000", "公交", "1"), event("20261207120000", "公交", "1"),
        ])]], in: nil)
        #expect(statistics.railDuration == 5400)
        #expect(statistics.longest?.start.stop.station == "乙")
        #expect(statistics.earliest?.date == ChinaTime.date("20261201060000"))
        #expect(statistics.latest?.date == ChinaTime.date("20261203003000"))
        #expect(statistics.latest.map { $0.isPastMidnight($0.last) } == true)
        #expect(statistics.latest?.travelDay == ChinaTime.date("20261202"))
        #expect(statistics.earliest.map { $0.isPastMidnight($0.start) } == false)
        #expect(statistics.favoriteRoute?.count == 2)
        #expect(statistics.busiestDay?.count == 2)
        #expect(statistics.longestStreak?.days == 3)
        #expect(statistics.longestStreak?.from == ChinaTime.date("20261205"))
    }

    @Test func 零点后出发的不算最早() {
        let night = [event("20270101000000", "地铁", "4号线", "甲", .entry), event("20270101004100", "地铁", "5号线", "乙", .exit)]
        #expect(RideStatistics([[wallet(night)]], in: nil).earliest == nil)
        #expect(RideStatistics([[wallet(night)]], in: nil).latest?.last.stop.station == "乙")
        let morning = event("20270102043000", "公交", "1")
        #expect(RideStatistics([[wallet(night + [morning])]], in: nil).earliest?.start == morning)
    }

    @Test(arguments: [("地铁", RideMode.rail), ("单轨", .rail), ("有轨电车", .rail), ("公交", .bus), ("BRT", .bus), ("轮渡", .other), ("扶梯", .other)])
    func 大类(kind: String, mode: RideMode) { #expect(RideMode(kind: kind) == mode) }

    @Test func 最晚看出站() {
        let statistics = RideStatistics([[wallet([
            event("20261201234000", "地铁", "1号线", "甲", .entry), event("20261202001000", "地铁", "1号线", "乙", .exit),
            event("20261203235000", "公交", "1"),
        ])]], in: nil)
        #expect(statistics.latest?.last.stop.station == "乙")
        #expect(statistics.latest?.travelDay == ChinaTime.date("20261201"))
        #expect(statistics.latest.map { $0.isPastMidnight($0.last) } == true)
    }

    @Test(arguments: [(StatisticsPeriod.today, 0), (.week, 7), (.month, 31), (.quarter, 14), (.halfYear, 7), (.year, 12)])
    func 柱子(period: StatisticsPeriod, count: Int) {
        let interval = period.interval(now: ChinaTime.date("20261229193000")!)
        let statistics = RideStatistics([[wallet([event("20261229080000", "公交", "1"), event("20261229090000", "公交", "1")])]], in: interval)
        let buckets = statistics.buckets(in: interval)
        #expect(buckets.count == count)
        #expect(buckets.reduce(0) { $0 + $1.trips.count } == (count == 0 ? 0 : 2))
    }

    @Test(arguments: [
        (StatisticsPeriod.today, "20261229000000", "20261230000000"),
        (.week, "20261228000000", "20270104000000"),
        (.month, "20261201000000", "20270101000000"),
        (.quarter, "20261001000000", "20270101000000"),
        (.halfYear, "20260629000000", "20261230000000"),
        (.lastYear, "20250101000000", "20260101000000"),
        (.year, "20260101000000", "20270101000000"),
    ]) func 时间段(period: StatisticsPeriod, start: String, end: String) {
        let interval = period.interval(now: ChinaTime.date("20261229193000")!)
        #expect(interval == DateInterval(start: ChinaTime.date(start)!, end: ChinaTime.date(end)!))
    }

    @Test func 自选含首尾两天() {
        let period = StatisticsPeriod.custom(ChinaTime.date("20261203120000")!, ChinaTime.date("20261201120000")!)
        let wallet = wallet([
            event("20261130235959", "公交", "1"), event("20261201000000", "公交", "1"),
            event("20261203235959", "公交", "1"), event("20261204000000", "公交", "1"),
        ])
        #expect(RideStatistics([[wallet]], in: period.interval()).rides == 2)
    }
}
