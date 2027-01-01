import Foundation

/// 卡上的一个钱包应用。
public enum Application: String, Codable, CaseIterable, Sendable {
    case tUnion, cityUnion, shenzhen, wuhan, tianfu, lingnan

    public var aid: String {
        switch self {
        case .tUnion: "A000000632010105"
        case .cityUnion: "A00000000386980701"
        case .shenzhen: "5041592E535A54" // PAY.SZT
        case .wuhan: "4150312E5748435443" // AP1.WHCTC
        case .tianfu: "D156000015B9ABB9B2D3A6D3C3" // GBK「公共应用」
        case .lingnan: "5041592E5449434C" // PAY.TICL
        }
    }

    /// 岭南通的卡号与有效期在另一个应用里。
    static let lingnanInfoAID = "5041592E41505059" // PAY.APPY

    public var name: String {
        switch self {
        case .tUnion: "交通联合"
        case .cityUnion: "城市一卡通"
        case .shenzhen, .wuhan, .tianfu, .lingnan: StationDatabase.shared.cardName(key: cardKey) ?? cardKey
        }
    }

    /// 在卡名库里的代号
    private var cardKey: String {
        switch self {
        case .shenzhen: "31048704"
        case .wuhan: "31051400"
        case .tianfu: "31047800"
        case .tUnion, .cityUnion, .lingnan: rawValue
        }
    }

    var infoSFI: UInt8 { self == .wuhan ? 0x05 : 0x15 }

    /// 循环记录文件，新记录在前。
    var recordSFIs: [UInt8] {
        switch self {
        case .tUnion: [0x1E, 0x18]
        case .cityUnion: [0x18, 0x10, 0x06, 0x1A]
        case .tianfu: [0x18, 0x10, 0x09]
        case .shenzhen, .wuhan, .lingnan: [0x18]
        }
    }
}

/// 卡里读出的原始记录。只存原文，站点库更新后可以重新解析。
public struct RawRecord: Codable, Hashable, Sendable {
    public var sfi: UInt8
    public var hex: String
    /// 岭南通记录不写年份，读卡时推断后存下。
    public var year: Int?

    public init(sfi: UInt8, hex: String, year: Int? = nil) {
        self.sfi = sfi
        self.hex = hex
        self.year = year
    }
}

public struct RawWallet: Codable, Hashable, Sendable {
    public var application: Application
    /// 单位为分。
    public var balance: Int?
    /// SFI → 二进制文件原文
    public var files: [String: String]
    public var records: [RawRecord]

    public init(application: Application, balance: Int?, files: [String: String] = [:], records: [RawRecord] = []) {
        self.application = application
        self.balance = balance
        self.files = files
        self.records = records
    }

    func file(_ sfi: UInt8) -> Bytes? { files[Self.key(sfi)].flatMap(Bytes.init(hex:)) }
    func masterFile(_ sfi: UInt8) -> Bytes? { files["MF" + Self.key(sfi)].flatMap(Bytes.init(hex:)) }
    static func key(_ sfi: UInt8) -> String { String(format: "%02X", sfi) }
}

/// 日本 IC、八达通等 FeliCa 卡，由 CoreExtendedNFC 直接给出结果。
public struct FeliCaWallet: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        public var date: Date?
        public var amount: Int?
        public var balance: Int?
        public var isTopUp: Bool
        public var raw: String?

        public init(date: Date?, amount: Int?, balance: Int?, isTopUp: Bool, raw: String?) {
            self.date = date
            self.amount = amount
            self.balance = balance
            self.isTopUp = isTopUp
            self.raw = raw
        }
    }

    public var name: String
    /// 日本卡的品牌，卡名库里的代号。认不出的为空
    public var brand: String?
    public var number: String
    public var balance: Int
    public var currency: String
    public var entries: [Entry]
    /// 日本卡检票机记的最近几次进出站，原文
    public var gates: [String]?

    public init(name: String, brand: String? = nil, number: String, balance: Int, currency: String, entries: [Entry]) {
        self.name = name
        self.brand = brand
        self.number = number
        self.balance = balance
        self.currency = currency
        self.entries = entries
    }
}

public struct CardSnapshot: Codable, Hashable, Sendable {
    public var readAt: Date
    public var wallets: [RawWallet]
    public var feliCa: FeliCaWallet?
    public var uid: String?

    public init(readAt: Date, wallets: [RawWallet], feliCa: FeliCaWallet? = nil, uid: String? = nil) {
        self.uid = uid
        self.readAt = readAt
        self.wallets = wallets
        self.feliCa = feliCa
    }

