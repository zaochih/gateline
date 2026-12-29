import Foundation

// 服务代码、字段位置与分类取自 Lakr233/CoreExtendedNFC（MIT），见 THIRD_PARTY.md。

/// 与 FeliCa 卡通信。断开时抛错。
public protocol FeliCaChannel: Sendable {
    var identifier: Bytes { get }
    var systemCode: Bytes { get }
    /// 服务代码按小端写
    func hasService(_ service: Bytes) async throws -> Bool
    /// 免加密读一块；卡拒绝时返回 nil
    func readBlock(_ number: UInt8, service: Bytes) async throws -> Bytes?
}

/// 日本交通系 IC 与八达通。
public struct FeliCaReader: Sendable {
    static let japan: Bytes = [0x00, 0x03]
    static let octopus: Bytes = [0x80, 0x08]

    let channel: any FeliCaChannel
    public init(channel: any FeliCaChannel) { self.channel = channel }

    public func read(now: Date = Date()) async throws -> CardSnapshot {
        switch channel.systemCode {
        case Self.japan: return snapshot(name: "日本交通 IC 卡", balance: try await japanBalance(), currency: "JPY", entries: try await japanHistory(), now)
        case Self.octopus: return snapshot(name: "八达通", balance: try await octopusBalance(), currency: "HKD", entries: [], now)
        default: throw CardReadError.unsupportedCard
        }
    }

    private func snapshot(name: String, balance: Int, currency: String, entries: [FeliCaWallet.Entry], _ now: Date) -> CardSnapshot {
        CardSnapshot(readAt: now, wallets: [], feliCa: FeliCaWallet(
            name: name, number: channel.identifier.hex, balance: balance, currency: currency, entries: entries))
    }

    private func balanceBlock(_ service: Bytes) async throws -> Bytes {
        guard try await channel.hasService(service), let block = try await channel.readBlock(0, service: service), block.count >= 13
        else { throw CardReadError.unsupportedCard }
        return block
    }

    private func japanBalance() async throws -> Int {
        let block = try await balanceBlock([0x8B, 0x00])
        return Int(block[11]) | Int(block[12]) << 8
    }

    /// 单位为一毫（0.1 港元）。可透支额 2017 年 10 月起由 35 元改为 50 元，固定偏移随之由 350 变成 500，依实卡核对过；
    /// 此后一直没用过的卡会少显示 15 元，见 Metrodroid 的 Octopus 说明。
    private func octopusBalance() async throws -> Int {
        (Bytes(try await balanceBlock([0x17, 0x01]).prefix(4)).bigEndian - 500) * 10
    }

    private func japanHistory() async throws -> [FeliCaWallet.Entry] {
        var entries: [FeliCaWallet.Entry] = []
        for number in UInt8(0)..<20 {
            guard let block = try await channel.readBlock(number, service: [0x0F, 0x09]), block.count == 16 else { break }
            if let entry = Self.entry(block) { entries.append(entry) }
        }
        return entries
    }

    /// 日期为零的是空位。
    static func entry(_ block: Bytes) -> FeliCaWallet.Entry? {
        guard block.count == 16, block[4] != 0 || block[5] != 0 else { return nil }
        let isTopUp = [0x02, 0x07, 0x14, 0x15, 0x17, 0x1F, 0x48, 0x49].contains(block[1] & 0x7F)
        return .init(date: date(block), amount: nil, balance: Int(block[10]) | Int(block[11]) << 8, isTopUp: isTopUp, raw: nil)
    }

    /// 年 7 位、月 4 位、日 5 位；售货机与收银台另有时 5 位、分 6 位。
    private static func date(_ block: Bytes) -> Date? {
        let day = Bytes(block[4..<6]).bigEndian
        var parts = DateComponents()
        (parts.year, parts.month, parts.day) = (2000 + day >> 9, day >> 5 & 0x0F, day & 0x1F)
        guard (1...12).contains(parts.month!), (1...31).contains(parts.day!) else { return nil }
        if [0xC7, 0xC8].contains(block[0]) {
            let time = Bytes(block[6..<8]).bigEndian
            (parts.hour, parts.minute) = (time >> 11, time >> 5 & 0x3F)
            guard parts.hour! < 24, parts.minute! < 60 else { return nil }
        }
        parts.timeZone = TimeZone(identifier: "Asia/Tokyo")
        return Calendar(identifier: .gregorian).date(from: parts)
    }
}
