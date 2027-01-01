import Foundation
import Testing
@testable import TransitKit

@Suite struct 累计优惠 {
    private let now = ChinaTime.date("20261228200000")!

    private func ride(_ code: String, city: String = "2900", amount: Int, balance: Int, _ time: String, kind: String = "04", subtype: String = "01") -> RawRecord {
        RawRecord(sfi: 0x1E, hex: kind + "0000413100000001" + subtype + code.padding(toLength: 14, withPad: "0", startingAt: 0)
            + String(format: "%08X%08X", amount, balance) + time + city + String(repeating: "0", count: 28))
    }

    private func wallet(_ records: [RawRecord], balance: Int, city: String = "2900", kind: String = "01", files: [String: String] = [:]) -> Wallet {
        let management = ["17": "00000156" + city + city + "0001" + kind + "00"]
        let raw = RawWallet(application: .tUnion, balance: balance, files: management.merging(files) { $1 }, records: records)
        return CardDecoder().wallets(CardSnapshot(readAt: now, wallets: [raw]))[0]
    }

    @Test func 规则都读得出() {
        #expect(MonthlyDiscount.all.count == 8)
        #expect(MonthlyDiscount.all.allSatisfy { $0.tiers[0].from == 0 })
    }

    @Test func 对得上账才算完整() throws {
        let rides = [ride("00010011", amount: 5000, balance: 1000, "20261227080000"), ride("00010011", amount: 4500, balance: 6000, "20261202080000")]
        let old = ride("00010011", amount: 300, balance: 10500, "20261130080000")
        let total = try #require(wallet(rides + [old], balance: 1000).monthlyTotal(on: now))
        #expect(total.amount == 9500 && total.isComplete)
        #expect(total.tier.percent == 90 && total.next == nil)
        // 没有上个月的记录，或中间缺了一笔
        #expect(wallet(rides, balance: 1000).monthlyTotal(on: now)?.isComplete == false)
        #expect(wallet([rides[0], old], balance: 1000).monthlyTotal(on: now)?.isComplete == false)
        #expect(wallet(rides + [old], balance: 900).monthlyTotal(on: now)?.isComplete == false)
    }

    @Test func 档位的界线() {
        let beijing = MonthlyDiscount.all.first { $0.id == "beijing" }!
        func total(_ amount: Int) -> MonthlyTotal { MonthlyTotal(discount: beijing, amount: amount, isComplete: true) }
        #expect(total(9999).tier.percent == 100 && total(9999).next?.from == 10000)
        #expect(total(10000).tier.percent == 80)
        #expect(total(40000).tier.percent == 100 && total(40000).next == nil)
    }

    @Test func 只算本地普通卡与生效的规则() {
        let trip = [ride("00010011", amount: 400, balance: 1000, "20261227080000")]
        #expect(wallet(trip, balance: 1000).monthlyTotal(on: now) != nil)
        #expect(wallet(trip, balance: 1000, city: "1000").monthlyTotal(on: now) == nil)
        #expect(wallet(trip, balance: 1000, kind: "02").monthlyTotal(on: now) == nil)
        #expect(wallet(trip, balance: 1000).monthlyTotal(on: ChinaTime.date("20270102")!) == nil) // 新的一月
        #expect(wallet([ride("00010011", amount: 400, balance: 1000, "20261127080000")], balance: 1000).monthlyTotal(on: ChinaTime.date("20261128")!) == nil)
        #expect(wallet([ride("0981", amount: 200, balance: 1000, "20261227080000", kind: "06", subtype: "02")], balance: 1000).monthlyTotal(on: now) == nil)
    }

    @Test func 广州卡内累计() throws {
        let file = "000000" + "2612" + "00" + "0508" + "0000" + "1388" + "1F40"
        let total = try #require(wallet([], balance: 0, city: "5810", files: ["19R": file]).monthlyTotal(on: now))
        #expect(total.amount == 8000 && total.isComplete && total.tier.percent == 80)
        #expect(wallet([], balance: 0, city: "5810", files: ["19R": file]).monthlyTotal(on: ChinaTime.date("20270101")!) == nil)
    }

