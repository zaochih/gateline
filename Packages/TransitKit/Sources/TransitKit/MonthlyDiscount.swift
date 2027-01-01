import Foundation

/// 一个城市的自然月累计优惠。规则在 Data/monthly-discounts.json，来源也在那里，不编进 App。
public struct MonthlyDiscount: Decodable, Hashable, Sendable {
    /// 当月累计达到 `from`（分）之后按 `percent` 折算
    public struct Tier: Decodable, Hashable, Sendable {
        public var from: Int
        public var percent: Int
    }

    /// 在别的城市计入累计的乘车
    public struct Partner: Decodable, Hashable, Sendable {
        public var city: String
        public var kinds: [String]
    }

    public var id: String
    /// 本地卡才享受，也只累计在本地的乘车，另有写明的除外
    public var city: String
    /// 同享优惠的外地卡，发卡城市
    public var cardCities: [String]?
    public var partners: [Partner]?
    public var name: String
    /// 计入累计的类型，同站点库
    public var kinds: [String]
    /// 不计入的线路
    public var excludes: [String]?
    /// 从 0 起，按金额升序
    public var tiers: [Tier]
    /// yyyy-MM-dd，首尾都含
    public var starts: String
    public var ends: String?
    public var checked: String

    public static var all: [MonthlyDiscount] { StationDatabase.shared.discounts }

    static func decode(_ json: Data) throws -> [MonthlyDiscount] {
        struct File: Decodable { var discounts: [MonthlyDiscount] }
        return try JSONDecoder().decode(File.self, from: json).discounts
    }

    func counts(_ event: Event) -> Bool {
        guard !event.isTopUp else { return false }
        if event.stop.city == city { return kinds.contains(event.stop.kind) && !(excludes ?? []).contains(event.stop.line) }
        return (partners ?? []).contains { $0.city == event.stop.city && $0.kinds.contains(event.stop.kind) }
    }

    func covers(cardFrom home: String?) -> Bool { home.map { $0 == city || cardCities?.contains($0) == true } ?? false }

    func isEffective(on date: Date) -> Bool {
        let day = ChinaTime.digits(date, days: true)
        return starts.filter(\.isNumber) <= day && ends.map { day <= $0.filter(\.isNumber) } ?? true
    }
}

/// 卡内自己记的当月累计。位置见 TU-Reader（MIT），其中成都的尚无实卡验证，所以月份不合理就不用。
public struct MonthlyStatistic: Hashable, Sendable {
    /// yyyyMM
    var month: String
    /// 单位为分
    var amount: Int

    /// 要多读的记录：存放的键、SFI、记录号
    static func files(_ wallet: RawWallet) -> [(key: String, sfi: UInt8, number: UInt8)] {
        switch (wallet.application, CardInfo(wallet).city) {
        case (.tUnion, "5810"): [("19R", 0x19, 1)]
        case (.tUnion, "3310"): (1...4).map { ($0 == 1 ? "19R" : "19R\($0)", 0x19, $0) }
        case (.cityUnion, "3310"): (1...4).map { ($0 == 1 ? "17R" : "17R\($0)", 0x17, $0) }
        case (.tianfu, _): [("1AR2", 0x1A, 2)]
        default: []
        }
    }

    init?(_ wallet: RawWallet) {
        func file(_ key: String) -> Bytes? { wallet.files[key].flatMap(Bytes.init(hex:)) }
        switch (wallet.application, CardInfo(wallet).city) {
        case (.tUnion, "5810"): self.init(file("19R"), month: 3, amount: 12..<14)
        case (.lingnan, _): self.init(file("08R"), month: 3, amount: 12..<14)
        case (.tianfu, _): self.init(file("1AR2"), month: 46, amount: 39..<42)
        case (.tUnion, "3310"), (.cityUnion, "3310"):
            let latest = Self.files(wallet).compactMap { file($0.key) }.flatMap(Self.hangzhou).max { $0.day < $1.day }
            guard let latest else { return nil }
            self.init(month: String(latest.day.prefix(6)), amount: latest.amount)
        default: return nil
        }
    }

