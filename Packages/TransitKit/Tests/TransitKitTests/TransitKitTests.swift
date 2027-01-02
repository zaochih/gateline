import Foundation
import SQLite3
import Testing
@testable import TransitKit

private let database = StationDatabase.shared

/// 拼一条 1E 行程记录。
private func journey(kind: String = "04", terminal: String = "413100000001", subtype: String = "01", code: String, amount: Int = 0,
                     balance: Int = 5000, time: String, city: String) -> String {
    let field = code.padding(toLength: 14, withPad: "0", startingAt: 0)
    return kind + "0000" + terminal + subtype + field + String(format: "%08X%08X", amount, balance) + time + city
        + String(repeating: "0", count: 28)
}

private func fare(sequence: Int = 1, amount: Int, kind: String, terminal: String, time: String) -> String {
    String(format: "%04X", sequence) + "000000" + String(format: "%08X", amount) + kind + terminal + time
}

@Suite struct 线路规则 {
    @Test func 全部规则可识别() {
        #expect(database.rules.skipped.isEmpty)
        #expect(database.rules.rules.count > 80)
    }

    @Test func 规则自带样本() throws {
        var checked = 0
        for rule in database.rules.rules {
            for sample in rule.samples ?? [] {
                let records = LineRules.Records(journey: sample.journey, fare: sample.fare)
                let plan = try #require(database.rules.plan(records), "\(rule.id)")
                if let city = sample.expect?.city { #expect((plan.city ?? records.city) == city, "\(rule.id)") }
                if let targets = sample.expect?.targets { #expect(plan.targets.map(\.code) == targets, "\(rule.id)") }
                if let line = sample.expect?.line { #expect(database.rules.line(plan, records) == line, "\(rule.id)") }
                checked += 1
            }
        }
        #expect(checked > 20)
    }

    /// 样本里的 device 是对着上游自己的库写的，这里直接核对命中的代码。
    @Test func 样本命中的设备() throws {
        struct File: Decodable {
            struct Rule: Decodable { var id: String; var samples: [Sample]? }
            struct Sample: Decodable {
                struct Expect: Decodable { var device: String? }
                var journey: String?, fare: String?, expect: Expect?
                enum CodingKeys: String, CodingKey { case journey = "1E", fare = "18", expect }
            }
            var rules: [Rule]
        }
        let url = URL(filePath: #filePath).appending(path: "../../../../../Data/line-rules.json").standardizedFileURL
        var checked = 0
        for rule in try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).rules {
            for sample in rule.samples ?? [] {
                guard let device = sample.expect?.device, let hex = sample.journey, !hex.contains("?") else { continue }
                let records = LineRules.Records(journey: hex, fare: sample.fare)
                let bytes = try #require(Bytes(hex: hex))
                let plan = try #require(database.rules.plan(records))
                let match = StationMatcher(database: database).journey(
                    plan, records: records, terminal: Bytes(bytes[3..<9]).hex, code: Bytes(bytes[10..<17]).hex,
                    family: plan.family ?? TransitFamily(subtype: bytes[9]))
                // 上游库另有未公开的条目；库里没有时不能认成别的
                let listed = database.bucket(.tUnion, prefix: String(device.prefix(4))).contains { $0.prefix + $0.code == device }
                #expect(match.map { $0.prefix + $0.code } == (listed ? device : nil), "\(rule.id)")
                checked += 1
            }
        }
        #expect(checked > 0)
    }
}

@Suite struct 站点匹配 {
    /// 珠海公交的机具把城市写成 0755 或 7835，线路认不出也要有城市
    @Test(arguments: [("0755", "9201", "201"), ("0755", "0085", "85"), ("0755", "9999", ""), ("7835", "0602", "Z106"), ("7835", "0603", "")])
    func 珠海公交的城市(prefix: String, code: String, line: String) throws {
        let hex = "06" + String(repeating: "0", count: 16) + "02" + code + String(repeating: "0", count: 10) + "0000006400000000" + "20260101080000" + prefix + String(repeating: "0", count: 28)
        let event = try #require(CardDecoder().events(.init(application: .tUnion, balance: 0, records: [RawRecord(sfi: 0x1E, hex: hex)])).first)
        #expect(event.stop.city == "5850" && event.stop.kind == "公交" && event.stop.line == line)
    }

    @Test(arguments: [
        ("1000", "010001", "1号线", "高井"),
        ("2900", "00010011", "1号线", "莘庄"),
        ("6900", "0101", "1号线", "朝天门"),
    ])
    func 地铁(prefix: String, code: String, line: String, station: String) throws {
        let record = RawRecord(sfi: 0x1E, hex: journey(code: code, amount: 300, time: "20261201083000", city: prefix))
        let event = try #require(CardDecoder().events(.init(application: .tUnion, balance: 0, records: [record])).first)
        #expect(event.stop.line == line)
        #expect(event.stop.station == station)
        #expect(event.isKnown)
        #expect(event.direction == .exit)
    }

    /// 每条轨道站点代码按原样写进记录，应能查回自己。
    @Test func 轨道站点全量往返() {
        let decoder = CardDecoder()
        var total = 0
        var wrong: [String] = []
        for city in database.cities() {
            for device in database.devices(inCity: city.code)
            where device.scheme == .tUnion && TransitFamily.rail.contains(device.kind) && !device.station.isEmpty
                && (4...8).contains(device.code.count) && device.code.count.isMultiple(of: 2) {
                // 贵阳、福州的线路与站点不相邻
                let code = ["7010", "3910"].contains(device.prefix) ? "00\(device.code.prefix(2))00\(device.code.dropFirst(2))" : device.code
                let record = RawRecord(sfi: 0x1E, hex: journey(code: code, time: "20261201083000", city: device.prefix))
                let event = decoder.events(.init(application: .tUnion, balance: 0, records: [record])).first
                total += 1
                if event?.stop.station != device.station {
                    wrong.append("\(city.name) \(device.prefix)\(device.code) \(device.station) → \(event?.stop.title ?? "无")")
                }
            }
        }
        print("往返 \(total) 条，不一致 \(wrong.count) 条\n" + wrong.prefix(40).joined(separator: "\n"))
        #expect(total > 3000)
        #expect(wrong.isEmpty)
    }

    @Test func 终端号() throws {
        let hangzhou = try #require(database.devices(inCity: "3310").first { $0.scheme == .tUnion && $0.code.count == 12 && !$0.station.isEmpty })
        let record = RawRecord(sfi: 0x18, hex: fare(amount: 400, kind: "09", terminal: hangzhou.code, time: "20261201083000"))
        let event = try #require(CardDecoder().events(.init(application: .tUnion, balance: 0, records: [record])).first)
        #expect(event.stop.station == hangzhou.station)
        #expect(event.amount == 400)
    }

    @Test func 不认识的站点可导出数据行() throws {
        let record = RawRecord(sfi: 0x1E, hex: journey(code: "77770099", time: "20261201083000", city: "2900"))
        let event = try #require(CardDecoder().events(.init(application: .tUnion, balance: 0, records: [record])).first)
        #expect(!event.isKnown)
        #expect(event.dataRow == "2900,77770099,地铁,,")
    }
}

@Suite struct 解码 {
    @Test func 同一笔交易的两处记录合并() throws {
        let wallet = RawWallet(application: .tUnion, balance: 4700, records: [
            .init(sfi: 0x1E, hex: journey(kind: "04", code: "00010012", amount: 0, balance: 4700, time: "20261201090000", city: "2900")),
            .init(sfi: 0x1E, hex: journey(kind: "03", code: "00010011", balance: 5000, time: "20261201083000", city: "2900")),
            .init(sfi: 0x18, hex: fare(amount: 300, kind: "09", terminal: "413100000001", time: "20261201090000")),
            .init(sfi: 0x18, hex: fare(amount: 5000, kind: "02", terminal: "413100000009", time: "20261130120000")),
        ])
        let events = try #require(CardDecoder().wallets(.init(readAt: .now, wallets: [wallet])).first).events
        #expect(events.count == 3)
        #expect(events[0].amount == 300)
        #expect(events[0].raw.count == 2)
        #expect(events[0].stop.station == "外环路")
        #expect(events[0].direction == .exit)
        #expect(events[1].stop.station == "莘庄")
        #expect(events[1].direction == .entry)
        #expect(events[2].isTopUp)
        #expect(events[2].amount == 5000)
    }

    @Test func 小端金额() {
        let bytes = Bytes(hex: "0400000000000000000200000000000000" + "2C010000" + "00000000")!
        #expect(CardDecoder.journeyAmount(bytes) == 300)
    }

    @Test func 合肥时钟() {
        // 上游文档的实例：19961024192554 → 20261024112554
        let hex = String(repeating: "0", count: 50) + "19961024192554" + "3610"
        #expect(CardDecoder.journeyTime(Bytes(hex: hex)!) == "20261024112554")
    }

    /// 布局取自实卡，时间等已改
    @Test func 福州公交的余额() {
        func balance(_ hex: String, _ amount: Int) -> Int? { CardDecoder.journeyBalance(Bytes(hex: hex)!, amount: amount) }
        #expect(balance("060000413101193140020000000039101F000000649C0003E820260610213625391012183910FFFFFFFF000000000000", 100) == 900)
        #expect(balance("060000413101143583020000000039101F000000C8380003E820260603141234391012183910FFFFFFFF000000000000", 200) == 800)
        // 同城别家机具，写法正常
        #expect(balance("06000041310114371302005900170000000000006400000D4820251108163612391011283910FFFFFFFF000000000000", 100) == 3400)
    }

    @Test func 余额标志位与透支() {
        #expect(CardReader.balance([0x80, 0x00, 0x06, 0xE0]) == 1760)
        #expect(CardReader.balance([0x00, 0x00, 0x0F, 0x00]) == 3840)
        #expect(CardReader.balance([0x7F, 0xFF, 0xFF, 0x9C]) == -100)
        #expect(CardReader.balance([0xFF, 0xFF, 0xFF, 0xFF]) == nil)
    }

    @Test func 岭南通跨年() {
        func record(_ day: String) -> RawRecord {
            .init(sfi: 0x18, hex: "0001" + "00000000" + "0000C8" + "09" + "010000000001" + "0000" + day + "0830" + "31")
        }
        let now = ChinaTime.date("20260105")!
        let years = LingnanYears.assign(to: [record("0104"), record("1230"), record("0301")], now: now).map(\.year)
        #expect(years == [2026, 2025, 2025])
    }

    @Test func 卡号() {
        let file = "0000000000000000" + "0102" + "03104730012345678901" + "20240101" + "20341231" + "0000"
        let info = CardInfo(.init(application: .tUnion, balance: 0, files: ["15": file]))
        #expect(info.number == "3104730012345678901")
        #expect(info.expires == ChinaTime.date("20341231"))
        let shenzhen = CardInfo(.init(application: .shenzhen, balance: 0, files: ["15": String(repeating: "0", count: 32) + "C2398534" + "2024010120341231"]))
        #expect(shenzhen.number == "881146306")
    }

    @Test func 损坏的记录不崩溃() {
        for application in Application.allCases {
            for length in 0...60 {
                for fill in [0x00, 0x11, 0x99, 0xFF] as [UInt8] {
                    let hex = Bytes(repeating: fill, count: length).hex
                    let records = [0x18, 0x1E].map { RawRecord(sfi: $0, hex: hex, year: 2026) }
                    _ = CardDecoder().wallets(.init(readAt: .now, wallets: [.init(application: application, balance: nil, files: ["15": hex, "05": hex, "0A": hex], records: records)]))
                }
            }
        }
    }
}

/// 只认得指定应用的假卡。
private struct FakeCard: CardChannel {
    actor State { var selected: String?; func select(_ aid: String?) { selected = aid } }
    var records: [UInt8: [String]]
    var aid = Application.tUnion.aid
    let state = State()

    func transmit(_ command: CardCommand) async throws -> CardResponse {
        #expect([0xA4, 0xB0, 0xB2, 0x5C, 0xCA].contains(command.ins)) // 只读指令
        if command.ins == 0xA4 {
            let matched = command.data.hex == aid
            await state.select(matched ? aid : nil)
            return .init(data: [], status: matched ? 0x9000 : 0x6A82)
        }
        guard await state.selected != nil else { return .init(data: [], status: 0x6985) }
        switch command.ins {
        case 0x5C: return .init(data: command.p1 == 0 ? [0, 0, 0x13, 0x88] : [0, 0, 0, 0x64], status: 0x9000)
        case 0xB0: return .init(data: Bytes(hex: "0000000000000000010203104730012345678901202401012034123100" + "00")!, status: 0x9000)
        default:
            guard let list = records[command.p2 >> 3], Int(command.p1) <= list.count else { return .init(data: [], status: 0x6A83) }
            return .init(data: Bytes(hex: list[Int(command.p1) - 1])!, status: 0x9000)
        }
    }
}

@Suite struct 读卡 {
    private let trip = journey(code: "00010011", time: "20261201083000", city: "2900")

    @Test func 交通联合() async throws {
        let blank = String(repeating: "0", count: 96)
        let snapshot = try await CardReader(channel: FakeCard(records: [0x1E: [trip, blank], 0x18: []])).read()
        #expect(snapshot.wallets.map(\.application) == [.tUnion])
        #expect(snapshot.wallets[0].balance == 4900)
        #expect(Purse.fields(files: snapshot.wallets[0].files).map(\.money) == [5000, 100])
        #expect(CardInfo(snapshot.wallets[0]).activationFlag == "01")
        #expect(snapshot.wallets[0].records.count == 1)
        #expect(snapshot.identity == "tUnion-3104730012345678901")
    }

    /// 电子现金在另一个应用里：选得中就读余额，没有或中断都不影响其余
    @Test func 电子现金() async throws {
        struct Cash: CardChannel {
            let base: FakeCard
            var selection: CardResponse?
            func transmit(_ command: CardCommand) async throws -> CardResponse {
                if command.ins == 0xCA { return .init(data: Bytes(hex: "9F7906000000012345")!, status: 0x9000) }
                guard command.data.hex == "A000000632010106" else { return try await base.transmit(command) }
                guard let selection else { throw CancellationError() }
                return selection
            }
        }
        func read(_ selection: CardResponse?) async throws -> CardSnapshot {
            try await CardReader(channel: Cash(base: FakeCard(records: [0x1E: [trip], 0x18: []]), selection: selection)).read()
        }
        #expect(try await ElectronicCash(files: read(.init(data: [0x6F], status: 0x9000)).wallets[0].files) == .present(balance: 12345))
        #expect(try await ElectronicCash(files: read(.init(data: [], status: 0x6A82)).wallets[0].files) == .absent)
        #expect(try await ElectronicCash(files: read(.init(data: [], status: 0x6283)).wallets[0].files) == .disabled)
        let dropped = try await read(nil)
        #expect(ElectronicCash(files: dropped.wallets[0].files) == .unreadable)
        #expect(dropped.wallets[0].records.count == 1)
        #expect(ElectronicCash(files: [:]) == nil)
    }

    /// 本地行程放在最后读，读到一半断开也不丢已到手的
    @Test func 本地行程读到一半断开() async throws {
        struct Dropping: CardChannel {
            let base: FakeCard
            func transmit(_ command: CardCommand) async throws -> CardResponse {
                if command.ins == 0xB2, command.p2 >> 3 == 0x19, command.p1 == 2 { throw CancellationError() }
                return try await base.transmit(command)
            }
        }
        let local = "013E" + String(repeating: "11", count: 62)
        let snapshot = try await CardReader(channel: Dropping(base: FakeCard(records: [0x1E: [trip], 0x18: [], 0x19: [local, local]]))).read()
        #expect(snapshot.wallets[0].records.count == 1)
        #expect(snapshot.wallets[0].files["19R"] == local && snapshot.wallets[0].files["19R2"] == nil)
    }

    /// 1A 有的卡套着模板，有的不让逐条读，只能整份读
    @Test func 福州等地的1A读法() async throws {
        struct Rides: CardChannel {
            let base: FakeCard
            var single: [String] = []
            var whole: String?
            func transmit(_ command: CardCommand) async throws -> CardResponse {
                guard command.ins == 0xB2, command.p2 >> 3 == 0x1A else { return try await base.transmit(command) }
                if command.p2 & 7 == 5 { return whole.map { .init(data: Bytes(hex: $0)!, status: 0x9000) } ?? .init(data: [], status: 0x6A81) }
                let index = Int(command.p1) - 1
                return single.indices.contains(index) ? .init(data: Bytes(hex: single[index])!, status: 0x9000) : .init(data: [], status: 0x6A81)
            }
        }
        func files(_ single: [String], _ whole: String?) async throws -> [String: String] {
            try await CardReader(channel: Rides(base: FakeCard(records: [0x1E: [trip], 0x18: []]), single: single, whole: whole)).read().wallets[0].files
        }
        let rail = "27017D" + String(repeating: "11", count: 125), bus = "27027D" + String(repeating: "22", count: 125)
        for (single, whole) in [([rail, bus], nil), (["708180" + rail, "708180" + bus], nil), ([], rail + bus), ([], "708180" + bus + "708180" + rail), ([], "70820100" + rail + bus)] as [([String], String?)] {
            let result = try await files(single, whole)
            #expect(result["1AR"] == rail && result["1AR2"] == bus)
        }
        // 最后一条不全，前面的照用
        let truncated = try await files([], rail + bus.prefix(100))
        #expect(truncated["1AR"] == rail && truncated["1AR2"] == nil)
        #expect(try await files([], nil)["1AR"] == nil)
    }

    @Test func 不支持的卡() async {
        await #expect(throws: CardReadError.unsupportedCard) {
            try await CardReader(channel: FakeCard(records: [:], aid: "A0000000031010")).read()
        }
    }

    @Test func 再次读卡保留旧记录() async throws {
        let later = journey(code: "00010012", time: "20261202083000", city: "2900")
        let old = try await CardReader(channel: FakeCard(records: [0x1E: [trip]])).read()
        let new = try await CardReader(channel: FakeCard(records: [0x1E: [later]])).read()
        let merged = new.merging(older: old)
        #expect(merged.wallets[0].records.map(\.hex) == [later, trip])
        #expect(merged.merging(older: old).wallets[0].records.count == 2)
        #expect(try JSONDecoder().decode(CardSnapshot.self, from: JSONEncoder().encode(merged)) == merged)
    }
}

/// 未在 Info.plist 声明的 AID，Core NFC 会拒绝选择。值须加引号，否则 YAML 把 4150312E57… 当成浮点数。
@Test func 工程声明了全部应用() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../project.yml").standardizedFileURL
    let project = try String(contentsOf: root, encoding: .utf8)
    for aid in Application.allCases.map(\.aid) + [Application.lingnanInfoAID] { #expect(project.contains("- \"\(aid)\"")) }
}

@Test func 岭南通按发卡地认卡名() throws {
    func wallet(_ code: String?) -> Wallet {
        let info = "FFFFFFFFFFFFFFFF" + "510000" + "0012345678" + "030002FFFFFFFF" + "2024010120331231" + "20240101348188010100000000052B000101" + (code.map { $0 + "5100000012345678" } ?? "")
        return CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [.init(application: .lingnan, balance: 0, files: ["15": info])]))[0]
    }
    let codes = [1, 17, 48, 53, 64, 72, 80, 82, 83, 84, 85, 86, 87, 89, 96, 97]
    let cards = codes.map { wallet(String(format: "%02X", $0)) }
    #expect(cards.map(\.name) == ["羊城通", "广佛通", "红海通", "五邑通", "肇庆通", "惠州通", "湛江通", "韶州通", "河源通", "漠江通", "广达通", "茂名通", "嘉应通", "榕江通", "云浮通", "潮州通"])
    #expect(cards.map { $0.homeCity.flatMap(StationDatabase.shared.cityName) }
        == ["广州", "佛山", "汕尾", "江门", "肇庆", "惠州", "湛江", "韶关", "河源", "阳江", "清远", "茂名", "梅州", "揭阳", "云浮", "潮州"])
    #expect(cards.allSatisfy { $0.number == "0012345678" && StationDatabase.shared.englishName($0.name, city: "") != nil })
    // 不认得的，与文件不够长的
    for other in [wallet("02"), wallet("FF"), wallet(nil)] { #expect(other.name == "岭南通" && other.info?.city == nil) }
}

