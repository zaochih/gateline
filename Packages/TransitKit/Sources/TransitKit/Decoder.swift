import Foundation

/// `cancelledEntry`：进站后没乘车，在同一站取消。`businessCheck`：进站后在站内核销商务车厢，之后照常出站。
/// `monthlyReset`：广州每月第一次进站前，闸机先把累计优惠清零，不是出站
public enum Direction: Sendable { case entry, exit, cancelledEntry, businessCheck, monthlyReset }

public struct Stop: Hashable, Sendable {
    public var city: String?
    public var kind: String
    public var line: String
    public var station: String

    /// 站名，没有就用线路或类型。
    public var title: String { !station.isEmpty ? station : !line.isEmpty ? lineName : kind }

    /// 公交库里只记数字，显示时补「路」。
    public var lineName: String {
        TransitFamily.bus.contains(kind) && !line.isEmpty && line.allSatisfy(\.isNumber) ? line + "路" : line
    }

    /// 站点库里归在公交，其实是电梯、扶梯或索道
    public var facility: String? { ["电梯", "扶梯", "索道"].first(where: line.hasSuffix) }
}

/// 一笔交易，或一次进出站。
public struct Event: Hashable, Sendable {
    public var date: Date
    /// 扣款为正，单位为分。
    public var amount: Int
    public var balance: Int?
    /// 从「卡码一体」账户扣款，卡内余额不变
    public var isAccountPaid = false
    /// 新卡发行的那一笔，不是真的充值
    public var isIssue: Bool { stop.kind == Self.issueKind }
    static let issueKind = "新卡发行"
    public var isTopUp: Bool
    public var direction: Direction?
    public var stop: Stop
    /// 站点库是否认得
    public var isKnown: Bool
    public var terminal: String
    /// 补数据用：卡系与站点库里的「前缀,代码」
    public var lookup: Lookup?
    public var raw: [RawRecord]
    /// 别的文件里也记着这笔的，如 1A、19、07。进站与出站常在同一条里，备注按 `raw` 认记录，所以不能混进去。
    public var related: [RawRecord] = []
    /// 按哪套卡扣的款。充值不分。
    public var channel: Application?
    /// 车站只写在 1A 里，下次乘轨道就被覆盖，要在那之前读卡
    public var isStationOverwritten = false
    /// 日本的卡一趟只记一条，`stop` 是出站，这里是进站
    public var origin: Stop?
    /// 日本的铁路与巴士公司
    public var operatorName: String?
    /// 日本的卡只有购物写了时刻，别的只有日期
    public var hasTime = true
    /// 日本的卡不写金额，有时推不出
    public var isAmountKnown = true

    public struct Lookup: Hashable, Sendable {
        public var scheme: Scheme
        public var prefix: String
        public var code: String
    }

    /// 站点库 CSV 的一行，线路与站名留空待填。
    public var dataRow: String? {
        lookup.map { [$0.prefix, $0.code, stop.kind == "公共交通" ? "" : stop.kind, isKnown ? stop.line : "", isKnown ? stop.station : ""].joined(separator: ",") }
    }
}

public struct Wallet: Hashable, Sendable {
    public var application: Application?
    public var name: String
    public var number: String?
    public var issued: Date?
    public var expires: Date?
    public var info: CardInfo?
    public var balance: Int?
    public var currency: String
    /// 从新到旧
    public var events: [Event]
    public var statistic: MonthlyStatistic?
}

public struct CardDecoder: Sendable {
    let database: StationDatabase
    let matcher: StationMatcher

    public init(database: StationDatabase = .shared) {
        self.database = database
        matcher = StationMatcher(database: database)
    }

    public func wallets(_ snapshot: CardSnapshot) -> [Wallet] {
        var result = snapshot.wallets.map { raw in
            var info = CardInfo(raw)
            if info.city == nil { info.city = info.cardKey.flatMap(database.cardCity(key:)) }
            let name = raw.application == .tUnion ? info.number.flatMap(database.cardName(number:)) : info.cardKey.flatMap(database.cardName(key:))
            return Wallet(application: raw.application, name: name ?? raw.application.name, number: info.number, issued: info.issued,
                          expires: info.expires, info: info, balance: raw.balance, currency: "CNY", events: Self.addingBalances(events(raw), raw),
                          statistic: MonthlyStatistic(raw))
        }
        Self.sharingJourneys(&result)
        for index in result.indices {
            guard let own = result[index].application else { continue }
            let siblings = snapshot.wallets.filter { $0.application != own && $0.application != .tUnion }
            for event in result[index].events.indices where !result[index].events[event].isTopUp {
                result[index].events[event].channel = Self.channel(result[index].events[event], in: own, siblings: siblings)
            }
        }
        if let feliCa = snapshot.feliCa {
            let events = Self.japanEvents(feliCa.entries, database)
            let key = feliCa.brand ?? (feliCa.currency == "HKD" ? "octopus" : nil)
            result.append(Wallet(application: nil, name: key.flatMap(database.cardName(key:)) ?? feliCa.name, number: feliCa.number, issued: nil, expires: nil,
                                 balance: feliCa.balance, currency: feliCa.currency, events: events))
        }
        return result
    }

    /// 双钱包卡的同一笔在两个钱包里各有一条一模一样的交易记录，行程记录却只在交通联合里。
    /// 按交易记录对上，把线路、车站与进出站补给另一个钱包。
    private static func sharingJourneys(_ wallets: inout [Wallet]) {
        guard let source = wallets.first(where: { $0.application == .tUnion }) else { return }
        let rides = Dictionary(source.events.filter { !$0.isTopUp }.flatMap { event in
            event.raw.filter { $0.sfi == 0x18 }.map { ($0.hex, event) }
        }, uniquingKeysWith: { first, _ in first })
        for wallet in wallets.indices where wallets[wallet].application != .tUnion {
            for index in wallets[wallet].events.indices {
                let event = wallets[wallet].events[index]
                guard let ride = event.raw.lazy.compactMap({ $0.sfi == 0x18 ? rides[$0.hex] : nil }).first,
                      ride.raw.contains(where: { $0.sfi == 0x1E }) || (ride.isKnown && !event.isKnown) || (ride.direction != nil && event.direction == nil) else { continue }
                var shared = ride
                shared.balance = event.balance ?? ride.balance
                wallets[wallet].events[index] = shared
            }
        }
    }