    private init(month: String, amount: Int) { (self.month, self.amount) = (month, amount) }

    /// 年月各一字节 BCD
    private init?(_ record: Bytes?, month: Int, amount: Range<Int>) {
        guard let record, let date = record.slice(month..<month + 2), date.isBCD, let number = Int(Bytes([date[1]]).hex), (1...12).contains(number),
              date[0] != 0, let total = record.slice(amount) else { return nil }
        self.init(month: "20" + date.hex, amount: total.bigEndian)
    }

    /// 变长记录里以 FA 开头的条目：序号、日期四字节、三字节未明、累计金额两字节
    private static func hangzhou(_ record: Bytes) -> [(day: String, amount: Int)] {
        record.indices.compactMap { index in
            guard record[index] == 0xFA, let day = record.slice(index + 2..<index + 6), ChinaTime.date(day) != nil,
                  let amount = record.slice(index + 9..<index + 11) else { return nil }
            return (day.hex, amount.bigEndian)
        }
    }
}

/// 一张卡某个月在一个城市的累计。
public struct MonthlyTotal: Hashable, Sendable {
    public var discount: MonthlyDiscount
    /// 单位为分
    public var amount: Int
    /// 记录不全时，累计只会比 amount 多
    public var isComplete: Bool

    /// 下一次乘车适用的档
    public var tier: MonthlyDiscount.Tier { discount.tiers.last { $0.from <= amount } ?? discount.tiers[0] }
    public var next: MonthlyDiscount.Tier? { discount.tiers.first { $0.from > amount } }
}

extension Wallet {
    /// 发卡城市
    public var homeCity: String? {
        switch application {
        case .shenzhen: "5840"
        case .tianfu: "6510"
        case .lingnan: info?.city ?? "5810"
        default: info?.city
        }
    }

    /// `date` 所在月份的累计。只算本地与同享优惠的普通卡，学生卡、老人卡另有折扣。
    public func monthlyTotal(on date: Date = Date(), discounts: [MonthlyDiscount] = MonthlyDiscount.all) -> MonthlyTotal? {
        guard info?.kind ?? 1 == 1, let discount = discounts.first(where: { $0.covers(cardFrom: homeCity) && $0.isEffective(on: date) }) else { return nil }
        let month = ChinaTime.digits(date, days: false)
        if let statistic, statistic.month == month {
            return statistic.amount > 0 ? MonthlyTotal(discount: discount, amount: statistic.amount, isComplete: true) : nil
        }
        // 逐条换成年月再比很慢，直接比起止时刻
        guard let span = ChinaTime.calendar.dateInterval(of: .month, for: date) else { return nil }
        let rides = events.filter { $0.date >= span.start && $0.date < span.end && discount.counts($0) }
        let amount = rides.reduce(0) { $0 + $1.amount }
        guard amount > 0 else { return nil }
        // 规则月中生效的，之前的乘车算不算看不出来
        let isWhole = discount.starts.filter(\.isNumber) <= month + "01"
        return MonthlyTotal(discount: discount, amount: amount, isComplete: isWhole && !rides.contains(where: \.isAccountPaid) && hasEveryRecord(since: span.start))
    }

    /// 从现在的余额往回逐笔对账，一直对到上个月，中间没有缺。
    private func hasEveryRecord(since start: Date) -> Bool {
        guard var balance else { return false }
        for event in events {
            if let known = event.balance, known != balance { return false }
            if event.date < start { return event.balance != nil }
            balance += event.isTopUp ? -event.amount : event.amount
        }
        return false
    }
}

extension ChinaTime {
    /// yyyyMMdd 或 yyyyMM
    static func digits(_ date: Date, days: Bool) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let month = String(format: "%04d%02d", parts.year!, parts.month!)
        return days ? month + String(format: "%02d", parts.day!) : month
    }
}