/// 羊城通新卡的第一笔：不是充值，年份写在记录里，不用读卡时推断的
@Test func 岭南通新卡发行() throws {
    let record = RawRecord(sfi: 0x18, hex: "0001000000000000000200001600202920241126094037", year: 2026)
    let wallet = RawWallet(application: .lingnan, balance: 0, files: [:], records: [record])
    let event = try #require(CardDecoder(database: .shared).wallets(CardSnapshot(readAt: .now, wallets: [wallet]))[0].events.first)
    #expect(event.isIssue && event.stop.kind == "新卡发行")
    #expect(event.date == ISO8601DateFormatter().date(from: "2024-11-26T09:40:37+08:00"))
    // 同一布局里有金额的还是充值
    let topUp = RawRecord(sfi: 0x18, hex: "0001000000000013880200001600202900001126094037", year: 2026)
    let other = CardDecoder(database: .shared).wallets(CardSnapshot(readAt: .now, wallets: [.init(application: .lingnan, balance: 0, files: [:], records: [topUp])]))[0].events
    #expect(other.first?.stop.kind == "充值")
}

@Test func 没写过的记录() {
    let zeros = String(repeating: "0", count: 156)
    #expect(RawRecord.isEmptyFile("19R3", "034E" + zeros) && RawRecord.isEmptyFile("MF19R16", "104E" + zeros))
    #expect(RawRecord.isEmptyFile("19R3", "032E" + zeros.prefix(92)))
    #expect(RawRecord.isEmptyFile("1AR2", "270262010000" + zeros) && RawRecord.isEmptyFile("MF1AR2", "270262010000" + zeros))
    // 写过的、长度对不上的与别的文件都留着
    #expect(!RawRecord.isEmptyFile("19R", "014E00002026" + zeros.dropLast(8)))
    #expect(!RawRecord.isEmptyFile("19R3", "034F" + zeros))
    #expect(!RawRecord.isEmptyFile("08R", "034E" + zeros))
    #expect(!RawRecord.isEmptyFile("19!", "6982"))
}

/// 结构取自羊城通实卡，时间与序号已改。进站写 09、11；06 的出站没有原文，照类型的含义编
@Suite struct 岭南通进出站 {
    /// 横沥、区庄与佛山桂城的闸机
    private static let (hengli, ouzhuang, guicheng) = ("010000222704", "010000167671", "010030092548")

    private func record(_ sequence: Int, _ kind: String, _ last: String, _ time: String, _ terminal: String = hengli, amount: Int = 0, year: Int = 2026) -> RawRecord {
        RawRecord(sfi: 0x18, hex: String(format: "%04X00000000%06X", sequence, amount) + kind + terminal + "0000" + time + last, year: year)
    }

    private func wallet(_ records: [RawRecord]) -> Wallet {
        CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [.init(application: .lingnan, balance: 0, files: [:], records: records)]))[0]
    }

    @Test func 每月首次进站前的清零不是出站() {
        let wallet = wallet([
            record(13, "06", "17", "02031000", Self.ouzhuang, amount: 400),
            record(12, "09", "11", "02030915"),
            record(11, "09", "17", "02030915"),
            record(10, "09", "17", "01301800", Self.ouzhuang, amount: 400),
            record(9, "09", "11", "01301715"),
        ])
        #expect(wallet.events.map(\.direction) == [.exit, .entry, .monthlyReset, .exit, .entry])
        #expect(wallet.otherEnd(of: 0) == wallet.events[1] && wallet.otherEnd(of: 1) == wallet.events[0])
        #expect(wallet.otherEnd(of: 2) == nil)
        #expect(wallet.otherEnd(of: 3) == wallet.events[4])
        let statistics = RideStatistics([[wallet]], in: nil)
        #expect(statistics.rides == 2 && statistics.spent == ["CNY": 800])
    }

    @Test func 零元出站不当成清零() {
        let entry = record(12, "09", "11", "02030915"), exit = record(11, "09", "17", "02030915")
        func direction(_ records: [RawRecord]) -> Direction? { wallet(records).events.first { $0.raw == [exit] }?.direction }
        #expect(direction([entry, exit]) == .monthlyReset)
        // 当月已经坐过
        #expect(direction([entry, exit, record(9, "09", "17", "02011000", amount: 400)]) == .exit)
        // 前一笔是进站
        #expect(direction([entry, exit, record(10, "09", "11", "01312350")]) == .exit)
        // 后面没有接着进站，或换了闸机
        #expect(direction([exit]) == .exit)
        #expect(direction([record(13, "09", "11", "02030915"), exit]) == .exit)
        #expect(direction([record(12, "09", "11", "02030915", Self.ouzhuang), exit]) == .exit)
    }

    @Test(arguments: ["06", "09"], ["17", "21", "31"]) func 扣了费的是出站(kind: String, last: String) {
        let wallet = wallet([record(2, kind, last, "02031000", Self.ouzhuang, amount: 400), record(1, "09", "11", "02030915")])
        #expect(wallet.events.map(\.direction) == [.exit, .entry])
        #expect(wallet.otherEnd(of: 0) == wallet.events[1])
        #expect(RideStatistics([[wallet]], in: nil).rides == 1)
    }

    @Test func 广州与佛山之间配成一趟() {
        let wallet = wallet([record(2, "09", "17", "02031000", Self.guicheng, amount: 400), record(1, "09", "11", "02030915")])
        #expect(wallet.events.map(\.stop.city) == ["5880", "5810"])
        #expect(wallet.otherEnd(of: 0) == wallet.events[1])
        #expect(RideStatistics([[wallet]], in: nil).rides == 1)
    }
}