    /// 双钱包卡共用余额，同一笔在两个钱包里各记一遍，所以不能只看记在哪。
    /// 有交通联合行程记录或终端号是 4131 的按交通联合扣，其余两边都有的按本地卡扣。
    private static func channel(_ event: Event, in own: Application, siblings: [RawWallet]) -> Application {
        if event.raw.contains(where: { $0.sfi == 0x1E }) || (own == .cityUnion && event.terminal.hasPrefix("4131")) { return .tUnion }
        guard own == .tUnion, !event.terminal.hasPrefix("4131") else { return own }
        return siblings.first { sibling in sibling.records.contains { record in event.raw.contains { $0.hex == record.hex } } }?.application ?? own
    }

    func events(_ wallet: RawWallet) -> [Event] {
        let events: [Event]
        switch wallet.application {
        case .tUnion: events = Self.markingTransfer(Self.restoringDiscounts(Self.readingAccountFares(Self.markingRailPairs(addingRailStops(Self.deductingBeijingFares(tUnion(wallet.records)), wallet)), wallet)), wallet)
        case .lingnan: events = Self.markingMonthlyResets(wallet.records.compactMap(lingnan))
        default:
            let fares = wallet.records.filter { $0.sfi != 0x19 }.compactMap { fare($0, application: wallet.application) }
            events = wallet.application == .cityUnion ? Self.markingTransfer(Self.markingRailPairs(addingChongqingStations(fares, wallet), guessesKind: false), wallet) : fares
        }
        // 稳定排序：同一秒的保持卡内次序
        return Self.markingOverwritten(Self.addingRelated(markingTopUps(events, wallet), wallet), wallet).enumerated().sorted { ($1.element.date, $0.offset) < ($0.element.date, $1.offset) }.map(\.element)
    }

    /// 每座城市写在哪个文件不一样，所以不挑文件，记着同一时间的都算。
    private static func addingRelated(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        let files = wallet.files.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.compactMap { key, hex in
            key.contains("!") ? nil : UInt8(key.prefix(2), radix: 16).map { RawRecord(sfi: $0, hex: hex) }
        }
        var seen = Set<RawRecord>()
        let records = (files + wallet.records.map { RawRecord(sfi: $0.sfi, hex: $0.hex) })
            .filter { !wallet.application.recordSFIs.contains($0.sfi) && seen.insert($0).inserted }
            .compactMap { record in Bytes(hex: record.hex).map { (record: record, bytes: $0) } }
        guard !records.isEmpty else { return events }
        return events.map { event in
            var event = event
            let moment = RawRecord.Moment(event.date)
            event.related = records.filter { RawRecord.mentions(moment, in: $0.bytes, sfi: $0.record.sfi) }.map(\.record)
            return event
        }
    }

    /// 重庆的卡按终端号区分在哪里充值，均依实卡，见 https://github.com/zaochih/gateline/issues/4
    /// - 畅通卡：400011032001 是手机 App；车站客服中心是线路与车站编号前补 0，如 0000 0615 2004 为 6 号线冉家坝。
    ///   畅通卡不在外地充值，所以可以直接按重庆的车站编号查。在 Apple 钱包里给手机交通卡充值是 000000001023，前后两次都是它；App 里用 Apple Pay 付款的不算。
    /// - 交运通：999999999999 是手机 App。
    private func markingTopUps(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        let info = CardInfo(wallet)
        let isChangtong = info.cardKey == CardInfo.changtong || (info.issuer == "0165" && info.city == "6900")
        guard isChangtong || (info.issuer == "0139" && info.city == "6900") else { return events }
        let app = isChangtong ? "400011032001" : "999999999999"
        return events.map { event in
            guard event.isTopUp else { return event }
            var event = event
            if event.terminal == app {
                event.stop.kind = "手机充值"
            } else if isChangtong, event.terminal == "000000001023" {
                event.stop.kind = "Apple 钱包充值"
            } else if isChangtong, event.terminal.hasPrefix("0000") {
                let code = event.terminal.dropFirst(4).prefix(4)
                if let device = database.bucket(.tUnion, prefix: "6900", family: .rail).first(where: { $0.code == code && !$0.station.isEmpty }) {
                    event.stop = Stop(city: device.city, kind: event.stop.kind, line: device.line, station: device.station)
                }
            }
            return event
        }
    }

    /// 标出车站只写在 1A 里、下次乘轨道就被覆盖的，如福州与武汉。不按卡种判断：交通联合的卡哪里都能刷，只看这一笔有没有行程记录。
    /// 有更早的行程记录，才说明这笔不是被轮换掉，而是闸机没写。
    private static func markingOverwritten(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        guard wallet.application == .tUnion else { return events }
        let journeys = wallet.records.filter { $0.sfi == 0x1E }.compactMap(\.date)
        let oldest = journeys.min()
        return events.map { event in
            var event = event
            event.isStationOverwritten = !event.isTopUp && TransitFamily.rail.contains(event.stop.kind)
                && !event.raw.contains { $0.sfi == 0x1E } && oldest.map { $0 < event.date } ?? true
                && (event.stop.station.isEmpty || event.related.contains { $0.sfi == 0x1A && $0.hex.hasPrefix("2701") })
            return event
        }
    }