    @Test func 广佛通同享广州的优惠() throws {
        let guangzhou = try #require(MonthlyDiscount.all.first { $0.id == "guangzhou" })
        #expect(["5810", "5880"].allSatisfy(guangzhou.covers) && !["5820", "5890", nil].contains(where: guangzhou.covers))
        // 佛山的地铁与有轨电车计入，公交不算
        func counts(_ city: String, _ kind: String) throws -> Bool {
            var event = try #require(wallet([ride("00010011", amount: 400, balance: 1000, "20261227080000")], balance: 1000).events.first)
            event.stop = Stop(city: city, kind: kind, line: "", station: "")
            return guangzhou.counts(event)
        }
        #expect(try counts("5810", "公交") && counts("5810", "地铁") && counts("5880", "地铁") && counts("5880", "有轨电车"))
        #expect(try !counts("5880", "公交") && !counts("5820", "地铁"))
    }

    /// 两种钱包都按发卡城市；岭南通钱包读不出发卡地的仍按广州
    @Test func 别处的岭南通不显示累计() {
        let file = "000000" + "2612" + "00" + "0508" + "0000" + "1388" + "1F40"
        func lingnan(_ code: String) -> MonthlyTotal? {
            let info = String(repeating: "00", count: 49) + code
            let raw = RawWallet(application: .lingnan, balance: 0, files: ["15": info, "08R": file])
            return CardDecoder().wallets(CardSnapshot(readAt: now, wallets: [raw]))[0].monthlyTotal(on: now)
        }
        #expect(lingnan("01")?.amount == 8000 && lingnan("11")?.amount == 8000 && lingnan("")?.amount == 8000)
        for code in [48, 53, 64, 72, 80, 82, 83, 84, 85, 86, 87, 89, 96, 97] { #expect(lingnan(String(format: "%02X", code)) == nil) }
    }

    @Test func 交通联合的广佛通算得出累计() {
        let rides = [ride("3243003", city: "5880", amount: 500, balance: 1000, "20261227080000")]
        let total = wallet(rides, balance: 1000, city: "5880").monthlyTotal(on: now)
        #expect(total?.amount == 500 && total?.discount.id == "guangzhou")
    }

    /// 样例取自 TU-Reader 的 TECHNICAL.md
    @Test func 杭州卡内累计() {
        let raw = RawWallet(application: .tUnion, balance: 0, files: ["17": "00000156" + "3310" + "3310" + "00010100", "19R2": "062EFA02" + "20240615" + "001860" + "03CA"])
        #expect(MonthlyStatistic(raw)?.month == "202406")
        #expect(MonthlyStatistic(raw)?.amount == 970)
    }

    @Test func 成都卡内累计() {
        let blank = String(repeating: "00", count: 37)
        let raw = RawWallet(application: .tianfu, balance: 0, files: ["1AR2": blank + "0012" + "004E20" + "00000000" + "2612" + "000000"])
        #expect(MonthlyStatistic(raw)?.month == "202612" && MonthlyStatistic(raw)?.amount == 20000)
        #expect(MonthlyStatistic(RawWallet(application: .tianfu, balance: 0, files: ["1AR2": String(repeating: "00", count: 51)])) == nil)
    }
}

/// 依次给出预设的回应，并记下发出的命令。
private actor Script: CardChannel {
    var responses: [CardResponse]
    private(set) var sent: [CardCommand] = []
    init(_ responses: [CardResponse]) { self.responses = responses }
    func transmit(_ command: CardCommand) async throws -> CardResponse {
        sent.append(command)
        return responses.removeFirst()
    }
}

@Suite struct 续传 {
    private let command = CardCommand.readBinary(sfi: 0x15)