/// 羊城通的双应用卡：选过交通联合，就选不中岭南通了
@Test func 岭南通最先选() async throws {
    actor Card: CardChannel {
        var selected = "", isLocked = false
        func transmit(_ command: CardCommand) async throws -> CardResponse {
            if command.ins == 0xA4 {
                let aid = command.data.hex.uppercased()
                let isLingnan = [Application.lingnan.aid, Application.lingnanInfoAID].contains(aid)
                if !isLingnan { isLocked = true }
                guard aid == Application.tUnion.aid || isLingnan && !isLocked else { return .init(data: [], status: 0x6A82) }
                selected = aid
                return .init(data: [], status: 0x9000)
            }
            switch (command.ins, selected) {
            case (0x5C, Application.lingnan.aid): return .init(data: [0, 0, 0x03, 0xE8], status: 0x9000)
            case (0x5C, Application.tUnion.aid): return .init(data: [0, 0, 0, 0], status: 0x9000)
            case (0xB2, Application.lingnan.aid) where command.p2 >> 3 == 0x08 && command.p1 == 1: return .init(data: [0, 0, 0, 0x26, 0x12], status: 0x9000)
            default: return .init(data: [], status: 0x6A83)
            }
        }
    }
    let wallets = try await CardReader(channel: Card()).read().wallets
    #expect(wallets.map(\.application) == [.tUnion, .lingnan])
    #expect(wallets.map(\.balance) == [0, 1000])
    #expect(wallets[1].files["08R"] == "0000002612")
}

/// 系统找卡时也照 Info.plist 的次序选
@Test func 工程里岭南通排在最前() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../project.yml").standardizedFileURL
    let project = try String(contentsOf: root, encoding: .utf8)
    let info = try #require(project.range(of: "\"\(Application.lingnanInfoAID)\""))
    for application in Application.allCases { #expect(info.lowerBound < (try #require(project.range(of: "\"\(application.aid)\""))).lowerBound) }
}

@Suite struct 武汉通 {
    /// 记录结构取自实卡，日期与机具号已改。
    @Test func 区分地铁与公交() {
        let records = [
            fare(sequence: 4, amount: 160, kind: "09", terminal: "102701000001", time: "20240102083108"),
            fare(sequence: 3, amount: 180, kind: "09", terminal: "102702000002", time: "20240102080621"),
            fare(sequence: 2, amount: 0, kind: "09", terminal: "102702000001", time: "20240102075728"),
            fare(sequence: 1, amount: 500, kind: "02", terminal: "102704000001", time: "20240101203203"),
            fare(sequence: 1, amount: 100, kind: "09", terminal: "102709000001", time: "20240101104530"),
        ].map { RawRecord(sfi: 0x18, hex: $0) }
        let events = CardDecoder(database: database).events(RawWallet(application: .wuhan, balance: 60, files: [:], records: records))
        #expect(events.map(\.stop.kind) == ["公交", "地铁", "地铁", "充值", "公共交通"])
        #expect(events.map(\.amount) == [160, 180, 0, 500, 100])
        #expect(events.map(\.direction) == [nil, .exit, .entry, nil, nil])
    }
}

@Suite struct 宜居畅通卡 {
    /// 记录结构取自实卡，日期与机具号已改。
    @Test func 区分地铁公交与柜面() {
        let records = [
            fare(sequence: 7, amount: 510, kind: "06", terminal: "000000000000", time: "20240104102227"),
            fare(sequence: 6, amount: 540, kind: "09", terminal: "400000030002", time: "20240103083434"),
            fare(sequence: 5, amount: 0, kind: "09", terminal: "400000030001", time: "20240103080200"),
            fare(sequence: 4, amount: 0, kind: "09", terminal: "400000020002", time: "20240102123332"),
            fare(sequence: 3, amount: 180, kind: "09", terminal: "400000020001", time: "20240102122028"),
            fare(sequence: 2, amount: 360, kind: "09", terminal: "400080000001", time: "20240101222507"),
            fare(sequence: 1, amount: 0, kind: "09", terminal: "400000030003", time: "20240101212454"),
        ].map { RawRecord(sfi: 0x18, hex: $0) }
        let info = "0001400020200101209912310000000000000000000000000000000000000000"
        let raw = RawWallet(application: .cityUnion, balance: 0, files: [RawWallet.key(0x15): info], records: records)
        let wallet = CardDecoder(database: database).wallets(CardSnapshot(readAt: .now, wallets: [raw]))[0]
        #expect(wallet.name == "宜居畅通卡")
        #expect(wallet.issued == ChinaTime.date("20200101"))
        #expect(wallet.events.map(\.stop.kind) == ["「卡码一体」余额转移", "地铁", "地铁", "公交", "公交", "地铁", "地铁"])
        #expect(wallet.events.map(\.direction) == [nil, .exit, .entry, nil, nil, .exit, .entry])
        #expect(wallet.events[0].dataRow == nil)
    }

    @Test func 缺了记录就不再推余额() {
        let records = [
            fare(sequence: 2, amount: 0, kind: "09", terminal: "400000030001", time: "20240103080200"),
            fare(sequence: 1, amount: 10000, kind: "02", terminal: "000000000000", time: "20240102120000"),
            fare(sequence: 1, amount: 0, kind: "09", terminal: "400000020002", time: "20240101123332"),
        ].map { RawRecord(sfi: 0x18, hex: $0) }
        let info = "0001400020200101209912310000000000000000000000000000000000000000"
        let raw = RawWallet(application: .cityUnion, balance: 1320, files: [RawWallet.key(0x15): info], records: records)
        let events = CardDecoder(database: database).wallets(CardSnapshot(readAt: .now, wallets: [raw]))[0].events
        #expect(events.map(\.balance) == [1320, 1320, nil])
    }
}

/// 0015 里没有卡号、主文件 05 里有的卡。
private struct MasterFileCard: CardChannel {
    actor State { var isMaster = false; var isSelected = false; func set(_ selected: Bool, _ master: Bool) { (isSelected, isMaster) = (selected, master) } }
    var hasMaster = true
    let state = State()
    let trip = fare(amount: 180, kind: "09", terminal: "400000020001", time: "20240102122028")

    func transmit(_ command: CardCommand) async throws -> CardResponse {
        #expect([0xA4, 0xB0, 0xB2, 0x5C, 0xCA].contains(command.ins))
        if command.ins == 0xA4 {
            let isMaster = command.data.hex.uppercased() == "3F00"
            if isMaster, !hasMaster { throw CancellationError() }
            let found = isMaster || command.data.hex.uppercased() == Application.cityUnion.aid
            await state.set(found, isMaster)
            return .init(data: [], status: found ? 0x9000 : 0x6A82)
        }
        guard await state.isSelected else { return .init(data: [], status: 0x6985) }
        let isMaster = await state.isMaster
        switch (command.ins, command.p1, isMaster) {
        case (0x5C, _, false): return .init(data: [0, 0, 0, 0], status: 0x9000)
        case (0xB0, 0x95, false):
            return .init(data: Bytes(hex: "0001400020200101209912310000000000000000000000000000000000000000")!, status: 0x9000)
        case (0xB0, 0x85, true): return .init(data: Bytes(hex: "847540000000FFFF0100400040000002123456782020010100")!, status: 0x9000)
        // 乘车复合记录，含形似卡号的终端号
        case (0xB0, 0x99, false): return .init(data: [], status: 0x6981)
        case (0xB2, 1, false) where command.p2 >> 3 == 0x19: return .init(data: Bytes(hex: "02813040000003123404001234")!, status: 0x9000)
        case (0xB2, 2, false) where command.p2 >> 3 == 0x19: return .init(data: Bytes(hex: "0909")!, status: 0x9000)
        case (0xB0, 0x9A, false): return .init(data: [], status: 0x6982)
        case (0xB2, 1, false) where command.p2 >> 3 == 0x18: return .init(data: Bytes(hex: trip)!, status: 0x9000)
        default: return .init(data: [], status: 0x6A82)
        }
    }
}

@Suite struct 读取全部文件 {
    @Test func 已有卡号也照读() async throws {
        let card = FakeCard(records: [0x1E: [journey(code: "00010011", time: "20261201083000", city: "2900")]])
        let plain = try await CardReader(channel: card).read()
        #expect(Set(plain.wallets[0].files.keys) == ["15", "17", "PBOC!", "EP0", "EP1"])
        let full = try await CardReader(channel: card).read(readsEverything: true)
        #expect((1...30).allSatisfy { full.wallets[0].files[String(format: "%02X", $0)] != nil })
        #expect(full.wallets[0].files["MF"] == "6A82")
        #expect(full.wallets[0].records == plain.wallets[0].records)
    }

    @Test func 记录文件与不让读的文件() async throws {
        let files = try await CardReader(channel: MasterFileCard()).read(readsEverything: true).wallets[0].files
        #expect(files["19R2"] == "0909")
        #expect(files["1A!"] == "6982")
        #expect(files["MF05"] != nil)
    }

    @Test func 主文件断开时保留已读到的() async throws {
        let files = try await CardReader(channel: MasterFileCard(hasMaster: false)).read(readsEverything: true).wallets[0].files
        #expect(files["19R2"] == "0909")
        #expect(files["MF!"] == "中断")
    }
}

@Suite struct 宜居畅通卡站点 {
    /// 19 文件第 02 条，时间为 yyMMddHHmmss
    private func ride(_ entry: String, _ entryTime: String, _ exit: String, _ exitTime: String) -> String {
        "022E0000" + entry + "4009" + entryTime + exit + "4107" + exitTime + "0000021C02002A0300002024010000000000000000000000"
    }

    private func wallet(_ ride: String) -> RawWallet {
        RawWallet(application: .cityUnion, balance: 0, files: ["19R2": ride], records: [
            .init(sfi: 0x18, hex: fare(amount: 540, kind: "09", terminal: "400000030002", time: "20240103083434")),
            .init(sfi: 0x18, hex: fare(amount: 0, kind: "09", terminal: "400000030007", time: "20240103080200")),
            .init(sfi: 0x18, hex: fare(amount: 270, kind: "09", terminal: "400000030009", time: "20240102083434")),
            .init(sfi: 0x18, hex: fare(amount: 0, kind: "09", terminal: "400000030007", time: "20240102081801")),
        ])
    }

    private var known: String { ride("0615", "240103080200", "1019", "240103083434") }

    @Test func 进出站都有且同一终端都认得() {
        let events = CardDecoder(database: database).events(wallet(known))
        #expect(events.map(\.stop.station) == ["江北机场T3航站楼", "冉家坝", "", "冉家坝"])
        #expect(events.map(\.direction) == [.exit, .entry, .exit, .entry])
    }

    /// 已进站未出站时，出站部分可能还是上一次的
    @Test func 时间对不上的一半不采用() {
        let events = CardDecoder(database: database).events(wallet(ride("0615", "240103080200", "1019", "231231083434")))
        #expect(events.map(\.stop.station) == ["", "冉家坝", "", "冉家坝"])
    }

    @Test func 再次读卡保留旧站点() {
        let old = CardSnapshot(readAt: .now, wallets: [wallet(known)])
        let new = CardSnapshot(readAt: .now, wallets: [RawWallet(application: .cityUnion, balance: 0, files: ["19R2": ride("0616", "240105080200", "0615", "240105083434")])])
        let merged = new.merging(older: old).merging(older: old)
        #expect(merged.wallets[0].records.filter { $0.sfi == 0x19 }.count == 1)
        #expect(CardDecoder(database: database).events(merged.wallets[0]).first?.stop.station == "江北机场T3航站楼")
    }

    @Test func 库里有的终端仍分进出站() {
        let records = [
            fare(amount: 540, kind: "09", terminal: "400000037184", time: "20240103083434"),
            fare(amount: 0, kind: "09", terminal: "400000038957", time: "20240103080200"),
        ].map { RawRecord(sfi: 0x18, hex: $0) }
        let events = CardDecoder(database: database).events(RawWallet(application: .cityUnion, balance: 0, records: records))
        #expect(events.map(\.stop.station) == ["江北机场T3航站楼", "冉家坝"])
        #expect(events.map(\.direction) == [.exit, .entry])
        #expect(events.map(\.stop.city) == ["6900", "6900"])
    }
}

@Suite struct 推算余额 {
    private func balances(_ records: [String]) -> [Int?] {
        let raw = RawWallet(application: .wuhan, balance: 60, records: records.map { RawRecord(sfi: 0x18, hex: $0) })
        return CardDecoder(database: database).wallets(CardSnapshot(readAt: .now, wallets: [raw]))[0].events.map(\.balance)
    }