    /// 交易记录不含余额的卡，从当前余额往回推，交易序号一断就停。
    /// 宜居畅通卡与武汉通余额不足时不能出站，推出负数说明缺了记录，也停；别的卡没查到依据，照常往回推。
    /// 透支限额也判断不了：规范里它是发卡方给的最大额度，但上海有的记录在这里写交易后的余额。
    static func addingBalances(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        if wallet.application == .tUnion { return fillingBalances(events, wallet) }
        guard var balance = wallet.balance, ![.tUnion, .lingnan].contains(wallet.application) else { return events }
        let canOverdraw = wallet.application != .wuhan && CardInfo(wallet).cardKey != CardInfo.changtong
        var events = events
        var chain = SequenceChain()
        for index in events.indices {
            let event = events[index]
            guard event.sequence != nil, chain.accepts(event), canOverdraw || balance >= 0 else { break }
            events[index].balance = balance
            balance += event.isTopUp ? -event.amount : event.amount
        }
        return events
    }

    /// 交通联合的余额只在行程记录里，充值与没写行程的乘车没有。夹在两个已知余额之间、逐笔加减正好对上的才补，
    /// 对不上的留空，除非看得出缺的是更早的记录。最新一段用卡里的余额收尾。
    private static func fillingBalances(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        var events = events
        // 下一笔（更新的那笔）之前的余额
        var newer = wallet.balance
        var index = 0
        while index < events.count {
            if let balance = events[index].balance {
                newer = balance + (events[index].isTopUp ? -events[index].amount : events[index].amount)
                index += 1
                continue
            }
            let end = events[index...].firstIndex { $0.balance != nil } ?? events.count
            if var balance = newer {
                var balances: [Int] = []
                var (own, linked) = (SequenceChain(), SequenceChain())
                // 接着更新的那笔往回数，序号连着的有几笔。断开处缺的是更早的记录，不碍事
                var linkedCount: Int?
                if index > 0, !linked.accepts(events[index - 1]) || events[index - 1].sequence == nil { linkedCount = 0 }
                var isWhole = true
                for event in events[index..<end] {
                    if !own.accepts(event) || event.isAccountPaid { isWhole = false }
                    if !linked.accepts(event) || event.sequence == nil || event.isAccountPaid { linkedCount = linkedCount ?? balances.count }
                    balances.append(balance)
                    balance += event.isTopUp ? -event.amount : event.amount
                }
                // 对得上更早的余额，或者一直推到第一次充值之前正好是零
                let isSettled = end < events.count ? balance == events[end].balance : balance == 0 && events[index..<end].contains(where: \.isTopUp)
                if isWhole, isSettled {
                    for (offset, value) in balances.enumerated() { events[index + offset].balance = value }
                } else if let linkedCount {
                    for offset in 0..<linkedCount { events[index + offset].balance = balances[offset] }
                } else if index == 0, end < events.count, events[0].sequence != nil {
                    // 交易记录由卡自己写，最新一笔之后就是现在的余额
                    events[0].balance = balances[0]
                }
            }
            newer = nil
            index = end
        }
        return events
    }

    // MARK: 交通联合

    private func tUnion(_ records: [RawRecord]) -> [Event] {
        // 同一笔交易写两处：18 有准确金额，1E 有站点与余额。按时间对上。
        var fares: [(record: RawRecord, bytes: Bytes, time: String)] = records.filter { $0.sfi == 0x18 }.compactMap { record in
            guard let bytes = Bytes(hex: record.hex), let time = bytes.slice(16..<23) else { return nil }
            return (record, bytes, time.hex)
        }
        var events: [Event] = []
        for record in records where record.sfi == 0x1E {
            guard let bytes = Bytes(hex: record.hex), bytes.count >= 34 else { continue }
            let time = Self.journeyTime(bytes)
            let terminal = Bytes(bytes[3..<9]).hex
            let paired = fares.firstIndex { $0.time == time && Bytes($0.bytes[10..<16]).hex == terminal }
                ?? fares.firstIndex { $0.time == time }
            let fare = paired.map { fares.remove(at: $0) }
            if let event = journey(record, bytes, time: time, terminal: terminal, fare: fare.map { ($0.record, $0.bytes) }) {
                events.append(event)
            }
        }
        // 行程记录已被轮换掉的交易
        let stops = Dictionary(events.filter(\.isKnown).map { ($0.terminal, $0.stop) }, uniquingKeysWith: { first, _ in first })
        for item in fares {
            guard var event = fare(item.record, application: .tUnion) else { continue }
            if !event.isTopUp, !event.isKnown, let stop = stops[event.terminal] {
                event.stop = stop
                event.isKnown = true
            }
            events.append(event)
        }
        return events
    }

    private func journey(_ record: RawRecord, _ bytes: Bytes, time: String, terminal: String, fare: (record: RawRecord, bytes: Bytes)?) -> Event? {
        guard let date = ChinaTime.date(time) else { return nil }
        let records = LineRules.Records(journey: bytes.hex, fare: fare?.bytes.hex)
        let code = Bytes(bytes[10..<17]).hex
        let city = Bytes(bytes[32..<34]).hex
        let plan = database.rules.plan(records)
        let clockFault = Self.hasHefeiClockFault(bytes)
        let family = clockFault ? .rail : plan?.family ?? TransitFamily(subtype: bytes[9])
        let device = plan.flatMap { matcher.journey($0, records: records, terminal: terminal, code: code, family: family) }

        // 库里没有时，轨道须线路与站点都非零才算轨道
        let looksRail = family == .rail && code.prefix(4).contains { $0 != "0" } && code.dropFirst(4).prefix(4).contains { $0 != "0" }
        var stop = Stop(city: device?.city ?? plan?.city ?? city, kind: device?.kind ?? (looksRail ? "地铁" : "公交"),
                        line: device?.line ?? "", station: device?.station ?? "")
        var known = !stop.line.isEmpty || !stop.station.isEmpty
        let operatorOnly = device.map { $0.prefix == "5180" && $0.code.count <= 2 && $0.station.isEmpty } ?? false
        if stop.station.isEmpty, stop.line.isEmpty || operatorOnly, TransitFamily.bus.contains(stop.kind),
           let plan, let line = database.rules.line(plan, records) {
            stop.line = line
            known = true
        }

        let kind = bytes[0]
        let amount = fare.flatMap { $0.bytes.slice(5..<9)?.bigEndian } ?? Self.journeyAmount(bytes)
        let direction: Direction? = switch kind {
        case 0x01, 0x03: .entry
        case 0x02, 0x04: .exit
        case 0x06 where stop.kind == "地铁": .entry
        // 08 只有两处实卡：上海进站后在同一站取消，岗厦北核销商务车厢。扣了款的与别的城市没见过，不认
        case 0x08 where city == "2900" && TransitFamily.rail.contains(stop.kind) && amount == 0: .cancelledEntry
        case 0x08 where city == "5840" && TransitFamily.rail.contains(stop.kind) && amount == 0: .businessCheck
        default: nil
        }
        return Event(date: date, amount: amount, balance: Self.journeyBalance(bytes, amount: Self.journeyAmount(bytes)), isTopUp: fare?.bytes[9] == 0x02,
                     direction: direction, stop: stop, isKnown: known, terminal: terminal,
                     lookup: .init(scheme: .tUnion, prefix: city, code: TransitFamily.rail.contains(stop.kind) ? String(code.prefix(8)) : code),
                     raw: [record] + (fare.map { [$0.record] } ?? []))
    }