    @Test func 长度不对时重发() async throws {
        let script = Script([.init(data: [], status: 0x6C10), .init(data: [1, 2], status: 0x9000)])
        let response = try await ChainingChannel(script).transmit(command)
        #expect(response == .init(data: [1, 2], status: 0x9000))
        #expect(await script.sent.map(\.le) == [0, 0x10])
        #expect(await script.sent[1].ins == 0xB0)
    }

    @Test func 接着取余下的数据() async throws {
        let script = Script([.init(data: [1], status: 0x6102), .init(data: [2, 3], status: 0x6101), .init(data: [4], status: 0x9000)])
        #expect(try await ChainingChannel(script).transmit(command) == .init(data: [1, 2, 3, 4], status: 0x9000))
        #expect(await script.sent.map(\.ins) == [0xB0, 0xC0, 0xC0])
        #expect(await script.sent.map(\.le) == [0, 2, 1])
    }

    @Test func 出错原样返回() async throws {
        let script = Script([.init(data: [], status: 0x6A82)])
        #expect(try await ChainingChannel(script).transmit(command).status == 0x6A82)
    }
}

private struct FakeFeliCa: FeliCaChannel {
    var identifier: Bytes = [0x01, 0xAB]
    var systemCode: Bytes
    var blocks: [Bytes: [Bytes]]
    func hasServices(_ services: [Bytes]) async throws -> [Bool] { services.map { blocks[$0] != nil } }
    func readBlock(_ number: UInt8, service: Bytes) async throws -> Bytes? {
        blocks[service].flatMap { Int(number) < $0.count ? $0[Int(number)] : nil }
    }
}

@Suite struct FeliCa {
    @Test func 日本卡的品牌() async throws {
        func name(_ services: [Bytes]) async throws -> String? {
            var blocks: [Bytes: [Bytes]] = [[0x8B, 0x00]: [Bytes(hex: "00000000000000000000000A00000000")!]]
            for service in services { blocks[service] = [] }
            return CardDecoder().wallets(try await FeliCaReader(channel: FakeFeliCa(systemCode: [0x00, 0x03], blocks: blocks)).read()).first?.name
        }
        #expect(try await name([[0x08, 0x18]]) == "Suica")
        #expect(try await name([[0x4A, 0x25]]) == "はやかけん")
        // 没有或对上两家的不猜
        #expect(try await name([]) == "日本交通 IC 卡")
        #expect(try await name([[0x08, 0x18], [0xC8, 0x1C]]) == "日本交通 IC 卡")
    }