    @Test func 从当前余额往回推() {
        #expect(balances([
            fare(sequence: 9, amount: 160, kind: "09", terminal: "102701000001", time: "20240103080000"),
            fare(sequence: 4, amount: 100, kind: "02", terminal: "102704000001", time: "20240102080000"),
            fare(sequence: 8, amount: 360, kind: "09", terminal: "102702000001", time: "20240101080000"),
        ]) == [60, 220, 120])
    }

    @Test func 序号断开就停() {
        #expect(balances([
            fare(sequence: 9, amount: 160, kind: "09", terminal: "102701000001", time: "20240103080000"),
            fare(sequence: 7, amount: 160, kind: "09", terminal: "102701000001", time: "20240102080000"),
        ]) == [60, nil])
    }
}

@Suite struct 卡号 {
    @Test func 从主文件补读() async throws {
        let new = try await CardReader(channel: MasterFileCard()).read(uid: "A1B2C3D4")
        #expect(new.identity == "cityUnion-4000000212345678")
        #expect(new.wallets[0].files["19R2"] == "0909")
        #expect(new.wallets[0].files["1A!"] == "6982")
        let old = try await CardReader(channel: MasterFileCard(hasMaster: false)).read()
        #expect(old.identity == nil)
        #expect(old.wallets[0].records.count == 1)
        #expect(new.isSameCard(as: old))
        #expect(!old.isSameCard(as: new))
    }

    /// 厦门 e 通卡的 0015：日期后面不是卡号，以前拿来当了卡号
    @Test func 厦门旧布局() async throws {
        let raw = RawWallet(application: .cityUnion, balance: 0, files: ["15": "0000000020260401203103310000202604100000001000000000000000000000"])
        let info = CardInfo(raw)
        #expect(info.number == nil && info.city == nil)
        #expect(info.issued == ChinaTime.date("20260401") && info.expires == ChinaTime.date("20310331"))
        let old = CardSnapshot(readAt: .now, wallets: [raw], uid: "6A000001")
        #expect(old.identity == "uid-6A000001")
        // 以后读出了卡号，仍认得是同一张
        #expect(try await CardReader(channel: MasterFileCard()).read(uid: "6A000001").isSameCard(as: old))
        #expect(try await !CardReader(channel: MasterFileCard()).read(uid: "6A000002").isSameCard(as: old))
    }

    /// 0015 不写城市，从主文件 05 认出是厦门的
    @Test func 厦门卡名() {
        var files = ["15": "0000000020260401203103310000202604100000001000000000000000000000",
                     "MF05": "40003610000102000000361022700123456700008012270012345678202604012026040100000000000001234567"]
        func wallet() -> Wallet { CardDecoder(database: database).wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .cityUnion, balance: 0, files: files)]))[0] }
        #expect(wallet().name == "厦门e通卡")
        #expect(wallet().info?.city == "3930")
        #expect(wallet().number == "8012270012345678")
        files["MF05"] = nil
        #expect(wallet().name == "城市一卡通")
    }

    /// 只有住建部应用的上海老卡，从 0015 开头认出来
    @Test func 上海老卡名() {
        let raw = RawWallet(application: .cityUnion, balance: 760, files: ["15": "869820007590FFFF82052000A1B2C3D401020304" + "20200803202910192614"])
        let wallet = CardDecoder(database: database).wallets(CardSnapshot(readAt: .now, wallets: [raw]))[0]
        #expect(wallet.name == "上海公共交通卡")
        #expect(wallet.info?.city == "2900")
        #expect(wallet.issued == ChinaTime.date("20200803") && wallet.expires == ChinaTime.date("20291019"))
    }

    @Test func 武汉通主文件() {
        let info = CardInfo(RawWallet(application: .wuhan, balance: 0, files: [
            "0A": String(repeating: "0", count: 64), "MF0A": "8971234567" + String(repeating: "F", count: 54),
            "MF05": "000200202401010100000000000000002034010120240101080100",
        ]))
        #expect(info.number == "8971234567")
        #expect(info.issued == ChinaTime.date("20240101"))
        #expect(info.expires == ChinaTime.date("20340101"))
    }

    @Test func 读不到卡号时用固定的UID() {
        #expect(CardSnapshot(readAt: .now, wallets: [], uid: "a1b2c3d4").identity == "uid-A1B2C3D4")
        #expect(CardSnapshot(readAt: .now, wallets: [], uid: "08b2c3d4").identity == nil)
    }
}