    /// 个别公交机具把金额按小端写入，超出一千元时反过来读。
    static func journeyAmount(_ bytes: Bytes) -> Int {
        let raw = Bytes(bytes[17..<21])
        let value = raw.bigEndian
        let swapped = Bytes(raw.reversed()).bigEndian
        return value > 100_000 && swapped <= 100_000 ? swapped : value
    }

    /// 福州公交（收单机构 1218）的机具写的是扣款前的余额，且首字节被「负的扣款额」的末字节盖掉，
    /// 例如扣 1.00 时为 9C0003E8，扣 2.00 时为 380003E8，都是扣款前 10.00 元。
    static func journeyBalance(_ bytes: Bytes, amount: Int) -> Int? {
        let raw = Bytes(bytes[21..<25])
        if amount > 0, bytes.slice(34..<38)?.hex == "12183910", Int(raw[0]) == -amount & 0xFF {
            return Bytes(raw.dropFirst()).bigEndian - amount
        }
        return CardReader.balance(raw)
    }

    /// 北京地铁（收单机构 01011000）的闸机出站时写的也是扣款前的余额，同城公交是扣款后的。
    /// 从进站推算已经扣过的，照原样。
    static func deductingBeijingFares(_ events: [Event]) -> [Event] {
        var events = events
        // 上一次乘车之后的余额，中间充过值的加上
        var before: Int?
        for index in events.indices.sorted(by: { events[$0].date < events[$1].date }) {
            let event = events[index]
            if event.isTopUp {
                before = before.map { $0 + event.amount }
                continue
            }
            if event.direction == .exit, event.amount > 0, let balance = event.balance, balance != before.map({ $0 - event.amount }),
               event.raw.contains(where: { $0.sfi == 0x1E && Bytes(hex: $0.hex)?.slice(32..<38)?.hex == "100001011000" }) {
                events[index].balance = balance - event.amount
            }
            before = events[index].balance
        }
        return events
    }

    /// 合肥地铁部分闸机把 2000 年起的秒数当 Unix 时间写卡，年份显示为 19xx。
    static func hasHefeiClockFault(_ bytes: Bytes) -> Bool { bytes[25] == 0x19 && bytes[32] == 0x36 && bytes[33] == 0x10 }

    static func journeyTime(_ bytes: Bytes) -> String {
        let raw = Bytes(bytes[25..<32]).hex
        guard hasHefeiClockFault(bytes), let date = ChinaTime.date(raw) else { return raw }
        let parts = ChinaTime.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date.addingTimeInterval(946_656_000))
        return String(format: "%04d%02d%02d%02d%02d%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
    }

    // MARK: 23 字节交易记录

    private func fare(_ record: RawRecord, application: Application) -> Event? {
        guard let bytes = Bytes(hex: record.hex), bytes.count >= 23, let date = ChinaTime.date(bytes.slice(16..<23)) else { return nil }
        let amount = Bytes(bytes[(application == .tUnion ? 5 : 6)..<9]).bigEndian
        return transaction(record, bytes, application: application, date: date, amount: amount)
    }

    private func transaction(_ record: RawRecord, _ bytes: Bytes, application: Application, date: Date, amount: Int) -> Event {
        let terminal = Bytes(bytes[10..<16]).hex
        let device = bytes[9] == 0x02 ? nil : matcher.terminal(terminal, application: application)
        let scheme: Scheme = application == .tUnion ? .tUnion : application == .lingnan ? .lingnan : .cityUnion
        let isTopUp = bytes[9] == 0x02
        var stop = isTopUp ? Stop(kind: "充值", line: "", station: "")
            : Stop(city: device?.city, kind: device?.kind ?? "公共交通", line: device?.line ?? "", station: device?.station ?? "")
        // 柜面、充值机上的扣款没有终端号，不是乘车
        let isCounter = !isTopUp && terminal.allSatisfy { $0 == "0" }
        if isCounter { stop.kind = "消费" }
        let industry = isTopUp ? nil : Self.industry(application, terminal: terminal, amount: amount)
        if device == nil, let industry {
            stop.kind = industry.kind
            stop.city = application == .wuhan ? "5210" : "6900"
        }
        return Event(date: date, amount: amount, balance: nil, isTopUp: isTopUp, direction: industry?.direction, stop: stop,
                     isKnown: isTopUp || isCounter || device != nil, terminal: terminal,
                     lookup: isTopUp || isCounter ? nil : application == .shenzhen
                         ? .init(scheme: scheme, prefix: "5180", code: String(terminal.dropFirst(4)))
                         : .init(scheme: scheme, prefix: String(terminal.prefix(4)), code: String(terminal.dropFirst(4))),
                     raw: [record])
    }