    /// 同一张卡的稳定标识。优先用卡号；08 开头的四字节 UID 每次随机，不能用。
    public var identity: String? {
        if let feliCa { return "felica-\(feliCa.number)" }
        for wallet in wallets {
            if let number = CardInfo(wallet).number { return "\(wallet.application.rawValue)-\(number)" }
        }
        return fixedUID.map { "uid-\($0)" }
    }

    /// 芯片号。每次随机的不算
    public var fixedUID: String? {
        guard let uid, !uid.isEmpty, uid.count != 8 || !uid.hasPrefix("08") else { return nil }
        return uid.uppercased()
    }

    /// 没读出卡号的旧快照，UID 相同或有一条相同的交易记录就是同一张卡。
    public func isSameCard(as older: CardSnapshot) -> Bool {
        guard !older.wallets.isEmpty, older.wallets.allSatisfy({ CardInfo($0).number == nil }) else { return false }
        if let fixedUID, fixedUID == older.fixedUID { return true }
        return wallets.contains { wallet in
            older.wallets.contains { $0.application == wallet.application && !Set($0.records.map(\.hex)).isDisjoint(with: wallet.records.map(\.hex)) }
        }
    }

    /// 并入更早的快照：余额与卡信息取新的，记录取并集。
    public func merging(older: CardSnapshot) -> CardSnapshot {
        var result = self
        for old in older.wallets {
            guard let index = result.wallets.firstIndex(where: { $0.application == old.application }) else {
                result.wallets.append(old)
                continue
            }
            // 先存下的年份更可靠：那时离交易更近。
            let known = Dictionary(old.records.map { (RawRecord(sfi: $0.sfi, hex: $0.hex), $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<RawRecord>()
            var records: [RawRecord] = []
            for record in result.wallets[index].records + old.records {
                let key = RawRecord(sfi: record.sfi, hex: record.hex)
                if seen.insert(key).inserted { records.append(known[key] ?? record) }
            }
            result.wallets[index].records = records
            result.wallets[index].balance = result.wallets[index].balance ?? old.balance
            // 宜居畅通卡 19 文件只留最近一次乘车的站点，旧的转存为记录
            if old.application == .cityUnion, let ride = old.files["19R2"], ride != result.wallets[index].files["19R2"] {
                let record = RawRecord(sfi: 0x19, hex: ride)
                if !result.wallets[index].records.contains(record) { result.wallets[index].records.append(record) }
            }
            // 交通联合 1A 的第 1 条只留最近一次轨道行程，旧的同样转存
            if old.application == .tUnion, let ride = old.files["1AR"], let latest = result.wallets[index].files["1AR"], ride != latest {
                let record = RawRecord(sfi: 0x1A, hex: ride)
                if !result.wallets[index].records.contains(record) { result.wallets[index].records.append(record) }
            }
            // 19、07 与 1A 第 2 条里的行程同样会被覆盖。对得上交易的才转存
            if old.application == .tUnion {
                let latest = result.wallets[index].files
                let dates = old.records.compactMap(\.date)
                for (key, hex) in old.files.sorted(by: { $0.key < $1.key }) where key.hasPrefix("19R") || key.hasPrefix("07R") || key == "1AR2" {
                    guard latest[key] != nil, !latest.values.contains(hex), let sfi = UInt8(key.prefix(2), radix: 16) else { continue }
                    let record = RawRecord(sfi: sfi, hex: hex)
                    if !result.wallets[index].records.contains(record), dates.contains(where: record.mentions) { result.wallets[index].records.append(record) }
                }
            }
            result.wallets[index].files.merge(old.files) { new, _ in new }
        }
        if let old = older.feliCa {
            if var new = result.feliCa {
                var seen = Set<FeliCaWallet.Entry>()
                // 以前读的没存原文，同一条换成有原文的
                func bare(_ entry: FeliCaWallet.Entry) -> FeliCaWallet.Entry { .init(date: entry.date, amount: nil, balance: entry.balance, isTopUp: entry.isTopUp, raw: nil) }
                var replaced = new.entries.filter { $0.raw != nil }.map(bare)
                let rest = old.entries.filter { entry in
                    guard entry.raw == nil, let index = replaced.firstIndex(of: bare(entry)) else { return true }
                    replaced.remove(at: index)
                    return false
                }
                new.entries = (new.entries + rest).filter { seen.insert($0).inserted }
                let gates = new.gates ?? []
                new.gates = gates + (old.gates ?? []).filter { !gates.contains($0) }
                new.brand = new.brand ?? old.brand
                result.feliCa = new
            } else {
                result.feliCa = old
            }
        }
        return result
    }
}

/// 卡号与有效期。
public struct CardInfo: Hashable, Sendable {
    public var number: String?
    public var issued: Date?
    public var expires: Date?
    /// 卡面信息能认出是哪种卡时，在卡名库里的代号
    var cardKey: String?
    static let changtong = "chongqing-changtong"
    /// 交通联合发卡机构代码的前四位
    var issuer: String?
    /// 发卡机构代码的前八位，后面只是填充
    public var issuerCode: String?
    /// 发卡城市代码
    public var city: String?
    /// 卡种代码，1 为普通卡
    public var kind: Int?
    public var isInteroperable: Bool?
    /// 交通联合 15 文件里的启用标识，原文。各值的含义没有可靠的出处，手头在用的卡都是 02
    public var activationFlag: String?

    /// 卡种代码的写法，如 01
    public var kindCode: String? { kind.map { String(format: "%02X", $0) } }
    /// 不认得的为空
    public var kindName: String? { kind.flatMap(Self.kindName) }
    public static func kindName(_ kind: Int) -> String? { [1: "普通卡", 2: "学生卡", 3: "老人卡", 4: "测试卡", 5: "军人卡"][kind] }

    init(_ wallet: RawWallet) {
        let info = wallet.file(wallet.application.infoSFI)
        func date(_ offset: Int) -> Date? { ChinaTime.date(info?.slice(offset..<offset + 4)) }
        func usable(_ range: Range<Int>, of file: Bytes?) -> Bytes? { file?.slice(range).flatMap { $0.isBlank ? nil : $0 } }

        switch wallet.application {
        case .tUnion:
            // 20 个半字节，首位是填充
            number = usable(10..<20, of: info).map { String($0.hex.dropFirst()) }
            (issued, expires) = (date(20), date(24))
            issuer = usable(0..<2, of: info)?.hex
            issuerCode = usable(0..<4, of: info)?.hex
            activationFlag = info?.slice(8..<9)?.hex
            // 17 文件的字段位置见 TU-Reader（MIT）；没读到时用发卡机构代码的后四位
            let management = wallet.file(0x17)
            city = (usable(6..<8, of: management) ?? usable(2..<4, of: info))?.hex
            isInteroperable = management?.slice(8..<10).map { !$0.allSatisfy { $0 == 0 } }
            kind = management?.slice(10..<11)?.first.map(Int.init)
        case .cityUnion:
            number = usable(12..<20, of: info).map { String($0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) }
            (issued, expires) = (date(20), date(24))
            city = usable(2..<4, of: info)?.hex
            isInteroperable = info?.slice(8..<9)?.first.map { $0 != 0 }
            // 上海：开头写 8698 与城市代码 2000，只有住建部应用的老卡与双标卡都一样
            if info?.slice(0..<4)?.hex == "86982000" { (cardKey, city) = ("shanghai", "2900") }
            // 旧布局：起止日期从第 4 字节起，后面没有卡号。见过重庆与厦门的
            if let start = date(4), let end = date(8), start < end {
                (issued, expires, number, isInteroperable) = (start, end, nil, nil)
                // 宜居畅通卡：城市代码 4000 在第 2 字节
                if info?.slice(2..<4)?.hex == "4000" {
                    (cardKey, city) = (Self.changtong, "6900")
                    // 卡面的 16 位号码在主文件 05，前面是城市代码
                    if let master = wallet.masterFile(0x05), master.slice(10..<12)?.hex == "4000", let digits = usable(12..<20, of: master), digits.isBCD {
                        number = digits.hex
                    }
                }
                // 厦门 e 通卡：0015 不写城市，主文件 05 与重庆同一位置写着 3610，卡面的 16 位号码在第 20 字节起
                if let master = wallet.masterFile(0x05), master.slice(2..<4)?.hex == "3610", master.slice(10..<12)?.hex == "3610" {
                    (cardKey, city) = ("xiamen-etong", "3930")
                    if let digits = usable(20..<28, of: master), digits.isBCD { number = digits.hex }
                }
            }
        case .shenzhen:
            number = usable(16..<20, of: info).map { String(Bytes($0.reversed()).bigEndian) }
            (issued, expires) = (date(20), date(24))
        case .tianfu:
            number = usable(10..<20, of: info).map(\.hex)
            (issued, expires) = (date(20), date(24))
        case .wuhan:
            number = (usable(0..<5, of: wallet.file(0x0A)) ?? usable(0..<5, of: wallet.masterFile(0x0A))).map(\.hex)
            city = "5210"
            let validity = info ?? wallet.masterFile(0x05)
            (issued, expires) = (ChinaTime.date(validity?.slice(20..<24)), ChinaTime.date(validity?.slice(16..<20)))
        case .lingnan:
            number = usable(11..<16, of: info).map(\.hex)
            (issued, expires) = (date(23), date(27))
            // 发卡地代码，位置见 iebb/TransitICReader 的说明，与羊城通、韶州通的实卡一致
            cardKey = info?.slice(49..<50)?.first.map { "lingnan-\($0)" }
        }
    }
}