@Suite struct 同拼音城市 {
    @Test(arguments: [("04021147", "紫阳"), ("05021143", "宁化")])
    func 福州地铁(code: String, station: String) throws {
        let record = RawRecord(sfi: 0x1E, hex: journey(code: code, amount: 300, time: "20251109122447", city: "3910"))
        let wallet = RawWallet(application: .tUnion, balance: 100, records: [record])
        let stop = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first?.stop)
        #expect(stop.city == "3910")
        #expect(stop.line == "2号线")
        #expect(stop.station == station)
    }

    /// 1 号线从起点 11 起，其余各线从起点 31 起，以实卡确认过的站点为例。
    @Test(arguments: [("04011114", "1号线", "福州火车站"), ("04011127", "1号线", "排下"), ("04151131", "滨海快线", "福州火车站"),
                      ("04021142", "2号线", "祥坂"),
                      ("04041135", "4号线", "凤凰池"), ("04041151", "4号线", "城门"), ("04041152", "4号线", "螺洲温泉"),
                      ("04051147", "5号线", "螺洲古镇"), ("04061132", "6号线", "林浦")])
    func 福州地铁各线站点(code: String, line: String, station: String) throws {
        let record = RawRecord(sfi: 0x1E, hex: journey(code: code, amount: 200, time: "20260611161149", city: "3910"))
        let wallet = RawWallet(application: .tUnion, balance: 100, records: [record])
        let stop = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first?.stop)
        #expect(stop.line == line)
        #expect(stop.station == station)
    }

    /// 站名还没收的，至少认出线路；库里没有的线路号不猜。
    @Test(arguments: [("04011105", "1号线"), ("04041105", "4号线"), ("04051105", "5号线"), ("04061105", "6号线"), ("04021199", "2号线"), ("04091105", "")])
    func 福州地铁的线路(code: String, line: String) throws {
        let record = RawRecord(sfi: 0x1E, hex: journey(code: code, amount: 200, time: "20260611161149", city: "3910"))
        let wallet = RawWallet(application: .tUnion, balance: 100, records: [record])
        let stop = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first?.stop)
        #expect(stop.kind == "地铁")
        #expect(stop.line == line)
        #expect(stop.station.isEmpty)
    }

    /// 不写行程记录的，从 1A 读线路与站点。终端号特意用库里没有的。
    @Test func 福州地铁的1A() throws {
        let ride = "27017D01010066320700000000010239103910000350005000000100035000500000010000000000000035000000000000153100000000043504140000000015310537202608121136112026081212010900000000041500000000000003E80000012C"
        func events(_ wallet: RawWallet) throws -> [Event] {
            try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events)
        }
        let records = [("413199000002", 300, "20260812120109"), ("413199000001", 0, "20260812113611"), ("413199000001", 0, "20260801080000")].map {
            RawRecord(sfi: 0x18, hex: fare(amount: $0.1, kind: "09", terminal: $0.0, time: $0.2))
        }
        let wallet = RawWallet(application: .tUnion, balance: 700, files: ["1AR": ride], records: records)
        let result = try events(wallet)
        #expect(result.map(\.stop.station) == ["福州火车站", "凤凰池", "凤凰池"])
        #expect(result.map(\.stop.line) == ["滨海快线", "4号线", "4号线"])
        #expect(result.map(\.direction) == [.exit, .entry, nil])

        // 出站终端的第三字节也有写 06 的
        let other = ride.replacingOccurrences(of: "0435041400000000153105372026081211361120260812120109", with: "1531043000000000043506192026081211361120260812120109")
            .replacingOccurrences(of: "00000000000000350000000000001531", with: "00000000000015310000000000000035")
        #expect(other != ride)
        let reversed = try events(RawWallet(application: .tUnion, balance: 700, files: ["1AR": other], records: records))
        #expect(reversed.map(\.stop.station) == ["凤凰池", "福州火车站", "福州火车站"])
        #expect(reversed.map(\.stop.line) == ["4号线", "滨海快线", "滨海快线"])

        // 再坐一次后 1A 被覆盖，旧的那条仍在
        let newer = ride.replacingOccurrences(of: "20260812", with: "20260901")
        let merged = CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 700, files: ["1AR": newer])])
            .merging(older: CardSnapshot(readAt: .distantPast, wallets: [wallet]))
        #expect(try events(merged.wallets[0]).map(\.stop.station) == ["福州火车站", "凤凰池", "凤凰池"])
    }

    /// 布局取自实卡，流水号与时间已改。刚进站，出站那几栏还是上一趟的
    @Test func 福州地铁进站后的1A() throws {
        let hex = "27017D01010000000000000000010139103910000350005000000100035000500000010000000000000032000000000000003200000000063204010000000006320518" + "2026090101012320260901010027" + "00000000" + "06060000000000000DAC0000012C"
        let ride = RawRecord(sfi: 0x1A, hex: hex)
        let fields = ride.fields(in: .tUnion)
        #expect(fields.map(\.hex).joined() == hex)
        func value(_ name: String) -> RecordField? { fields.first { $0.name == name } }
        #expect(value("进站线路")?.hex == "06" && value("出站线路")?.hex == "06")
        #expect(value("进站金额")?.money == 0 && value("进站余额")?.money == 3500 && value("出站金额")?.money == 300)
        let records = [("413199000001", 0, "20260901010123"), ("413199000002", 300, "20260901010027")].map {
            RawRecord(sfi: 0x18, hex: fare(amount: $0.1, kind: "09", terminal: $0.0, time: $0.2))
        }
        let wallet = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 3500, files: ["1AR": hex], records: records)])).first)
        #expect(wallet.events.map(\.direction) == [.entry, .exit])
        #expect(wallet.events.map(\.stop.station) == ["林浦", "林浦"])
        #expect(wallet.otherEnd(of: 0) == nil && wallet.otherEnd(of: 1) == nil)
        // 终端编号里没有线路时，看另写的线路
        let bare = hex.replacingOccurrences(of: "0000000006320401", with: "0000000000000000")
        let fallback = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 3500, files: ["1AR": bare], records: records)])).first)
        #expect(fallback.events[0].stop.station == "林浦" && fallback.events[0].stop.line == "6号线")
    }

    /// 1A 的布局全国一致：城市都能认，站点编号对得上库才有站名
    @Test func 各地的1A() throws {
        // 布局取自重庆实卡，时间与流水号已改
        let ride = "27017D0101008796020000000001026900690001656900FFFFFFFF01656900FFFFFFFF03064005050000000322410700000000030640050041318003224107000000002026071515175920260715162412000002BC030300000000020300000000021C00"
        func events(_ ride: String, entry: String = "413199000001", exit: String = "413199000002", journeys: [RawRecord] = []) throws -> [Event] {
            let records = [(2, exit, 540, "20260715162412"), (1, entry, 0, "20260715151759")].map {
                RawRecord(sfi: 0x18, hex: fare(sequence: $0.0, amount: $0.2, kind: "09", terminal: $0.1, time: $0.3))
            }
            let wallet = RawWallet(application: .tUnion, balance: 230, files: ["1AR": ride], records: records + journeys)
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events)
        }
        let chongqing = try events(ride)
        #expect(chongqing.map(\.stop.station) == ["红旗河沟", "花溪"])
        #expect(chongqing.map(\.stop.city) == ["6900", "6900"])
        #expect(chongqing.map(\.direction) == [.exit, .entry])

        // 换成武汉：左右两种写法都认，对不上的只有城市
        func wuhan(_ entry: String, _ exit: String) -> String {
            let cities = ride.replacingOccurrences(of: "026900690001", with: "025210521001")
            return cities.replacingOccurrences(of: "03064005050000000322410700000000", with: entry + exit)
        }
        #expect(try events(wuhan("0002024700000000", "0000000000020246")).map(\.stop.station) == ["宝通寺", "街道口"])
        let unknown = try events(wuhan("0000000000009999", "0000000000000000"))
        #expect(unknown.map(\.stop.city) == ["5210", "5210"])
        #expect(unknown.allSatisfy { $0.stop.kind == "地铁" && $0.stop.station.isEmpty && !$0.isKnown })

        // 认不出站的，原文与待补的站点编号都在；备注仍只跟着各自的记录
        #expect(unknown.allSatisfy { $0.related == [RawRecord(sfi: 0x1A, hex: wuhan("0000000000009999", "0000000000000000"))] })
        #expect(unknown[1].dataRow == "5210,0000000000009999,地铁,,")
        #expect(unknown.allSatisfy { $0.raw.map(\.sfi) == [0x18] })

        // 卡里写的城市比登记的终端号可信；同城的登记仍然可用
        #expect(try events(wuhan("0000000000009999", "0000000000000000"), entry: "413106073492").last?.stop.city == "5210")
        #expect(try events(wuhan("0000000000009999", "0000000000000000"), entry: "413180119072").last?.stop.station == "宝通寺")

        // 已有行程记录的不动
        let bus = RawRecord(sfi: 0x1E, hex: journey(kind: "03", terminal: "413199000001", code: "0316", time: "20260715151759", city: "6900"))
        #expect(try events(ride, journeys: [bus]).last?.stop.station == "工贸")
        #expect(try events(ride, journeys: [bus]).last?.related.map(\.hex) == [ride])
        // 城市码不存在的不猜
        #expect(try events(ride.replacingOccurrences(of: "026900690001", with: "020000000001")).allSatisfy { $0.stop.city == nil })
    }

    /// 没写行程的乘车与充值，前后余额逐笔对得上才补
    @Test func 补上中间的余额() throws {
        func balances(rideSequence: Int = 3, topUp: Int = 1000, current: Int = 700) throws -> [Int?] {
            func record(_ sequence: Int, _ amount: Int, _ kind: String, _ time: String) -> RawRecord {
                RawRecord(sfi: 0x18, hex: fare(sequence: sequence, amount: amount, kind: kind, terminal: "413199000001", time: time))
            }
            let records = [
                RawRecord(sfi: 0x1E, hex: journey(kind: "06", subtype: "02", code: "0126", amount: 200, balance: 800, time: "20240830090000", city: "6900")),
                record(rideSequence, 500, "09", "20240807150713"), record(2, 0, "09", "20240807140713"), record(1, topUp, "02", "20240807090713"),
                RawRecord(sfi: 0x1E, hex: journey(kind: "06", subtype: "02", code: "0126", amount: 200, balance: 500, time: "20240619210713", city: "6900")),
            ] + [record(9, 100, "09", "20240901090000")]
            let wallet = RawWallet(application: .tUnion, balance: current, files: [:], records: records)
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first).events.map(\.balance)
        }
        #expect(try balances() == [700, 800, 1000, 1500, 1500, 500])
        // 差一笔、序号断开，都不补
        #expect(try balances(topUp: 900) == [700, 800, nil, nil, nil, 500])
        #expect(try balances(rideSequence: 4) == [700, 800, nil, nil, nil, 500])
        // 与前面对不上，最新一笔之后仍是现在的余额
        #expect(try balances(current: 600) == [600, 800, 1000, 1500, 1500, 500])
    }

    /// 重庆区县公交按原价写余额，实际扣的是折后价
    @Test func 区县公交打折后的余额() throws {
        func rides(_ acquirer: String) throws -> [Int?] {
            // 1.60 扣 1.80 之前还有 1.80：写成 -0.20，其实是零
            let trips: [(String, Int, String, Int, String)] = [
                ("06", 180, "FFFFFFEC", 180, "20250612103015"), ("06", 180, "000000A0", 179, "20250611143515"),
                ("04", 180, "00000154", 178, "20250610104512"), ("03", 0, "000000A0", 177, "20250610102712"), ("06", 180, "00000208", 176, "20250609102433"),
            ]
            let records = trips.flatMap { kind, amount, balance, sequence, time in
                let hex = journey(kind: kind, terminal: "413101764514", subtype: "02", code: "0126", amount: amount, balance: 0, time: time, city: "6900")
                return [RawRecord(sfi: 0x1E, hex: hex.prefix(42) + balance + hex.dropFirst(50).prefix(18) + acquirer + "6900FFFFFFFF" + hex.dropFirst(84)),
                        RawRecord(sfi: 0x18, hex: fare(sequence: sequence, amount: amount, kind: "09", terminal: "413101764514", time: time))]
            }
            let wallet = RawWallet(application: .tUnion, balance: 0, files: [:], records: records)
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first).events.map(\.balance)
        }
        #expect(try rides("1139") == [0, 180, 360, 540, 540])
        #expect(try rides("1165") == [-20, 160, 340, 160, 520])
    }

    /// 前面没有已知余额时，靠交易序号与第一次充值
    @Test func 补上最早的余额() throws {
        func balances(_ application: Application = .tUnion, current: Int, _ records: [(sequence: Int, amount: Int, kind: String)]) throws -> [Int?] {
            let records = records.enumerated().map { index, record in
                RawRecord(sfi: 0x18, hex: fare(sequence: record.sequence, amount: record.amount, kind: record.kind, terminal: "200011012407",
                                               time: "202507\(20 - index)090000"))
            }
            let wallet = RawWallet(application: application, balance: current, files: [:], records: records)
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first).events.map(\.balance)
        }
        // 上海的消费与充值合在一起数，两个钱包都推得出
        let shared = [(6, 300, "09"), (5, 1000, "02"), (4, 500, "09"), (3, 1000, "02")]
        for application in [Application.tUnion, .cityUnion] {
            #expect(try balances(application, current: 1200, shared) == [1200, 1500, 500, 1000])
        }
        // 各数各的
        #expect(try balances(current: 700, [(2, 300, "09"), (1, 0, "09"), (1, 1000, "02")]) == [700, 1000, 1000])
        // 序号断开之后的不补
        #expect(try balances(current: 700, [(9, 300, "09"), (8, 0, "09"), (5, 200, "09"), (1, 5000, "02")]) == [700, 1000, nil, nil])
    }

    /// 上海写 07，厦门与重庆写 19；按时间对到各自的记录上
    @Test func 各地自定的行程文件() throws {
        func event(_ time: String, _ files: [String: String], records: [RawRecord] = []) throws -> Event {
            let record = RawRecord(sfi: 0x18, hex: fare(amount: 500, kind: "09", terminal: "413199000001", time: time))
            let wallet = RawWallet(application: .tUnion, balance: 1000, files: files, records: [record] + records)
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first)
        }
        let shanghai = "07031126F401E80300007EA48BAA3000"
        let metro = "053E000201012302112026121122091201010904022026121122493400000000000000000000000000002026121100012026121100010000021C000000000000"
        let brt = "023E0002210302032609171814072121030226091718453700AC000200019B015000000000000000000000000000000000000000000000000000000000000000"
        let bus = "013E0001001301072612121653560001001301072612121653560001500000000000000000000000000000000000000000000000000000000000000000000000"
        let settlement = "014E00002026111812201100000000032A0000010E00100410014131800367445015420100000163000000000000012C1610005015420100000000000000000000000000000000000000000000000000"
        let chongqing = "024E000010041001413180031712061540022026111811593910041001413180036744501542012026111812201100000009008C0A000020261100000000000000061500000000000000000000000000"
        for (city, time, key, hex, name, value) in [("2900", "20260417144212", "07R", shanghai, "余额", "E8030000"), ("3930", "20261211224934", "19R5", metro, "进站站点", "01230211"),
                                              ("3930", "20260917184537", "19R2", brt, "累计金额", "00019B"), ("3930", "20261212165356", "19R", bus, "线路", "0107"),
                                              ("6900", "20261118122011", "19R", settlement, "扣费前余额", "0000032A"), ("6900", "20261118115939", "19R2", chongqing, "进站终端", "413180031712")] {
            let related = try event(time, [key: hex, "19R9": "093E" + String(repeating: "00", count: 62)]).related
            #expect(related.map(\.hex) == [hex])
            let fields = try #require(related.first).fields(in: .tUnion, city: city)
            #expect(fields.map(\.hex).joined() == hex)
            #expect(fields.first { $0.name == name }?.hex == value)
        }
        let fields = RawRecord(sfi: 0x07, hex: shanghai).fields(in: .tUnion, city: "2900")
        #expect(fields.compactMap(\.money) == [500, 1000])
        // 厦门公交的上下行在 1E 里，去程与回程不同；BRT 没有
        for (hex, value) in [("0600004131015053430200290000000100000000500000039820260311120217393011343930FFFFFFFF000000000000", "01"),
                             ("0600004131015056950200290000000000000000000000039820260311123819393011343930FFFFFFFF000000000000", "00"),
                             ("0400004131014245700221210302000000000000AC0000013F20260917184537393011343930FFFFFFFF000000000000", nil)] as [(String, String?)] {
            let fields = RawRecord(sfi: 0x1E, hex: hex).fields(in: .tUnion)
            #expect(fields.map(\.hex).joined() == hex)
            #expect(fields.first { $0.name == "上下行" }?.hex == value)
        }
        // 别的城市不套用
        #expect(RawRecord(sfi: 0x19, hex: bus).fields(in: .tUnion, city: "1000").isEmpty)
        // 差一秒就不算
        #expect(try event("20260417144211", ["07R": shanghai]).related.isEmpty)
        #expect(try event("20261211224935", ["19R5": metro]).related.isEmpty)

        // 再读时已被覆盖，旧的仍在；没对上交易的不留
        let fareRecord = RawRecord(sfi: 0x18, hex: fare(amount: 500, kind: "09", terminal: "413199000001", time: "20261211224934"))
        let older = CardSnapshot(readAt: .distantPast, wallets: [RawWallet(application: .tUnion, balance: 0, files: ["19R5": metro, "19R2": brt], records: [fareRecord])])
        let newer = CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 0, files: ["19R5": "053E01", "19R2": "023E01"])])
        #expect(newer.merging(older: older).wallets[0].records.filter { $0.sfi == 0x19 }.map(\.hex) == [metro])
    }

    /// 逐字段拆开，拼回去与原文一字不差
    @Test func 原始数据的字段() {
        let ride = RawRecord(sfi: 0x1A, hex: "27017D0101008796020000000001026900690001656900FFFFFFFF01656900FFFFFFFF03064005050000000322410700000000030640050041318003224107000000002026071515175920260715162412000002BC030300000000020300000000021C00")
        let journeyRecord = RawRecord(sfi: 0x1E, hex: "04000041310114610001050211430000000000012C00000C802025110912244739100003500050000001000000000000")
        let fareRecord = RawRecord(sfi: 0x18, hex: "0001000000000001F40941318012632220240807150836")
        for record in [ride, journeyRecord, fareRecord] { #expect(record.fields(in: .tUnion).map(\.hex).joined() == record.hex) }
        func value(_ record: RawRecord, _ name: String) -> RecordField? { record.fields(in: .tUnion).first { $0.name == name } }
        #expect(value(ride, "进站城市")?.hex == "6900")
        #expect(value(ride, "进站站点")?.hex == "0306400505000000")
        #expect(value(ride, "出站时间")?.hex == "20260715162412")
        #expect(value(ride, "进站线路")?.hex == "03" && value(ride, "进站余额")?.money == 770 && value(ride, "出站金额")?.money == 540)
        #expect(value(journeyRecord, "城市")?.hex == "3910")
        #expect(value(journeyRecord, "线路与站点")?.hex == "05021143000000")
        #expect(value(journeyRecord, "余额")?.money == 3200)
        #expect(value(fareRecord, "终端号")?.hex == "413180126322")
        #expect(value(fareRecord, "金额")?.money == 500)
        #expect(RawRecord(sfi: 0x1A, hex: "2702").fields(in: .tUnion).isEmpty)

        // 分段计费的公交、发卡信息与管理信息
        let bus = RawRecord(sfi: 0x1A, hex: "27027D010100000000000000000002584012215840FFFFFFFF000036212E4253303434323744000000022400242220251018171520000000C8AB584012215840FFFFFFFF00000036304253303434323744000000022400242220251018172421000000780000000000C833600000A55A1A190000000000000000000000000000")
        let issue = RawRecord(sfi: 0x15, hex: "02215840FFFFFFFF0201" + "03105840000000000001" + "20251012204143120000")
        let management = RawRecord(sfi: 0x17, hex: "000001565800584000010100" + String(repeating: "00", count: 48))
        for record in [bus, issue, management] { #expect(record.fields(in: .tUnion).map(\.hex).joined() == record.hex) }
        #expect(value(bus, "上车时间")?.hex == "20251018171520")
        #expect(value(bus, "下车时间")?.hex == "20251018172421")
        #expect(value(bus, "下车城市")?.hex == "5840")
        #expect(value(bus, "上车车辆")?.hex == "4253303434323744")
        #expect(bus.fields(in: .tUnion).compactMap(\.money) == [200, 120])
        #expect(value(issue, "启用日期")?.hex == "20251012")
        #expect(value(management, "城市代码")?.hex == "5840")
    }

    /// 这几处的闸机不写行程记录，只有交易记录里的终端号可认。
    @Test(arguments: [("413106073492", "达道"), ("413101261439", "南门兜"), ("413106073557", "南门兜"), ("413106284551", "福州火车站"), ("413106284556", "福州火车站"), ("413106284905", "凤凰池"),
                      ("413106284565", "福州火车站"), ("413106284900", "凤凰池"),
                      ("413106073697", "东街口"), ("413101986885", "三叉街"), ("413106073711", "东街口"), ("413101986907", "三叉街"),
                      ("413106284570", "福州火车站"), ("413180077897", "机场")])
    func 福州地铁的终端号(terminal: String, station: String) throws {
        let record = RawRecord(sfi: 0x18, hex: fare(amount: 200, kind: "09", terminal: terminal, time: "20260611161149"))
        let wallet = RawWallet(application: .tUnion, balance: 100, records: [record])
        let event = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first)
        #expect(event.isKnown)
        #expect(event.stop.city == "3910")
        #expect(event.stop.kind == "地铁")
        #expect(event.stop.station == station)
    }

    /// 线路字段写 0001 的不是 1 路，不显示线路。别的数字照旧读。
    @Test(arguments: [("0001", ""), ("0059", "59"), ("0101", "K101")])
    func 三明公交(code: String, line: String) throws {
        let hex = journey(kind: "06", subtype: "02", code: code, amount: 200, time: "20260611214217", city: "3950")
        let wallet = RawWallet(application: .tUnion, balance: 100, records: [RawRecord(sfi: 0x1E, hex: hex)])
        let stop = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first?.stop)
        #expect(stop.city == "3950")
        #expect(stop.line == line)
    }

    /// 线路码与终端号前两位取自实卡，其余是编的
    @Test(arguments: [("24", "0E25", "362"), ("31", "1291", "M475"), ("24", "0E99", "M373")])
    func 深圳公交(company: String, code: String, line: String) throws {
        let hex = "0600000002\(company)00000002\(code)000000001F000000780000100020260601120000518002215840FFFFFFFF000000000000"
        let wallet = RawWallet(application: .tUnion, balance: 100, records: [RawRecord(sfi: 0x1E, hex: hex)])
        let stop = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first?.stop)
        #expect(stop.city == "5840")
        #expect(stop.line == line)
    }

    @Test func 按省份区分() {
        let database = StationDatabase.shared
        #expect(!database.devices(inCity: "3910").isEmpty) // 福州，不是江西抚州
        #expect(database.devices(inCity: "4370").isEmpty)
        #expect(!database.devices(inCity: "3050").isEmpty) // 苏州，不是安徽宿州
        #expect(database.devices(inCity: "3740").isEmpty)
        #expect(!database.devices(inCity: "3450").isEmpty) // 台州
    }
}

