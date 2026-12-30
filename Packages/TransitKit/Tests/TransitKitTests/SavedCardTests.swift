import Foundation
import Testing
@testable import TransitKit

@Suite struct 两台设备上的同一张卡 {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ records: [String], at offset: TimeInterval = 0, balance: Int = 0) -> CardSnapshot {
        CardSnapshot(readAt: start + offset, wallets: [RawWallet(application: .tUnion, balance: balance, records: records.map { RawRecord(sfi: 0x18, hex: $0) })])
    }

    private func card(_ records: [String], at offset: TimeInterval = 0, balance: Int = 0) -> SavedCard {
        SavedCard(id: "A", snapshot: snapshot(records, at: offset, balance: balance))
    }

    private func event(_ hex: String) -> Event {
        Event(date: .now, amount: 0, isTopUp: false, stop: Stop(city: "6900", kind: "地铁", line: "", station: ""), isKnown: false, terminal: "", raw: [RawRecord(sfi: 0x18, hex: hex)])
    }

    /// 谁并入谁都一样，再并也不变
    private func merge(_ one: SavedCard, _ other: SavedCard) -> SavedCard {
        let merged = one.merging(other)
        #expect(other.merging(one) == merged)
        for card in [one, other, merged] {
            #expect(merged.merging(card) == merged)
            #expect(card.merging(merged) == merged)
        }
        return merged
    }

    @Test func 记录取并集余额取新的() {
        let merged = merge(card(["BB", "AA"], balance: 500), card(["CC", "BB"], at: 60, balance: 300))
        #expect(merged.snapshot.wallets[0].records.map(\.hex) == ["CC", "BB", "AA"])
        #expect(merged.snapshot.wallets[0].balance == 300)
    }

    @Test func 同一次读的各自并入了别的() {
        #expect(Set(merge(card(["BB", "AA"]), card(["BB", "CC"])).snapshot.wallets[0].records.map(\.hex)) == ["AA", "BB", "CC"])
    }

    @Test func 卡名与置顶各取后改的() {
        var (one, other) = (card(["AA"]), card(["AA"]))
        one.rename("通勤", at: start + 10)
        other.rename("备用", at: start + 20)
        one.pin(true, at: start + 30)
        let merged = merge(one, other)
        #expect(merged.name == "备用")
        #expect(merged.isPinned == true)
        // 恢复本名、取消置顶也算改
        other = merged
        other.rename("", at: start + 40)
        other.pin(false, at: start + 40)
        #expect(merge(merged, other).name == nil)
        #expect(merge(merged, other).isPinned == nil)
    }

    @Test func 备注逐条合并删掉的不回来() {
        var one = card(["AA", "BB"])
        one.setNote("出差", for: event("AA"), at: start + 10)
        var other = one
        other.setNote("", for: event("AA"), at: start + 20)
        one.setNote("回家", for: event("BB"), at: start + 15)
        #expect(merge(one, other).notes == ["BB": "回家"])
    }

    @Test func 同一秒里改两次以后一次为准() {
        var one = card(["AA"])
        one.rename("乙", at: start)
        var other = one
        other.rename("甲", at: start)
        #expect(merge(one, other).name == "甲")
    }

    @Test func 没有修改时间的旧文件也能合并() throws {
        let old = #"{"id":"A","name":"旧名","isPinned":true,"notes":{"AA":"出差"},"snapshot":{"readAt":"2027-01-15T08:00:00Z","wallets":[]}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let card = try decoder.decode(SavedCard.self, from: Data(old.utf8))
        #expect(card.name == "旧名")
        let merged = merge(card, SavedCard(id: "A", snapshot: card.snapshot))
        #expect(merged.name == "旧名")
        #expect(merged.notes == ["AA": "出差"])
        var renamed = card
        renamed.rename("新名", at: start)
        #expect(merge(card, renamed).name == "新名")
    }

    @Test func 存过再读出来相等() throws {
        var card = SavedCard(id: "A", snapshot: CardSnapshot(readAt: start + 0.7, wallets: []))
        card.rename("通勤", at: start + 0.9)
        let (encoder, decoder) = (JSONEncoder(), JSONDecoder())
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(SavedCard.self, from: encoder.encode(card)) == card)
    }
}
