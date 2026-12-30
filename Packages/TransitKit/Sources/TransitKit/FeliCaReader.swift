import Foundation

// 服务代码、字段位置与分类取自 Lakr233/CoreExtendedNFC（MIT），见 THIRD_PARTY.md。

/// 与 FeliCa 卡通信。断开时抛错。
public protocol FeliCaChannel: Sendable {
    var identifier: Bytes { get }
    var systemCode: Bytes { get }
    /// 卡里有没有这些服务，次序与 `services` 相同。服务代码按小端写
    func hasServices(_ services: [Bytes]) async throws -> [Bool]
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
        case Self.japan:
            let (balance, entries) = (try await japanBalance(), try await japanHistory())
            var result = snapshot(name: "日本交通 IC 卡", brand: await japanBrand(), balance: balance, currency: "JPY", entries: entries, now)
            result.feliCa?.gates = await japanGates()
            return result
        case Self.octopus: return snapshot(name: "八达通", balance: try await octopusBalance(), currency: "HKD", entries: [], now)
        default: throw CardReadError.unsupportedCard
        }
    }

    private func snapshot(name: String, brand: String? = nil, balance: Int, currency: String, entries: [FeliCaWallet.Entry], _ now: Date) -> CardSnapshot {
        CardSnapshot(readAt: now, wallets: [], feliCa: FeliCaWallet(
            name: name, brand: brand, number: channel.identifier.hex, balance: balance, currency: currency, entries: entries))
    }

    private func balanceBlock(_ service: Bytes) async throws -> Bytes {
        guard try await channel.hasServices([service]) == [true], let block = try await channel.readBlock(0, service: service), block.count >= 13
        else { throw CardReadError.unsupportedCard }
        return block
    }

    /// 各品牌独有的服务，取自 iebb/TransitICReader（BSD-3-Clause）；除 PiTaPa 外与 kormax/felica-tool 的实卡清单核对过。
    /// 与 Suica 合一的各地联名卡也有 Suica 的服务。
    static let brands: [(service: UInt16, key: String)] = [
        (0x1808, "suica"), (0x1CC8, "pasmo"), (0x1A48, "icoca"), (0x2088, "kitaca"), (0x1E08, "toica"), (0x9888, "manaca"),
        (0x1B88, "pitapa"), (0x228A, "sugoca"), (0x1FC8, "nimoca"), (0x254A, "hayakaken"), (0xBD48, "icsca"),
    ]

    /// 恰好对上一家才算。问不到不影响已读出的余额与记录。
    private func japanBrand() async -> String? {
        let services = Self.brands.map { [UInt8($0.service & 0xFF), UInt8($0.service >> 8)] as Bytes }
        guard let found = try? await channel.hasServices(services), found.count == services.count else { return nil }
        let keys = zip(Self.brands, found).filter(\.1).map(\.0.key)
        return keys.count == 1 ? keys[0] : nil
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

    /// 检票机另记的最近三次进出站，带时刻。现在只存原文，读不到不影响别的。
    private func japanGates() async -> [String] {
        var gates: [String] = []
        for number in UInt8(0)..<3 {
            guard let block = try? await channel.readBlock(number, service: [0x8F, 0x10]), block.count == 16 else { break }
            if block.contains(where: { $0 != 0 }) { gates.append(block.hex) }
        }
        return gates
    }

    public static func entry(hex: String) -> FeliCaWallet.Entry? { Bytes(hex: hex).flatMap(entry) }

    /// 日期为零的是空位。
    static func entry(_ block: Bytes) -> FeliCaWallet.Entry? {
        guard block.count == 16, block[4] != 0 || block[5] != 0 else { return nil }
        return .init(date: date(block), amount: nil, balance: Int(block[10]) | Int(block[11]) << 8, isTopUp: JapanRecord.topUps.contains(block[1] & 0x7F), raw: block.hex)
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