@Suite struct 扣款渠道 {
    private func channels(_ wallets: [RawWallet]) -> [[Application?]] {
        CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: wallets)).map { $0.events.map(\.channel) }
    }

    /// 同一笔两个钱包都有：4131 是交通联合，本地终端是城市一卡通，充值不分
    @Test func 双钱包按终端号分() {
        let records = [
            RawRecord(sfi: 0x18, hex: "0003000320000000C80941310623211920250603075012"),
            RawRecord(sfi: 0x18, hex: "0002000320000001900920001102520320250521103020"),
            RawRecord(sfi: 0x18, hex: "00010004B0000003E80220009500104620250521102111"),
        ]
        let expected: [Application?] = [.tUnion, .cityUnion, nil]
        #expect(channels([RawWallet(application: .tUnion, balance: 600, records: records),
                          RawWallet(application: .cityUnion, balance: 600, records: records)]) == [expected, expected])
    }

    /// 行程记录只在交通联合里，另一个钱包的同一笔也要有线路。记录结构取自实卡，时间已改
    @Test func 双钱包共用行程() throws {
        let fare = RawRecord(sfi: 0x18, hex: "0028000320000000C80941310623211920250610074520")
        let ride = RawRecord(sfi: 0x1E, hex: "0600004131062321190201260000690000000000C80000025820250610074520690011396900FFFFFFFF000000000000")
        let wallets = CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [
            RawWallet(application: .tUnion, balance: 600, records: [ride, fare]), RawWallet(application: .cityUnion, balance: 600, records: [fare])]))
        for wallet in wallets {
            let event = try #require(wallet.events.first)
            #expect(event.stop.title == "126路")
            #expect(event.chongqingArea == .county)
            #expect(event.balance == 600)
            #expect(event.channel == .tUnion)
        }
        #expect(RideStatistics([wallets], in: nil).rides == 1)
    }

    /// 上海地铁没写行程记录，进站后还充过值。记录结构取自实卡，时间已改，两个钱包都要分出进出站，配成一趟
    @Test func 双钱包都有进出站() throws {
        let records = ["0027000320000001900920001102520320250512103517", "00260004B0000003E80220009500104620250512102608", "00250000C8000000000920001101245420250512100512"]
            .map { RawRecord(sfi: 0x18, hex: $0) }
        func wallets(_ applications: [Application]) -> [Wallet] {
            CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: applications.map { RawWallet(application: $0, balance: 800, records: records) }))
        }
        for wallet in wallets([.tUnion, .cityUnion]) + wallets([.cityUnion]) {
            #expect(wallet.events.map(\.direction) == [.exit, nil, .entry])
            #expect(wallet.events.map(\.stop.title) == ["龙阳路", "充值", "新闸路"])
            #expect(wallet.otherEnd(of: 0) == wallet.events[2])
        }
    }

    /// 只有一个钱包时，本地终端号也是按这个钱包扣的
    @Test func 单钱包就是它自己() {
        let records = [RawRecord(sfi: 0x18, hex: "0002000320000001900920001102520320250521103020")]
        #expect(channels([RawWallet(application: .tUnion, balance: 600, records: records)]) == [[.tUnion]])
        #expect(channels([RawWallet(application: .cityUnion, balance: 600, records: records)]) == [[.cityUnion]])
    }
}

@Suite struct 行程配对 {
    private func wallet(_ exitBalance: Int, city: String = "3910", exit: String = "20251109101447", sequences: [Int] = []) throws -> Wallet {
        let records = [
            RawRecord(sfi: 0x1E, hex: journey(kind: "04", code: "05021143", amount: 300, balance: exitBalance, time: exit, city: city)),
            RawRecord(sfi: 0x1E, hex: journey(kind: "03", code: "04021147", balance: 3500, time: "20251109094816", city: "3910")),
        ] + zip(sequences, [(300, exit), (0, "20251109094816")]).map {
            RawRecord(sfi: 0x18, hex: fare(sequence: $0, amount: $1.0, kind: "09", terminal: "413100000001", time: $1.1))
        }
        return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: exitBalance, records: records)])).first)
    }

    @Test func 余额对得上才配对() throws {
        let trip = try wallet(3200)
        #expect(trip.otherEnd(of: 0)?.stop.station == "紫阳")
        #expect(trip.otherEnd(of: 1)?.stop.station == "宁化")
        #expect(trip.otherEnd(of: 2) == nil)
        // 中间还扣过别的钱
        #expect(try wallet(3000).otherEnd(of: 0) == nil)
        #expect(try wallet(3200, city: "2900").otherEnd(of: 0) == nil)
    }

    /// 09:48 进站后漏了一次出站和一次进站，12:24 的出站是另一趟的
    @Test func 漏了刷卡的统计成两趟() throws {
        let split = RideStatistics([[try wallet(3200, exit: "20251109122447", sequences: [9, 6])]], in: nil)
        #expect(split.rides == 2)
        #expect(split.longest == nil)
        #expect(RideStatistics([[try wallet(3200, exit: "20251109122447", sequences: [7, 6])]], in: nil).rides == 1)
        #expect(RideStatistics([[try wallet(3200, exit: "20251109122447")]], in: nil).rides == 2)
    }

    /// 上海的充值与消费共用序号，在站内充值不算漏了刷卡
    @Test func 站内充值不拆开() {
        func event(_ time: String, _ sequence: Int, _ direction: Direction?, topUp: Bool = false) -> Event {
            Event(date: ChinaTime.date(time)!, amount: topUp ? 1000 : direction == .exit ? 400 : 0, balance: nil, isTopUp: topUp, direction: direction,
                  stop: Stop(city: "2900", kind: topUp ? "充值" : "地铁", line: "", station: ""), isKnown: true, terminal: "",
                  raw: [RawRecord(sfi: 0x18, hex: fare(sequence: sequence, amount: 0, kind: topUp ? "02" : "09", terminal: "413100000001", time: time))])
        }
        let events = [event("20260418193038", 19, .exit), event("20260418185232", 18, nil, topUp: true), event("20260418184901", 17, .entry)]
        #expect(RideStatistics([[Wallet(name: "", currency: "CNY", events: events)]], in: nil).rides == 1)
        #expect(RideStatistics([[Wallet(name: "", currency: "CNY", events: [events[0], events[2]])]], in: nil).rides == 2)
    }

    /// 没有行程记录的地铁：零元进站，紧接着扣款出站
    @Test func 按刷卡规律认地铁() throws {
        func events(sequences: (Int, Int) = (5, 6), entry: Int = 0, terminals: (String, String) = ("413199000001", "413199000002"),
                    exit: String = "20240807150836", extra: [RawRecord] = []) throws -> [Event] {
            let records = [
                RawRecord(sfi: 0x18, hex: fare(sequence: sequences.1, amount: 500, kind: "09", terminal: terminals.1, time: exit)),
                RawRecord(sfi: 0x18, hex: fare(sequence: sequences.0, amount: entry, kind: "09", terminal: terminals.0, time: "20240807142029")),
            ] + extra
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 100, records: records)])).first?.events)
        }
        let trip = try events()
        #expect(trip.map(\.stop.kind) == ["地铁", "地铁"])
        #expect(trip.map(\.direction) == [.exit, .entry])
        #expect(trip.allSatisfy { $0.stop.city == nil && !$0.isKnown }) // 城市与车站不猜

        // 序号不连、不是零元、同一台、隔得太久
        for other in [try events(sequences: (5, 7)), try events(entry: 100), try events(terminals: ("413199000001", "413199000001")),
                      try events(exit: "20240807182030")] {
            #expect(other.allSatisfy { $0.stop.kind == "公共交通" && $0.direction == nil })
        }
        // 写了行程记录的公交，零元是免费换乘
        let bus = RawRecord(sfi: 0x1E, hex: journey(kind: "06", terminal: "413199000001", subtype: "02", code: "0001", time: "20240807142029", city: "6900"))
        #expect(try events(extra: [bus]).allSatisfy { $0.direction == nil && $0.stop.kind != "地铁" })
        // 已登记的终端号保留站名，只补进出站
        let known = try events(terminals: ("413106073492", "413101261439"))
        #expect(known.map(\.stop.station) == ["南门兜", "达道"])
        #expect(known.map(\.direction) == [.exit, .entry])
    }

    /// 武汉这几台闸机不写行程记录，暂按终端号认
    @Test(arguments: [("413180126845", "413180126322", "武汉火车站", "街道口"), ("413180119072", "413180126320", "宝通寺", "街道口")])
    func 武汉地铁的终端号(entry: String, exit: String, from: String, to: String) throws {
        let records = [
            RawRecord(sfi: 0x18, hex: fare(sequence: 6, amount: 200, kind: "09", terminal: exit, time: "20240807211107")),
            RawRecord(sfi: 0x18, hex: fare(sequence: 5, amount: 0, kind: "09", terminal: entry, time: "20240807210212")),
        ]
        let events = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 100, records: records)])).first?.events)
        #expect(events.map(\.stop.station) == [to, from])
        #expect(events.map(\.direction) == [.exit, .entry])
        #expect(events.allSatisfy { $0.stop.city == "5210" && $0.isKnown })
    }

    /// 自动充满的卡，中间漏了一次出站与一次进站，余额照样对得上
    @Test func 隔得太久或序号不连不配对() throws {
        #expect(try wallet(3200, exit: "20251109122447").otherEnd(of: 0) == nil)
        #expect(try wallet(3200, exit: "20251109122447", sequences: [21, 20]).otherEnd(of: 0) != nil)
        #expect(try wallet(3200, sequences: [23, 20]).otherEnd(of: 0) == nil)
        // 序号相连就不看余额
        #expect(try wallet(3000, sequences: [21, 20]).otherEnd(of: 0) != nil)
    }

    /// 没有行程记录，后面又缺了几笔，余额推不出来：序号相连就配对
    @Test func 不知道余额时看序号() throws {
        func wallet(_ exit: Int) throws -> Wallet {
            let records = [
                RawRecord(sfi: 0x18, hex: fare(sequence: exit, amount: 300, kind: "09", terminal: "413106073711", time: "20260714183020")),
                RawRecord(sfi: 0x18, hex: fare(sequence: 48, amount: 0, kind: "09", terminal: "413106073697", time: "20260714180441")),
                RawRecord(sfi: 0x18, hex: fare(sequence: 25, amount: 400, kind: "02", terminal: "110230800024", time: "20260714162444")),
            ]
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 300, records: records)])).first)
        }
        let trip = try wallet(49)
        #expect(trip.events.allSatisfy { $0.balance == nil })
        #expect(trip.otherEnd(of: 0) == trip.events[1])
        #expect(trip.otherEnd(of: 1) == trip.events[0])
        #expect(try wallet(51).otherEnd(of: 0) == nil)
    }

    /// 结构取自实卡，日期与机具号已改：出站写的是扣款前的余额，第二趟进站后充过值
    @Test func 北京地铁的余额() throws {
        func ride(_ kind: String, _ sequence: Int, _ amount: Int, _ balance: Int, _ time: String, agency: String = "01011000") -> [RawRecord] {
            let record = journey(kind: kind, terminal: "300000000001", code: "010029", amount: amount, balance: balance, time: time, city: "1000")
            return [RawRecord(sfi: 0x1E, hex: record.prefix(68) + agency + record.dropFirst(76)),
                    RawRecord(sfi: 0x18, hex: fare(sequence: sequence, amount: amount, kind: "09", terminal: "300000000001", time: time))]
        }
        func wallet(_ records: [RawRecord]) throws -> Wallet {
            try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 0, records: records)])).first)
        }
        let topUp = RawRecord(sfi: 0x18, hex: fare(sequence: 2, amount: 1500, kind: "02", terminal: "110230800017", time: "20240102202705"))
        let trip = try wallet(ride("04", 4, 300, 2100, "20240102203640") + [topUp] + ride("03", 3, 0, 600, "20240102202424")
            + ride("04", 2, 300, 900, "20240102172515") + ride("03", 1, 0, 900, "20240102171832"))
        #expect(trip.events.map(\.balance) == [1800, 2100, 600, 600, 900])
        #expect(trip.otherEnd(of: 0) == trip.events[2])
        #expect(trip.otherEnd(of: 2) == trip.events[0])
        #expect(trip.otherEnd(of: 3) == trip.events[4])
        #expect(trip.otherEnd(of: 1) == nil)
        // 已经是扣款后的，不再减
        #expect(try wallet(ride("04", 2, 300, 600, "20240102172515") + ride("03", 1, 0, 900, "20240102171832")).events[0].balance == 600)
        #expect(try wallet(ride("04", 2, 100, 800, "20240102172515", agency: "11011000")).events[0].balance == 800)
    }
}