    /// 站点库没有的本地终端号，按号段区分行业。地铁进站记零元，出站扣款。均依实卡推得：
    /// - 武汉通 1027 后一字节：01 公交（单笔八折），02 地铁（零元与九折扣款成对）。
    /// - 宜居畅通卡 4000 后：0003、80 地铁（零元与扣款成对），0002 公交（扣款前没有进站，其后零元是换乘）。
    static func industry(_ application: Application, terminal: String, amount: Int) -> (kind: String, direction: Direction?)? {
        let rail = ("地铁", amount == 0 ? Direction.entry : .exit)
        switch application {
        case .wuhan where terminal.hasPrefix("102701"): return ("公交", nil)
        case .wuhan where terminal.hasPrefix("102702"): return rail
        case .cityUnion where terminal.hasPrefix("40000002"): return ("公交", nil)
        case .cityUnion where terminal.hasPrefix("40000003") || terminal.hasPrefix("400080"): return rail
        default: return nil
        }
    }

    /// 宜居畅通卡的交易记录只有终端号，站点只写在 19 文件的第 02 条，且每次乘坐地铁都会覆盖。
    /// 终端号固定在一座车站，所以认出一次，同一终端的其他记录也能用。依实卡推得的位置：
    /// 4–5 进站的线路与站点（代码同交通联合），8–13 进站时间；14–15 与 18–23 是出站的。时间为 BCD，年份两位。
    private func addingChongqingStations(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        let sources = wallet.records.filter { $0.sfi == 0x19 }.map(\.hex) + wallet.files.filter { $0.key.hasPrefix("19R") }.map(\.value)
        var stations: [String: Device] = [:]
        for hex in sources where hex.uppercased().hasPrefix("022E") {
            guard let bytes = Bytes(hex: hex), bytes.count >= 24 else { continue }
            for (station, time) in [(4, 8), (14, 18)] {
                let code = Bytes(bytes[station..<station + 2]).hex
                // 时间与交易记录一秒不差才算数
                guard let date = ChinaTime.date("20" + Bytes(bytes[time..<time + 6]).hex),
                      let event = events.first(where: { $0.date == date && $0.terminal.hasPrefix("4000") }) else { continue }
                stations[event.terminal] = database.bucket(.tUnion, prefix: "6900").first { $0.code == code }
            }
        }
        return events.map { event in
            var event = event
            guard !event.isKnown, let device = stations[event.terminal] else { return event }
            event.stop = Stop(city: device.city, kind: device.kind, line: device.line, station: device.station)
            event.isKnown = true
            return event
        }
    }

    /// 没有行程记录的地铁，如武汉与福州 1 号线：零元进站，紧接着扣款出站。
    /// 须序号相连、终端号不同、四小时以内；上海的充值也占序号，在站内充过值的跳过去。
    /// `guessesKind` 为否时，只认已知是轨道的，不把没认出的当成地铁。
    /// 有行程记录的不在此列，免费换乘的公交也是零元，但一般都写行程记录。
    private static func markingRailPairs(_ events: [Event], guessesKind: Bool = true) -> [Event] {
        let candidates = events.indices.filter { index in
            let event = events[index]
            return !event.isTopUp && !event.raw.contains { $0.sfi == 0x1E }
                && ((guessesKind && event.stop.kind == "公共交通") || TransitFamily.rail.contains(event.stop.kind))
        }
        let bySequence = Dictionary(candidates.compactMap { index in events[index].sequence.map { ($0, index) } }, uniquingKeysWith: { first, _ in first })
        let topUps = Dictionary(events.filter(\.isTopUp).compactMap { event in event.sequence.map { ($0, event.date) } }, uniquingKeysWith: { first, _ in first })
        var events = events
        for (sequence, entry) in bySequence where events[entry].amount == 0 {
            var next = sequence + 1
            while bySequence[next] == nil, let date = topUps[next], date >= events[entry].date { next += 1 }
            guard let exit = bySequence[next], (sequence + 1..<next).allSatisfy({ topUps[$0]! <= events[exit].date }), events[exit].amount > 0, events[entry].terminal != events[exit].terminal,
                  (0...14400).contains(events[exit].date.timeIntervalSince(events[entry].date)) else { continue }
            for (index, direction) in [(entry, Direction.entry), (exit, .exit)] {
                if events[index].stop.kind == "公共交通" { events[index].stop.kind = "地铁" }
                events[index].direction = events[index].direction ?? direction
            }
        }
        return events
    }

    /// 有些闸机不写行程记录，城市与站点只在 1A 文件的第 1 条，且每次乘轨道都会覆盖。
    /// 布局同《公共交通 IC 卡技术规范 第 1 部分》征求意见稿的地铁应用信息记录，只少了卡号那 11 字节：
    /// 15、17 进出站城市，35、43 站点，51、59 终端编号，67、74 时间，85、86 线路。站点怎么编号由各地自定，库里对不上的只认城市。
    private func addingRailStops(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        let sources = wallet.records.filter { $0.sfi == 0x1A }.map(\.hex) + [wallet.files["1AR"]].compactMap(\.self)
        var stops: [String: Stop] = [:]
        var directions: [Date: (terminal: String, direction: Direction)] = [:]
        var lookups: [Date: Event.Lookup] = [:]
        for hex in sources {
            guard let bytes = Bytes(hex: hex), bytes.count >= 81, bytes[0] == 0x27, bytes[1] == 0x01 else { continue }
            for (city, station, gate, time, line, direction) in [(15, 35, 51, 67, 85, Direction.entry), (17, 43, 59, 74, 86, .exit)] {
                let code = Bytes(bytes[city..<city + 2]).hex
                // 时间与交易记录一秒不差才算数
                guard let date = ChinaTime.date(bytes.slice(time..<time + 7)),
                      let event = events.first(where: { $0.date == date && !$0.isTopUp }) else { continue }
                guard database.cityName(code) != nil else { continue }
                let field = Bytes(bytes[station..<station + 8]).hex
                if field.contains(where: { $0 != "0" }) { lookups[date] = .init(scheme: .tUnion, prefix: code, code: field) }
                let device = railStation(field, gate: Bytes(bytes[gate..<gate + 8]), line: bytes.count >= 99 ? bytes[line] : 0, city: code)
                let stop = Stop(city: code, kind: device?.kind ?? "地铁", line: device?.line ?? "", station: device?.station ?? "")
                // 同一终端认出过站名的，不被只有城市的盖掉
                if stops[event.terminal].map({ $0.city != code || $0.station.isEmpty }) ?? true { stops[event.terminal] = stop }
                directions[date] = (event.terminal, direction)
            }
        }
        guard !directions.isEmpty else { return events }
        return events.map { event in
            var event = event
            // 行程记录更可靠，认出了就不动
            let hasJourney = event.raw.contains { $0.sfi == 0x1E }
            guard !event.isTopUp, !(hasJourney && event.isKnown), let stop = stops[event.terminal],
                  !hasJourney || stop.city == event.stop.city else { return event }
            // 终端号固定在一座车站，所以认出一次，同一终端的其他记录也能用
            let hasStation = !stop.line.isEmpty || !stop.station.isEmpty
            if hasStation || event.stop.city != stop.city {
                event.stop = stop
                event.isKnown = hasStation
                if !hasStation, let lookup = lookups[event.date] { event.lookup = lookup }
            }
            if let known = directions[event.date], known.terminal == event.terminal { event.direction = known.direction }
            return event
        }
    }