    @Test func 卡名都在卡名库() {
        for brand in FeliCaReader.brands { #expect(StationDatabase.shared.cardName(key: brand.key) != nil) }
        for key in ["octopus", "xiamen-etong", CardInfo.changtong] { #expect(StationDatabase.shared.cardName(key: key) != nil) }
        #expect(Application.allCases.map(\.name) == ["交通联合", "城市一卡通", "深圳通", "武汉通", "天府通", "岭南通"])
    }

    @Test func 日本() async throws {
        let ride = Bytes(hex: "160100023599E30AE408DC0500000000")! // 2026-12-25
        let topUp = Bytes(hex: "08020000359800000000E80300000000")!
        let card = FakeFeliCa(systemCode: [0x00, 0x03], blocks: [
            [0x8B, 0x00]: [Bytes(hex: "0000000000000000000000DC05000000")!],
            [0x0F, 0x09]: [ride, Bytes(repeating: 0, count: 16), topUp],
        ])
        let wallet = try #require(try await FeliCaReader(channel: card).read().feliCa)
        #expect(wallet.number == "01AB" && wallet.balance == 1500 && wallet.currency == "JPY")
        #expect(wallet.entries.map(\.balance) == [1500, 1000])
        #expect(wallet.entries.map(\.isTopUp) == [false, true])
        #expect(wallet.entries.map(\.raw) == [ride.hex, topUp.hex])
        #expect(wallet.entries[0].date == ISO8601DateFormatter().date(from: "2026-12-25T00:00:00+09:00"))
    }

    /// CoreExtendedNFC（MIT）测试里的一张真卡，2024 年 5 月在关西
    private static let kansai = """
        C746000030B59825DCAD1B0000006F00 1601000230B563237024A80000006E00 1601000230B501E66323740200006C00 1601001730B5D470FABBA80500006AA0 \
        050F000F30B40E38011F7808000068A0 1601000230B401FB01F84A0900006700 1601000230B401E601FBF40900006500 C746000030B44F05E0AB2E0C00006300 \
        1601000230B381248117C70D000062A0 1601000230B3812A8123E90E000060A0 1601000230B363110C0CD90F00005E00 1601000230B363136311191100005C00 \
        1601000230B363116313A51100005A00 1601000230B301E86311311200005800 1601000230B38117811C1114000056A0 0802000030B381170000011500005480 \
        1601000230B2812A81177901000053A0 C846000030B2A5C869709B0200005100 1601000230B2811C81288B03000050A0 1601000230B28117811C7B0400004EA0
        """.split(separator: " ").compactMap { FeliCaReader.entry(hex: String($0)) }

    private func wallet(_ entries: [FeliCaWallet.Entry]) -> Wallet {
        CardDecoder(database: .shared).wallets(CardSnapshot(readAt: .now, wallets: [], feliCa: FeliCaWallet(
            name: "日本交通 IC 卡", number: "01", balance: 27, currency: "JPY", entries: entries)))[0]
    }

    @Test func 日本的车站与车费() {
        let wallet = wallet(Self.kansai)
        let events = wallet.events
        #expect(events.count == 20)
        func route(_ index: Int) -> [String?] { [events[index].origin?.station, events[index].stop.station, events[index].stop.line] }
        #expect(route(1) == ["日根野", "関西空港", "関西空港線"])
        #expect(route(2) == ["新大阪", "日根野", "阪和線"])
        #expect(route(3) == ["有馬温泉", "大倉山", "山手線"])
        #expect(route(6) == ["新大阪", "三ノ宮", "東海道線"])
        #expect(route(8) == ["難波", "新大阪", "1号線(御堂筋線)"])
        #expect(events[1].amount == 460 && events[6].amount == 570 && events[8].amount == 290)
        // 购物有时刻，乘车只有日期，都按当地时间显示
        #expect(events[0].stop.kind == "购物" && events[0].amount == 141 && events[0].hasTime)
        #expect(events[0].date == ChinaTime.date("20240521190100") && events[1].date == ChinaTime.date("20240521"))
        #expect(!events[1].hasTime)
        #expect(events[4].operatorName == "神戸市バス" && events[4].stop.kind == "公交" && events[4].amount == 210)
        #expect(events[15].isTopUp && events[15].amount == 5000 && events[15].stop.station == "新大阪")
        // 最早一条之前的余额不知道
        #expect(events.map(\.isAmountKnown) == Array(repeating: true, count: 19) + [false])
        let statistics = RideStatistics([[wallet]], in: nil, database: .shared)
        #expect(statistics.rides == 16)
        #expect(statistics.stations.first.map { $0.name == "新大阪" && $0.count == 6 } == true)
        #expect(!statistics.lines.contains { $0.name == "神戸市バス" })
        #expect(statistics.earliest == nil && statistics.longest == nil)
    }

    @Test func 日本中间漏了记录就不算车费() {
        var entries = Self.kansai
        entries.remove(at: 2)
        #expect(wallet(entries).events[1].isAmountKnown == false)
    }

    /// 进站 17、充值 18、出站 19：充值与上一条隔着的是进站，不是漏了记录
    @Test func 日本站内充值也算得出金额() {
        let before = "1601000230B501E66323F40100001000"  // 余额 500
        let topUp = "1B023F0030B502FD0000DC0500001200"   // 余额 1500
        let purchase = "C746000030B54F05E0AB140500001300" // 余额 1300
        func events(_ raws: [String]) -> [Event] { wallet(raws.compactMap { FeliCaReader.entry(hex: $0) }).events }

        let ride = events(["1601000230B563237024B00400001300", topUp, before]) // 余额 1200
        #expect(ride.map(\.isAmountKnown) == [true, true, false])
        #expect(ride[0].amount == 300 && ride[1].amount == 1000 && ride[1].isTopUp)
        // 充完又在站内买了东西
        let shopping = events(["1601000230B563237024B00400001400", purchase, topUp, before])
        #expect(shopping.prefix(3).map(\.amount) == [100, 200, 1000])
        // 接下来那趟车另有进站的序号，或后面没有记录，隔着的就不知道是什么
        #expect(events(["1601000230B563237024B00400001400", topUp, before])[1].isAmountKnown == false)
        #expect(events([topUp, before])[0].isAmountKnown == false)
    }

    /// 手机里新开的卡：开卡时余额是零，存进去的钱另记一条
    @Test func 日本手机开卡与第一次充值() {
        func events(_ raws: [String]) -> [Event] { wallet(raws.compactMap { FeliCaReader.entry(hex: $0) }).events }
        let new = events(["1B023F00359F60FB0000E80300000200", "1B070000359F60FB0000000000000100"])
        #expect(new.map(\.stop.kind) == ["充值", "新卡发行"])
        #expect(new.map(\.isIssue) == [false, true])
        #expect(new.map(\.amount) == [1000, 0])
        #expect(new.allSatisfy { $0.isKnown && $0.stop.station.isEmpty })
        // 发卡时就存了钱的，仍算充值，金额照样显示
        #expect(events(["08070000359F01010000DC0500000100"])[0].stop.kind == "充值")
    }

    @Test func 日本原文逐字段拆开() {
        let fields = RawRecord(sfi: 0, hex: Self.kansai[1].raw!).fields(in: nil)
        #expect(fields.map(\.hex).joined() == Self.kansai[1].raw)
        #expect(fields.first { $0.name == "余额" }?.money == 168)
    }

    /// 以前读的没存原文，重读后换成有原文的，不重复；卡里已覆盖的留着
    @Test func 日本旧记录补上原文() throws {
        func snapshot(_ entries: [FeliCaWallet.Entry], _ gates: [String]?) -> CardSnapshot {
            var feliCa = FeliCaWallet(name: "日本交通 IC 卡", number: "01", balance: 27, currency: "JPY", entries: entries)
            feliCa.gates = gates
            return CardSnapshot(readAt: .now, wallets: [], feliCa: feliCa)
        }
        let old = Self.kansai[2...].map { FeliCaWallet.Entry(date: $0.date, amount: nil, balance: $0.balance, isTopUp: $0.isTopUp, raw: nil) }
        let merged = try #require(snapshot(Array(Self.kansai[..<10]), ["AA"]).merging(older: snapshot(old, ["AA", "BB"])).feliCa)
        #expect(merged.entries.count == 20)
        #expect(merged.entries.filter { $0.raw != nil }.count == 10)
        #expect(merged.gates == ["AA", "BB"])
    }

    @Test func 八达通() async throws {
        let card = FakeFeliCa(systemCode: [0x80, 0x08], blocks: [[0x17, 0x01]: [Bytes(hex: "000002FE00000000000000000000000B")!]])
        let wallet = try #require(try await FeliCaReader(channel: card).read().feliCa)
        #expect(wallet.balance == 2660 && wallet.currency == "HKD" && wallet.entries.isEmpty)
    }

    @Test func 不认识的卡() async {
        await #expect(throws: CardReadError.unsupportedCard) { try await FeliCaReader(channel: FakeFeliCa(systemCode: [0x12, 0xFC], blocks: [:])).read() }
        await #expect(throws: CardReadError.unsupportedCard) { try await FeliCaReader(channel: FakeFeliCa(systemCode: [0x00, 0x03], blocks: [:])).read() }
    }
}
