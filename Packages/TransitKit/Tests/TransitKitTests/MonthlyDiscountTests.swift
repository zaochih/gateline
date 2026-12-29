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
    func hasService(_ service: Bytes) async throws -> Bool { blocks[service] != nil }
    func readBlock(_ number: UInt8, service: Bytes) async throws -> Bytes? {
        blocks[service].flatMap { Int(number) < $0.count ? $0[Int(number)] : nil }
    }
}

@Suite struct FeliCa {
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
        #expect(wallet.entries[0].date == ISO8601DateFormatter().date(from: "2026-12-25T00:00:00+09:00"))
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