@Suite struct 重庆轨道 {
    @Test func 十五号线只认线路() throws {
        let records = ["1512", "0631"].map {
            RawRecord(sfi: 0x1E, hex: journey(code: $0, amount: 300, time: "20261120081500", city: "6900"))
        }
        for (record, expected) in zip(records, [("15号线", ""), ("6号线", "重庆东站")]) {
            let wallet = RawWallet(application: .tUnion, balance: 5000, records: [record])
            let event = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first)
            #expect(event.stop.kind == "地铁")
            #expect(event.stop.line == expected.0)
            #expect(event.stop.station == expected.1)
        }
    }
}

@Suite struct 重庆公交 {
    private func wallet(amount: Int = 0, balance: Int = 770, time: String = "20260715142953", acquirer: String = "1165") throws -> Wallet {
        let bus = journey(kind: "06", subtype: "02", code: "0898", amount: amount, balance: balance, time: time, city: "6900")
        let records = [
            RawRecord(sfi: 0x1E, hex: bus.prefix(68) + acquirer + bus.dropFirst(72)),
            RawRecord(sfi: 0x1E, hex: journey(code: "0316", amount: 270, balance: 770, time: "20260715141333", city: "6900")),
        ]
        return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: balance, records: records)])).first)
    }

    @Test func 线路代码与路号不同() throws {
        for (code, line) in [("4451", "445"), ("4869", "西彭专线"), ("7809", "D620"), ("9278", "D278"), ("D535", "D535"), ("0373", "373")] {
            let hex = bus(code, amount: 200, balance: 800, time: "20261120081500")
            #expect(try rides("1165", [hex]).events[0].stop.line == line)
        }
    }

    @Test func 主城与区县() throws {
        #expect(try wallet().events[0].chongqingArea == .urban)
        #expect(try wallet(acquirer: "1139").events[0].chongqingArea == .county)
        #expect(try wallet(acquirer: "0000").events[0].chongqingArea == nil)
        #expect(try wallet().events[1].chongqingArea == nil) // 地铁不分
    }

    @Test func 换乘优惠() throws {
        #expect(try wallet().transfer(of: 0)?.origin.stop.station == "工贸")
        #expect(try wallet().transfer(of: 1) == nil)
        #expect(try wallet(time: "20260715151333").transfer(of: 0) != nil)
        #expect(try wallet(time: "20260715151334").transfer(of: 0) == nil)
        #expect(try wallet(acquirer: "1139").transfer(of: 0) == nil)
        #expect(try wallet(amount: 180, balance: 590).transfer(of: 0) == nil)
        // 中间缺了记录
        #expect(try wallet(balance: 500).transfer(of: 0) == nil)
    }

    private func rides(_ issuer: String, _ hexes: [String]) throws -> Wallet {
        let files = ["15": issuer + "6900FFFFFFFF0201" + "03104920012345678901" + "2024010120341231" + "0000"]
        let records = hexes.map { RawRecord(sfi: 0x1E, hex: $0) }
        return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 0, files: files, records: records)])).first)
    }

    private func bus(_ line: String, amount: Int, balance: Int, time: String) -> String {
        let hex = journey(kind: "06", subtype: "02", code: line, amount: amount, balance: balance, time: time, city: "6900")
        return hex.prefix(68) + "1165" + hex.dropFirst(72)
    }

    @Test func 公交换轨道按原价减两元() throws {
        func trip(_ issuer: String = "0165", amount: Int = 500, entry: String = "20260715143713") throws -> Transfer? {
            try rides(issuer, [
                journey(kind: "04", code: "0316", amount: amount, balance: 2000 - amount, time: "20260715160713", city: "6900"),
                journey(kind: "03", code: "0316", balance: 2000, time: entry, city: "6900"),
                bus("0560", amount: 180, balance: 2000, time: "20260715140713"),
            ]).transfer(of: 0)
        }
        #expect(try trip()?.discount == 200)
        #expect(try trip()?.origin.stop.title == "560路")
        #expect(try trip(amount: 0)?.discount == 200)
        #expect(try trip(amount: 540) == nil) // 九折，没有换乘
        #expect(try trip("0139") == nil) // 别家的卡本来就是整元
        #expect(try trip(entry: "20260715150714") == nil)
    }

    @Test func 公交换公交与电梯() throws {
        let wallet = try rides("0165", [
            bus("0703", amount: 0, balance: 2000, time: "20260715143713"),
            bus("0560", amount: 180, balance: 2000, time: "20260715140713"),
        ])
        #expect(wallet.events[0].stop.title == "凯旋路电梯")
        #expect(wallet.events[0].labeledArea == nil && wallet.events[1].labeledArea == .urban)
        #expect(wallet.transfer(of: 0)?.origin.stop.title == "560路")
    }

    /// 结构取自 support.domosekai.com/bugs 1092、1094 号：转走余额后仍在乘车，不从卡里扣款
    @Test func 余额转移后继续乘车() throws {
        let exit = journey(kind: "04", code: "0321", balance: 0, time: "20251102101233", city: "6900")
        let records = [
            RawRecord(sfi: 0x1E, hex: exit.prefix(42) + "FFFFFF9C" + exit.dropFirst(50)),
            RawRecord(sfi: 0x1E, hex: journey(kind: "03", code: "0316", balance: 0, time: "20251102094226", city: "6900")),
            RawRecord(sfi: 0x18, hex: "00FA00000000001144" + "06" + "000000000000" + "20251101152844"),
        ]
        func wallet(_ issuer: String) throws -> Wallet {
            let files = ["15": issuer + "FFFFFFFF0201" + "03104920012345678901" + "2024010120341231" + "0000"]
            return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 0, files: files, records: records)])).first)
        }
        let events = try wallet("01656900").events
        #expect(events.last?.stop.kind == "「卡码一体」余额转移")
        // 闸机写的余额 -1.00 是车费
        #expect(events[0].amount == 100 && events[0].balance == nil)
        #expect(try wallet("01656900").otherEnd(of: 0) == events[1])
        #expect(try wallet("01653930").events.last?.stop.kind == "消费")
    }

    /// 上海的交通卡可以透支，负余额就是余额
    @Test func 上海透支() throws {
        let exit = journey(kind: "04", code: "0116", amount: 400, balance: 0, time: "20260311103713", city: "2900")
        let records = [
            RawRecord(sfi: 0x1E, hex: exit.prefix(42) + "FFFFFF38" + exit.dropFirst(50)),
            RawRecord(sfi: 0x1E, hex: journey(kind: "03", code: "0111", balance: 200, time: "20260311100713", city: "2900")),
        ]
        let files = ["15": "01652900FFFFFFFF0201" + "03104920012345678901" + "2024010120341231" + "0000"]
        let wallet = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: -200, files: files, records: records)])).first)
        #expect(wallet.balance == -200)
        #expect(wallet.events.map(\.balance) == [-200, 200])
        #expect(wallet.events.map(\.amount) == [400, 0])
        #expect(wallet.otherEnd(of: 0) == wallet.events[1])
    }

    @Test func 厦门() throws {
        func bus(_ line: String, _ amount: Int, _ time: String, terminal: String = "413101505695") -> String {
            journey(kind: "06", terminal: terminal, subtype: "02", code: line, amount: amount, balance: 920, time: time, city: "3930")
        }
        let wallet = try rides("0165", [
            bus("0029", 0, "20260311131713"),
            bus("0029", 0, "20260311123819"),
            bus("0029", 80, "20260311120217", terminal: "413101505343"),
        ])
        #expect(wallet.transfer(of: 1)?.origin.amount == 80)
        #expect(wallet.transfer(of: 0) == nil)
        // 出站后自动充值，再换公交
        let records = [
            RawRecord(sfi: 0x1E, hex: journey(kind: "06", subtype: "02", code: "0018", amount: 0, balance: 1000, time: "20260311111525", city: "3930")),
            RawRecord(sfi: 0x18, hex: "0002000000000000AB0259000224000020260311110542"),
            RawRecord(sfi: 0x1E, hex: journey(kind: "04", code: "0304", amount: 171, balance: 829, time: "20260311110528", city: "3930")),
        ]
        let toppedUp = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 1000, records: records)])).first)
        #expect(toppedUp.events.map(\.isTopUp) == [false, true, false])
        #expect(toppedUp.transfer(of: 0)?.origin.amount == 171)

        let twice = try rides("0165", [bus("0029", 0, "20260311120513"), bus("0029", 80, "20260311120217")])
        #expect(twice.transfer(of: 0) == nil)
    }
}

@Suite struct 卡片信息 {
    private func info(_ files: [String: String]) throws -> CardInfo {
        let wallet = RawWallet(application: .tUnion, balance: 100, files: files, records: [])
        return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.info)
    }
    private let basic = "0131692000000000" + "0102" + "03104920012345678901" + "2024010120341231" + "0000"

    @Test func 交通联合管理信息() throws {
        let card = try info(["15": basic, "17": "00000156" + "6900" + "6900" + "0001" + "01" + "00"])
        #expect(card.city == "6900")
        #expect(card.kindName == "普通卡" && card.kindCode == "01")
        #expect(card.isInteroperable == true)
        let closed = try info(["15": basic, "17": "00000156" + "6900" + "6900" + "0000" + "03" + "00"])
        #expect(closed.kindName == "老人卡" && closed.kindCode == "03")
        #expect(try info(["15": basic, "17": "00000156" + "6900" + "6900" + "0001" + "0A" + "00"]).kindCode == "0A")
        #expect(closed.isInteroperable == false)
    }

    @Test func 没读到管理信息就不猜() throws {
        let card = try info(["15": basic])
        #expect(card.city == "6920")
        #expect(card.kindName == nil)
        #expect(card.isInteroperable == nil)
    }
}

@Suite struct 读卡识途导入 {
    private func database(_ sql: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        return url
    }