    /// 站点字段是 8 字节 BCD，代码有靠左写的（重庆 0306…），也有靠右补零的（福州 …1531）。
    private func railStation(_ field: String, gate: Bytes, line: UInt8, city: String) -> Device? {
        let pool = database.bucket(.tUnion, prefix: city, family: .rail)
        // 福州的站点字段不一定带线路，终端编号的后四字节才齐全：线路、站点、两字节不明。
        // 第三字节见过进站 04、出站 05 与 06，所以不拿它判断，只核对站点与站点字段的末字节一致
        if city == "3910", gate[5] != 0, field.hasSuffix(Bytes(gate[5..<6]).hex) {
            let key = Bytes(gate[4..<6]).hex
            return pool.first { $0.code == key } ?? pool.first { $0.code == key.prefix(2) }
        }
        // 终端编号对不上时，用另写的线路配站点字段的末字节
        if city == "3910", line != 0, field.hasPrefix("000000000000"), let device = pool.first(where: { $0.code == Bytes([line]).hex + field.suffix(2) }) { return device }
        let stations = pool.filter { !$0.station.isEmpty && $0.code.count != 12 && $0.code.contains { $0 != "0" } }
        let matches = stations.filter { field.hasPrefix($0.code) || field == String(repeating: "0", count: 16 - $0.code.count) + $0.code }
        guard let length = matches.map(\.code.count).max() else { return nil }
        let longest = matches.filter { $0.code.count == length }
        return Set(longest.map { [$0.line, $0.station] }).count == 1 ? longest[0] : nil
    }

    /// 「卡码一体」乘车不从卡里扣款，闸机却照样拿零减去车费当余额写进行程记录，所以负余额就是车费。
    /// 见 https://support.domosekai.com/bugs/view.php?id=1094
    private static func readingAccountFares(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        guard wallet.balance == 0, CardInfo(wallet).city == "6900" else { return events }
        return events.map { event in
            guard event.stop.city == "6900", event.amount == 0, let balance = event.balance, balance < 0 else { return event }
            var event = event
            (event.amount, event.balance, event.isAccountPaid) = (-balance, nil, true)
            return event
        }
    }

    /// 重庆区县公交（收单机构 1139）的机具拿扣款前的余额减去原价 2.00 写进行程记录，实际只扣折后的 1.80 或 1.50，
    /// 所以有折扣的卡少写了一截，甚至写成负数。两张实卡两百来笔都对得上，最后与卡里的余额分文不差。
    /// 分段计价有两种留给前后的记录去推：959 路上车写 03，先减去最高票价；813 路两次都写 06，后一次金额为零，应是下车。
    private static func restoringDiscounts(_ events: [Event]) -> [Event] {
        let fullFare = 200
        return events.map { event in
            guard let balance = event.balance, !event.isTopUp,
                  let journey = event.raw.lazy.filter({ $0.sfi == 0x1E }).compactMap({ Bytes(hex: $0.hex) }).first,
                  journey.slice(32..<38)?.hex == "690011396900" else { return event }
            var event = event
            if journey[0] == 0x03 || event.amount == 0 {
                event.balance = nil
            } else if event.amount < fullFare {
                event.balance = balance + fullFare - event.amount
            }
            return event
        }
    }

    /// 重庆的卡换「卡码一体」时余额整笔转走：一笔没有终端号的消费，之后余额一直是零，乘车也不再从卡里扣款。
    /// 新旧两种畅通卡写法相同，见 https://support.domosekai.com/bugs/view.php?id=1092
    private static func markingTransfer(_ events: [Event], _ wallet: RawWallet) -> [Event] {
        let info = CardInfo(wallet)
        guard wallet.balance == 0, info.cardKey == CardInfo.changtong || info.city == "6900",
              let last = events.indices.filter({ events[$0].amount > 0 && !events[$0].isAccountPaid }).max(by: { events[$0].date < events[$1].date }),
              events[last].stop.kind == "消费" else { return events }
        var events = events
        events[last].stop = Stop(city: "6900", kind: "「卡码一体」余额转移", line: "", station: "")
        return events
    }

    // MARK: 岭南通