    @Test func 按原文导入() throws {
        let time = "20250806171535"
        let ride = journey(terminal: "413180142827", code: "0631", amount: 630, balance: 990, time: time, city: "6900")
        let paid = fare(amount: 630, kind: "09", terminal: "413180142827", time: time)
        let info = "01656900FFFFFFFF" + "0102" + "03104920012345678901" + "2024010120341231" + "0000"
        let url = try database("""
            CREATE TABLE card_table (cdRawNo, cdLastUpdate, cdTitle, isTU, isCU, cdBalance, cdTURawInfo, cdCURawInfo, isYCT, cdColor);
            CREATE TABLE tran_table (cdRawNo, txDate, txID, txCUResult, txTUResult, txSFI, txCU, txTU18, txComment, txYCT);
            INSERT INTO card_table VALUES ('a', 1770252279325, 'Yiju Changtong Card', 1, 0, 990, '\(info)', '', 0, -3407872),
                ('b', 1, '深圳通', 0, 0, 100, '', '', 0, 0);
            INSERT INTO tran_table VALUES ('a', 1, 1, '\(paid)', '\(ride)', 24, 0, 1, '备注', 0);
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        let export = try TripReaderExport(url: url)
        #expect(export.skipped == 1)
        #expect(export.transactionCount == 1)
        let card = try #require(export.cards.first)
        #expect(card.name == nil)
        #expect(card.color == "CC0000")
        #expect(card.notes[ride.uppercased()] == "备注")
        let wallet = CardDecoder().wallets(card.snapshot)[0]
        #expect(wallet.balance == 990)
        #expect(wallet.events.count == 1)
        #expect(wallet.events[0].stop.station == "重庆东站")
        #expect(wallet.events[0].amount == 630)
    }

    /// 结构取自实卡，卡号、时间与机具号已改
    @Test func 羊城通两个钱包都导入() throws {
        let trip = "03104870300012345678"
        let union = "02205810FFFFFFFF" + "0201" + trip + "2024010120401231" + "0000"
        let lingnan = "FFFFFFFFFFFFFFFF" + "510000" + "0012345678" + "030002FFFFFFFF" + "2024010120331231"
        let unionFare = fare(amount: 400, kind: "09", terminal: "413100000001", time: "20260105080000")
        // 岭南通的时间是月日时分，末字节是进出站
        let exit = "0002000000000001F409" + "010000123456" + "01F4" + "01021230" + "17"
        let entry = "00010000000000000009" + "010000123457" + "0000" + "12312350" + "11"
        func milliseconds(_ time: String) throws -> Int { Int(try #require(ISO8601DateFormatter().date(from: time)).timeIntervalSince1970) * 1000 }
        let url = try database("""
            CREATE TABLE card_table (cdRawNo, cdLastUpdate, cdTitle, isTU, isCU, cdBalance, cdTURawInfo, cdCURawInfo, isYCT);
            CREATE TABLE tran_table (cdRawNo, txDate, txID, txCUResult, txTUResult, txSFI, txCU, txTU18, txComment, txYCT);
            INSERT INTO card_table VALUES ('both', 3, '羊城通', 1, 0, 1000, '\(union)', '\(lingnan)', 1),
                ('noUnionRecords', 2, '我的羊城通', 1, 0, 1000, '\(union)', '\(lingnan)', 1),
                ('empty', 1, '韶州通', 0, 0, 0, '', '\(lingnan)', 1);
            INSERT INTO tran_table VALUES ('both', \(try milliseconds("2026-01-05T08:00:00+08:00")), 3, '\(unionFare)', '', 24, 0, 1, '', 0),
                ('both', \(try milliseconds("2026-01-02T12:30:00+08:00")), 2, '\(exit)', '', 24, 1, 0, '备注', 1),
                ('both', \(try milliseconds("2025-12-31T23:50:00+08:00")), 1, '\(entry)', '', 24, 1, 0, '', 1),
                ('noUnionRecords', \(try milliseconds("2026-01-02T12:30:00+08:00")), 1, '\(exit)', '', 24, 1, 0, '', 1);
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        let export = try TripReaderExport(url: url)
        #expect(export.skipped == 0)
        #expect(export.cards.map(\.name) == [nil, "我的羊城通", "韶州通"])
        #expect(export.cards.map(\.snapshot.identity) == ["tUnion-3104870300012345678", "tUnion-3104870300012345678", "lingnan-0012345678"])

        let both = export.cards[0]
        #expect(both.notes[exit] == "备注")
        let wallets = CardDecoder().wallets(both.snapshot)
        #expect(wallets.map(\.application) == [.tUnion, .lingnan])
        #expect(wallets.map(\.events.count) == [1, 2])
        #expect(wallets[1].number == "0012345678")
        let events = wallets[1].events
        #expect(events.map(\.date) == ["2026-01-02T12:30:00+08:00", "2025-12-31T23:50:00+08:00"].map { ISO8601DateFormatter().date(from: $0) })
        #expect(events.map(\.direction) == [.exit, .entry])
        #expect(events.map(\.amount) == [500, 0])
        #expect(CardDecoder().wallets(export.cards[1].snapshot).map(\.events.count) == [0, 1])
    }

    /// 只有岭南通一个应用的卡：直接读得到，再导入读卡识途的备份时并到一起
    @Test func 单应用岭南通() async throws {
        struct Card: CardChannel {
            let info: String
            let records: [String]
            final class State: @unchecked Sendable { var selected = "" }
            let state = State()
            func transmit(_ command: CardCommand) async throws -> CardResponse {
                if command.ins == 0xA4 {
                    let aid = command.data.hex.uppercased()
                    guard [Application.lingnan.aid, Application.lingnanInfoAID].contains(aid) else { return .init(data: [], status: 0x6A82) }
                    state.selected = aid
                    return .init(data: [], status: 0x9000)
                }
                switch (command.ins, state.selected) {
                case (0xB0, Application.lingnanInfoAID) where command.p1 & 0x1F == 0x15: return .init(data: Bytes(hex: info)!, status: 0x9000)
                case (0x5C, Application.lingnan.aid): return .init(data: [0, 0, 0x03, 0xE8], status: 0x9000)
                case (0xB2, Application.lingnan.aid) where command.p2 >> 3 == 0x18 && Int(command.p1) <= records.count:
                    return .init(data: Bytes(hex: records[Int(command.p1) - 1])!, status: 0x9000)
                default: return .init(data: [], status: 0x6A83)
                }
            }
        }
        let info = "FFFFFFFFFFFFFFFF" + "510000" + "0012345678" + "030002FFFFFFFF" + "2024010120331231"
        let old = "00010000000000000009" + "010000123457" + "0000" + "12312350" + "11"
        let exit = "0002000000000001F409" + "010000123456" + "01F4" + "01021230" + "17"
        func date(_ time: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: time)) }
        // 卡里只剩新的一条，旧的只在备份里
        let read = try await CardReader(channel: Card(info: info, records: [exit])).read(now: try date("2026-01-03T12:00:00+08:00"))
        #expect(read.wallets.map(\.application) == [.lingnan])
        #expect(read.wallets[0].balance == 1000)
        #expect(read.identity == "lingnan-0012345678")

        let url = try database("""
            CREATE TABLE card_table (cdRawNo, cdLastUpdate, cdTitle, isTU, isCU, cdBalance, cdTURawInfo, cdCURawInfo, isYCT);
            CREATE TABLE tran_table (cdRawNo, txDate, txID, txCUResult, txTUResult, txSFI, txCU, txTU18, txComment, txYCT);
            INSERT INTO card_table VALUES ('a', 1, '韶州通', 0, 0, 1000, '', '\(info)', 1);
            INSERT INTO tran_table VALUES ('a', \(Int(try date("2026-01-02T12:30:00+08:00").timeIntervalSince1970) * 1000), 2, '\(exit)', '', 24, 1, 0, '', 1),
                ('a', \(Int(try date("2025-12-31T23:50:00+08:00").timeIntervalSince1970) * 1000), 1, '\(old)', '', 24, 1, 0, '', 1);
            """)
        defer { try? FileManager.default.removeItem(at: url) }
        let card = try #require(try TripReaderExport(url: url).cards.first)
        #expect(card.snapshot.identity == read.identity)
        let wallets = CardDecoder().wallets(read.merging(older: card.snapshot))
        #expect(wallets.map(\.application) == [.lingnan])
        #expect(wallets[0].events.map(\.date) == [try date("2026-01-02T12:30:00+08:00"), try date("2025-12-31T23:50:00+08:00")])
        #expect(wallets[0].events.map(\.direction) == [.exit, .entry])
    }

    @Test func 不是读卡识途的不收() throws {
        let url = try database("CREATE TABLE other (id);")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: TripReaderExport.Failure.self) { try TripReaderExport(url: url) }
    }
}

@Suite struct 充值地点 {
    private func topUp(_ issuer: String, _ terminal: String) throws -> Stop {
        let files = ["15": issuer + "6900FFFFFFFF0201" + "03104920012345678901" + "2024010120341231" + "0000"]
        let record = RawRecord(sfi: 0x18, hex: fare(amount: 3000, kind: "02", terminal: terminal, time: "20260312184543"))
        let wallet = RawWallet(application: .tUnion, balance: 3000, files: files, records: [record])
        let event = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events.first)
        #expect(event.isTopUp)
        return event.stop
    }

    @Test func 宜居畅通卡() throws {
        #expect(try topUp("0165", "400011032001").title == "手机充值")
        let station = try topUp("0165", "000006152004")
        #expect(station == Stop(city: "6900", kind: "充值", line: "6号线", station: "冉家坝"))
        #expect(try topUp("0165", "000001222003").station == "陈家桥")
        #expect(try topUp("0165", "000000001023").title == "Apple 钱包充值")
        #expect(try topUp("0139", "000000001023").title == "充值")
    }

    @Test func 交运通与别的卡() throws {
        #expect(try topUp("0139", "999999999999").title == "手机充值")
        #expect(try topUp("0139", "000006152004").title == "充值")
        #expect(try topUp("0165", "999999999999").title == "充值")
        #expect(try topUp("0365", "400011032001").title == "充值")
    }
}

@Suite struct 只在1A里的车站 {
    private func marks(_ journeys: [String], amounts: (Int, Int) = (0, 300)) throws -> [Bool] {
        let records = [(6, "413199000002", amounts.1, "20260812120109"), (5, "413199000001", amounts.0, "20260812113611")].map {
            RawRecord(sfi: 0x18, hex: fare(sequence: $0.0, amount: $0.2, kind: "09", terminal: $0.1, time: $0.3))
        } + journeys.map { RawRecord(sfi: 0x1E, hex: journey(code: "0316", time: $0, city: "6900")) }
        let wallet = RawWallet(application: .tUnion, balance: 700, records: records)
        return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [wallet])).first?.events).map(\.isStationOverwritten)
    }

    @Test func 七十二小时内提醒() throws {
        // 之后又坐了公交，仍要提醒
        let records = [RawRecord(sfi: 0x18, hex: fare(sequence: 7, amount: 200, kind: "09", terminal: "413199000003", time: "20260812180000")),
                       RawRecord(sfi: 0x1E, hex: journey(code: "0316", time: "20260812180000", city: "6900")),
                       RawRecord(sfi: 0x1E, hex: journey(code: "0316", time: "20260801080000", city: "6900")),
                       RawRecord(sfi: 0x18, hex: fare(sequence: 6, amount: 300, kind: "09", terminal: "413199000002", time: "20260812120109")),
                       RawRecord(sfi: 0x18, hex: fare(sequence: 5, amount: 0, kind: "09", terminal: "413199000001", time: "20260812113611"))]
        let wallet = try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 700, records: records)])).first)
        #expect(wallet.events.first?.isStationOverwritten == false)
        #expect(wallet.overwrittenRide(now: ChinaTime.date("20260815120000")!)?.terminal == "413199000002")
        #expect(wallet.overwrittenRide(now: ChinaTime.date("20260815120200")!) == nil)
    }

    @Test func 闸机没写行程记录() throws {
        #expect(try marks([]) == [true, true])
        #expect(try marks(["20260801080000"]) == [true, true, false])
        // 行程记录都比它新，可能只是被轮换掉了
        #expect(try marks(["20260901080000"]) == [false, false, false])
        // 不像地铁
        #expect(try marks([], amounts: (100, 300)) == [false, false])
    }
}

@Suite struct 北京公交 {
    private func events(_ agency: String, _ stops: [String], kind: String = "03") throws -> [Event] {
        let records = stops.enumerated().map { index, code in
            let hex = journey(kind: kind, subtype: "02", code: code, time: "2026062808430\(index)", city: "1000")
            return RawRecord(sfi: 0x1E, hex: hex.prefix(68) + agency + hex.dropFirst(76))
        }
        return try #require(CardDecoder().wallets(CardSnapshot(readAt: .now, wallets: [RawWallet(application: .tUnion, balance: 100, records: records)])).first?.events)
    }

    /// 线路与站序取自实卡
    @Test func 站序() throws {
        let event = try events("11011000", ["0176000E0001"])[0]
        #expect(event.stop.title == "374路")
        #expect(event.stopNumber == 14)
        #expect(event.isOnBoard && event.direction == .entry)
        #expect(try events("11011000", ["01760014000100"], kind: "04")[0].stopNumber == 20)
        #expect(try events("11011000", ["01760000000100"])[0].stopNumber == nil)
        #expect(try events("00000000", ["0176000E0001"])[0].stopNumber == nil)
        #expect(try events("11011000", ["04430001"])[0].isOnBoard == false) // BRT 在站台刷
    }

    @Test func 机构() throws {
        let database = StationDatabase.shared
        #expect(try events("11011000", ["0176000E0001"])[0].agency.flatMap(database.agencyName) == "北京一卡通")
        #expect(database.agencyName("01011000FFFFFFFF") == "北京一卡通")
        #expect(database.agencyName("12183910FFFFFFFF") == "福州市电子信息集团" && database.agencyName("11283910FFFFFFFF") == "榕城通")
        #expect(database.agencyName("0000000000000000") == nil)
        #expect(database.agencyName("11355850FFFFFFFF") == "珠海通")
        // 不带城市的要整个对上
        #expect(database.agencyName("0003500050000001") == "福州地铁" && database.agencyName("0003500050000002") == nil)
    }
}