    private func lingnan(_ record: RawRecord) -> Event? {
        guard let bytes = Bytes(hex: record.hex), bytes.count >= 23 else { return nil }
        // 新卡发行：第一笔、充值类、零元，月日前面写着年份。日期与羊城通实卡里交通联合的启用日期一致
        if bytes[9] == 0x02, bytes[0..<2].elementsEqual([0, 1]), bytes[6..<9].allSatisfy({ $0 == 0 }), bytes[16] == 0x20, let date = ChinaTime.date(bytes.slice(16..<23)) {
            var event = transaction(record, bytes, application: .lingnan, date: date, amount: 0)
            event.stop.kind = Event.issueKind
            return event
        }
        guard let year = record.year else { return nil }
        let terminal = Bytes(bytes[10..<16]).hex
        let kind = bytes[9] == 0x02 ? nil : matcher.terminal(terminal, application: .lingnan)?.kind
        let last = bytes[22]
        // 外地机具末字节是秒，本地机具末字节区分进出站。
        let hasSeconds = terminal.dropFirst(4).first != "0" && kind != "地铁" && last != 0x17 && last != 0x31
        let clock = Bytes(bytes[18..<22]).hex + (hasSeconds ? Bytes([last]).hex : "00")
        guard let date = ChinaTime.date(String(format: "%04d", year) + clock) else { return nil }
        var event = transaction(record, bytes, application: .lingnan, date: date, amount: Bytes(bytes[6..<9]).bigEndian)
        guard !hasSeconds, !event.isTopUp else { return event }

        let isBus = kind.map { TransitFamily.bus.contains($0) } ?? false
        switch (bytes[9], last) {
        case (0x09, 0x11) where !isBus: event.direction = .entry
        case (0x09, 0x17) where !isBus, (0x09, 0x31) where !isBus: event.direction = .exit
        case (0x06, 0x17) where kind == nil: event.stop.kind = "便利店"
        // 地铁只在出站时扣费，别的写法扣了钱的也是出站
        default: if event.amount > 0, kind.map({ ["地铁", "城际"].contains($0) }) ?? false { event.direction = .exit }
        }
        if event.direction != nil, kind == nil { event.stop.kind = "地铁" }
        return event
    }

    /// 清零与零元出站写法一样，只能看前后：同一台闸机紧接着就是进站，且当月在这之前没坐过地铁。
    /// 前一笔是进站的，可能真是出站，不算。
    private static func markingMonthlyResets(_ events: [Event]) -> [Event] {
        let taps = events.filter { !$0.isTopUp && TransitFamily.rail.contains($0.stop.kind) }
        return events.map { event in
            guard event.direction == .exit, event.amount == 0, let sequence = event.sequence,
                  taps.contains(where: {
                      $0.direction == .entry && $0.sequence == sequence + 1 && $0.terminal == event.terminal && (0...60).contains($0.date.timeIntervalSince(event.date))
                  }),
                  !taps.contains(where: { other in
                      guard let earlier = other.sequence, earlier < sequence else { return false }
                      return earlier == sequence - 1 && other.direction == .entry
                          || ChinaTime.calendar.isDate(other.date, equalTo: event.date, toGranularity: .month)
                  }) else { return event }
            var event = event
            event.direction = .monthlyReset
            return event
        }
    }
}

extension Wallet {
    /// 72 小时内车站只写在 1A 里的乘车，之后又坐了公交或别处的地铁也算。先取认得出城市的
    public func overwrittenRide(now: Date = .now) -> Event? {
        let rides = events.filter { $0.isStationOverwritten && now.timeIntervalSince($0.date) < 72 * 3600 }
        return rides.first { $0.stop.city != nil } ?? rides.first
    }

    /// 同一趟车的另一头：进站对应的出站，或出站对应的进站。取消进站算作出站，但须与进站同站。
    /// 两条须相邻、同城，中间只可以充过值，或在站内核销过。都有交易序号的，序号相连就是，不看余额；
    /// 没有的，余额须只少了这一趟的车费，且不超过两小时（每趟后自动充满的卡，余额看不出中间漏了记录），否则不猜。
    public func otherEnd(of index: Int) -> Event? {
        guard events.indices.contains(index), let direction = events[index].direction else { return nil }
        // 新的在前。中间可以充过值或核销过，核销是零元，不影响余额
        func isBetween(_ event: Event) -> Bool { event.isTopUp || event.isMidRideCheck }
        let found = direction != .entry ? events[(index + 1)...].firstIndex { !isBetween($0) } : events[..<index].lastIndex { !isBetween($0) }
        guard let other = found else { return nil }
        let topUps = Array(events[(min(index, other) + 1)..<max(index, other)])
        let (entry, exit) = direction != .entry ? (events[other], events[index]) : (events[index], events[other])
        guard entry.direction == .entry, exit.direction == .exit || (exit.direction == .cancelledEntry && exit.stop == entry.stop), entry.stop.isConnected(to: exit.stop),
              exit.isPaid(after: entry, topUps: topUps), (0..<86400).contains(exit.date.timeIntervalSince(entry.date)),
              exit.follows(entry, others: topUps) else { return nil }
        return events[other]
    }
}

extension Stop {
    /// 能不能一头进、另一头出：同城，或广州与佛山，两地的地铁连通
    func isConnected(to other: Stop) -> Bool {
        city == other.city || Set([city, other.city]) == ["5810", "5880"]
    }
}

/// 从新到旧看交易序号断没断。多数卡的消费与充值各数各的，上海的合在一起数。
private struct SequenceChain {
    private var last: [Bool: Int] = [:]
    private var newest: Int?
    private var (isSeparate, isShared) = (true, true)

    mutating func accepts(_ event: Event) -> Bool {
        guard let sequence = event.sequence else {
            isShared = false
            return isSeparate
        }
        if let last = last[event.isTopUp], last != sequence + 1 { isSeparate = false }
        if let newest, newest != sequence + 1 { isShared = false }
        (last[event.isTopUp], newest) = (sequence, sequence)
        return isSeparate || isShared
    }
}

extension Event {
    /// 交易序号：18 交易记录前两字节，或日本交通系 IC 第 12–14 字节
    public var sequence: Int? {
        if let hex = raw.first(where: { $0.sfi == 0x18 })?.hex {
            return Bytes(hex: hex)?.slice(0..<2)?.bigEndian
        }
        if let hex = raw.first(where: { $0.sfi == 0 })?.hex, let bytes = Bytes(hex: hex), bytes.count == 16 {
            return Bytes(bytes[12..<15]).bigEndian
        }
        return nil
    }

    /// 进站到出站，余额只少了车费。两头都有交易序号的不必看，由 `follows` 判断是否相连。
    fileprivate func isPaid(after entry: Event, topUps: [Event]) -> Bool {
        if entry.sequence != nil, sequence != nil { return true }
        if isAccountPaid { return entry.balance == 0 }
        guard let before = entry.balance, let balance else { return false }
        return balance == topUps.reduce(before) { $0 + $1.amount } - amount
    }

    /// 出站紧接着这次进站，中间没有漏掉的刷卡：有交易序号的须相连，没有的不超过两小时。
    /// 上海的充值也占序号，`others` 是可能夹在中间的充值等。
    func follows(_ entry: Event, others: [Event] = []) -> Bool {
        if let from = entry.sequence, let to = sequence {
            let between = others.compactMap { (entry.date...max(entry.date, date)).contains($0.date) ? $0.sequence : nil }
            return to > from && Set(between).isSuperset(of: from + 1..<to)
        }
        return date.timeIntervalSince(entry.date) <= 7200
    }
}

/// 重庆公交按收单机构分两块：1165 重庆通卡收主城，1139 重庆城卡（交运通）收大部分区县，看不出是哪个区县。
/// 见 https://support.domosekai.com/bugs/view.php?id=867
public enum ChongqingArea: Sendable {
    case urban, county

    public var name: String { self == .urban ? "重庆主城" : "重庆区县" }
}

extension Event {
    private var journey: Bytes? { raw.first { $0.sfi == 0x1E }.flatMap { Bytes(hex: $0.hex) } }

    /// 进站后、出站前在站内刷的一次，不扣费，不算进出站：商务核销，或还不知道用途的 08
    public var isMidRideCheck: Bool {
        direction == .businessCheck || direction == nil && amount == 0 && !isTopUp && TransitFamily.rail.contains(stop.kind) && journey?.first == 0x08
    }

    /// 行程记录里的收单机构：四位机构、四位城市
    public var agency: String? { journey?.slice(34..<38)?.hex }

    /// 按收单机构分，换乘优惠要用。显示用 `labeledArea`
    public var chongqingArea: ChongqingArea? {
        guard stop.city == "6900", TransitFamily.bus.contains(stop.kind) else { return nil }
        return switch agency?.prefix(4) {
        case "1165": .urban
        case "1139": .county
        default: nil
        }
    }

    /// 电梯、扶梯与索道虽由主城的机构收单，但不是公交线路，不必分主城与区县
    public var labeledArea: ChongqingArea? { stop.facility == nil ? chongqingArea : nil }

    /// 公交刷的是上车与下车。BRT 与有轨电车在站台刷，仍是进出站
    public var isOnBoard: Bool { ["公交", "定制公交"].contains(stop.kind) }

    /// 北京公交上下车的站序，写在线路号后的两个字节，十六进制。没有站名可查，只知道是第几站
    public var stopNumber: Int? {
        guard isOnBoard, stop.station.isEmpty, agency == "11011000",
              let number = journey?.slice(12..<14)?.bigEndian, number > 0 else { return nil }
        return number
    }
}

/// 一次换乘优惠
public struct Transfer: Hashable, Sendable {
    /// 从哪一次乘车换过来
    public var origin: Event
    /// 减了多少，看不出时为空
    public var discount: Int?
}

extension Wallet {
    /// 换乘优惠。卡里不写优惠原因，按两地公布的规则加上金额与余额推断，拿不准就不算。
    /// - 重庆主城：公交与公交、公交与轨道，一小时内换乘一次，最多减 2 元，轨道不再打九折。
    /// - 厦门：公交、BRT 与地铁，一小时内换乘一次，减 0.8 元。只认得出减到 0 元的公交。
    public func transfer(of index: Int) -> Transfer? {
        guard events.indices.contains(index), !events[index].isTopUp else { return nil }
        let event = events[index]
        if event.direction == .exit { return railTransfer(index) }
        guard event.amount == 0, event.isBus, let previous = ride(before: index), case let origin = events[previous], origin.amount > 0,
              origin.isBus || origin.direction == .exit else { return nil }
        switch event.stop.city {
        case "6900":
            guard event.chongqingArea == .urban, !origin.isBus || origin.chongqingArea == .urban else { return nil }
        case "3930":
            // 同一辆车上五分钟内连刷不算换乘；优惠过的那次不能再当起点
            let isRepeat = origin.terminal == event.terminal && event.date.timeIntervalSince(origin.date) <= 300
            guard !isRepeat, transfer(of: previous) == nil else { return nil }
        default: return nil
        }
        return Transfer(origin: origin)
    }

    /// 重庆：先坐公交再坐轨道。畅通卡平时按原价九折，换乘时是原价减去优惠，成了整元。
    private func railTransfer(_ index: Int) -> Transfer? {
        let exit = events[index]
        guard exit.stop.city == "6900", info?.issuer == "0165", info?.kind ?? 1 == 1,
              exit.amount.isMultiple(of: 100), exit.amount < 900, // 9.00 也可能是十元打九折
              otherEnd(of: index) != nil, let origin = ride(before: index + 1).map({ events[$0] }),
              origin.isBus, origin.chongqingArea == .urban, origin.amount > 0 else { return nil }
        return Transfer(origin: origin, discount: min(200, origin.amount * 10 / 9))
    }

    /// 紧挨着的上一次乘车，须在一小时内、同城，且余额对得上。中间可以充过值。
    private func ride(before index: Int) -> Int? {
        guard events.indices.contains(index), let previous = events.indices.dropFirst(index + 1).first(where: { !events[$0].isTopUp }) else { return nil }
        let (event, origin) = (events[index], events[previous])
        let toppedUp = events[(index + 1)..<previous].reduce(0) { $0 + $1.amount }
        guard origin.stop.city == event.stop.city, let before = origin.balance, let after = event.balance,
              before + toppedUp - event.amount == after, (0...3600).contains(event.date.timeIntervalSince(origin.date)) else { return nil }
        return previous
    }
}

private extension Event {
    /// 上车刷一次的公交，不含 BRT
    var isBus: Bool { direction == nil && isOnBoard }
}
