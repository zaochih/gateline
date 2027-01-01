import Foundation
import SQLite3

/// 站点库的卡系，与 Data/stations 里的文件名后缀一致。
public enum Scheme: String, Sendable {
    case tUnion = "tu", cityUnion = "cu", lingnan = "yct", macau = "mpass"

    public var name: String {
        switch self {
        case .tUnion: "交通联合"
        case .cityUnion: "城市一卡通"
        case .lingnan: Application.lingnan.name
        case .macau: "澳门通"
        }
    }
}

enum TransitFamily: String, Sendable {
    case bus, rail

    init?(subtype: UInt8) {
        switch subtype {
        case 0x01: self = .rail
        case 0x02, 0x13: self = .bus
        default: return nil
        }
    }

    private static let busKinds: Set = ["公交", "定制公交", "BRT", "有轨电车"]
    private static let railKinds: Set = ["地铁", "城际", "磁浮", "铁路", "BOM"]

    func contains(_ kind: String) -> Bool {
        switch self {
        case .bus: Self.busKinds.contains(kind)
        case .rail: Self.railKinds.contains(kind) || kind.contains("轨")
        }
    }
}

/// 站点库中的一条：读卡终端或线路站点代码 → 站名。
public struct Device: Hashable, Sendable, Identifiable {
    public let id: Int
    public let scheme: Scheme
    public let prefix: String
    public let code: String
    public let city: String
    public let kind: String
    public let line: String
    public let station: String
}

struct City: Hashable, Sendable {
    let code: String
    let name: String
    let deviceCount: Int
}

/// 站点、卡名、线路规则与累计优惠，都在内置的一个 SQLite 里。
public final class StationDatabase: @unchecked Sendable {
    public static let shared = try! StationDatabase(url: Bundle.module.url(forResource: "stations", withExtension: "sqlite")!)

    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var buckets: [String: [Device]] = [:]
    private var prefixes: [String: [String]] = [:]
    private var cityNames: [String: String] = [:]
    private var agencyNames: [String: String] = [:]
    /// chip 或 card 加备案号 → 芯片或制卡机构
    private var manufacturerNames: [String: String] = [:]
    /// 城市代码与城市名 → 原名 → 英文名
    private var englishNames: [String: [String: String]] = [:]
    /// 简体 → 繁体。空的有几种写法，不能自动转
    private var hantCharacters: [Character: String] = [:]
    /// 城市代码与城市名 → 原名 → 繁体，只有带一对多的字的
    private var hantNames: [String: [String: String]] = [:]
    /// 城市代码与城市名 → 线路 → 标志色，如 0xE4002B
    private var lineColors: [String: [String: UInt32]] = [:]
    /// 城市代码与城市名，日本不在内。空的是城市名与卡名自己
    private var chineseCities: Set<String> = []
    let rules: LineRules
    let discounts: [MonthlyDiscount]
    /// 日期加当天序号，yyyyMMddNN，越大越新
    public let version: Int

    init(url: URL) throws {
        var handle: OpaquePointer?
        do {
            // 安装包里的文件不会改动
            guard sqlite3_open_v2(url.absoluteURL.absoluteString + "?immutable=1", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
            func value(_ sql: String) throws -> String {
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW,
                      let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.fileReadCorruptFile) }
                return String(cString: text)
            }
            guard let version = Int(try value("SELECT value FROM meta WHERE key = 'version'")) else { throw CocoaError(.fileReadCorruptFile) }
            self.version = version
            rules = try LineRules(json: Data(value("SELECT json FROM document WHERE name = 'line-rules'").utf8))
            discounts = try MonthlyDiscount.decode(Data(value("SELECT json FROM document WHERE name = 'monthly-discounts'").utf8))
        } catch {
            sqlite3_close(handle)
            throw error
        }
        self.handle = handle
        for row in rows("SELECT code, name FROM city") { cityNames[row[0]] = row[1] }
        chineseCities = Set(cityNames.keys).union(cityNames.values).union([""])
        for row in rows("SELECT code, name FROM agency") { agencyNames[row[0]] = row[1] }
        for row in rows("SELECT kind, code, name FROM manufacturer") { manufacturerNames[row[0] + row[1]] = row[2] }
        for row in rows("SELECT city, name, english FROM english_name") { englishNames[row[0], default: [:]][row[1]] = row[2] }
        for (code, city) in cityNames where englishNames[code] != nil { englishNames[city] = englishNames[code] }
        for row in rows("SELECT simplified, traditional FROM hant_character") { hantCharacters[Character(row[0])] = row[1] }
        for row in rows("SELECT city, name, traditional FROM hant_name") { hantNames[row[0], default: [:]][row[1]] = row[2] }
        for (code, city) in cityNames where hantNames[code] != nil { hantNames[city] = hantNames[code] }
        for row in rows("SELECT city, line, color FROM line_color") { lineColors[row[0], default: [:]][row[1]] = UInt32(row[2], radix: 16) }
        for (code, city) in cityNames where lineColors[code] != nil { lineColors[city] = lineColors[code] }
    }

    deinit { sqlite3_close(handle) }

    // MARK: 查询

    public func cityName(_ code: String) -> String? { cityNames[code] }

    /// 收单机构。`code` 是机构与城市各四位，卡里后面补的 F 可带可不带；个别不带城市，要整个对上，如福州地铁
    public func agencyName(_ code: String) -> String? { agencyNames[code] ?? agencyNames[String(code.prefix(8))] }

    /// 交通联合发卡机构的卡名，如 02205810 是羊城通。与收单机构是两套代码：发卡 0135 的，收单多写成 1135
    public func issuerName(_ code: String) -> String? { rows("SELECT name FROM issuer WHERE code = ?1", [String(code.prefix(8))]).first?[0] }

    /// 省级代码，如 5800 是广东
    public func provinceName(_ code: String) -> (simplified: String, traditional: String, english: String)? {
        rows("SELECT name, traditional, english FROM province WHERE code = ?1", [code]).first.map { ($0[0], $0[1], $0[2]) }
    }

    /// 芯片与制卡机构的名称。`field` 是 `ChipInfo` 拆出来的
    public func manufacturerName(_ field: RecordField) -> String? {
        manufacturerNames[(field.name == "芯片提供机构" ? "chip" : "card") + field.hex.uppercased()]
    }

    /// 卡号开头的发卡行识别码对应的卡名，取最长匹配。
    public func cardName(number: String) -> String? {
        rows("SELECT name FROM card_name WHERE substr(?1, 1, length(iin)) = iin ORDER BY length(iin) DESC LIMIT 1", [number])
            .first?[0]
    }

    /// 不靠卡号认的卡名。`key` 是发卡行识别码，或 card-names-other.csv 里的代号
    func cardName(key: String) -> String? {
        rows("SELECT name FROM card_name WHERE iin = ?1", [key]).first?[0]
    }

    /// 代号对应的发卡城市，没有登记的为空
    func cardCity(key: String) -> String? {
        rows("SELECT city FROM card_name WHERE iin = ?1 AND city IS NOT NULL", [key]).first?[0]
    }

    /// 车站或线路的英文名，没有的返回 nil。`city` 是城市代码或城市名；查城市名与卡名时留空
    public func englishName(_ name: String, city: String?) -> String? {
        if let city, let found = englishNames[city]?[name] { return found }
        // 各城市的「1号线」「898路」写法一致，不必逐个列
        if let match = name.wholeMatch(of: /([0-9A-Z]+)号?线/) { return "Line \(match.1)" }
        if let match = name.wholeMatch(of: /快速公交([0-9]+)线/) { return "BRT Line \(match.1)" }
        if let match = name.wholeMatch(of: /(夜?)([0-9A-Z]+)路/) { return "\(match.1.isEmpty ? "" : "Night ")Bus \(match.2)" }
        return nil
    }

    /// 车站或线路的繁体写法，逐字转换，不换成当地说法。日文，以及带一对多的字又没考证过的，返回 nil
    public func traditionalName(_ name: String, city: String?) -> String? {
        guard let city, chineseCities.contains(city), !hantCharacters.isEmpty else { return nil }
        if let found = hantNames[city]?[name] { return found }
        var result = ""
        for character in name {
            let converted = hantCharacters[character] ?? String(character)
            guard !converted.isEmpty else { return nil }
            result += converted
        }
        return result
    }

    /// 线路的标志色，没有登记的返回 nil。`city` 是城市代码或城市名
    public func lineColor(_ line: String, city: String?) -> UInt32? { city.flatMap { lineColors[$0]?[line] } }

    public struct JapanName: Sendable { public var english, simplified, traditional: String? }

    /// 日本车站、线路或公司的译名，没有的那一种为 nil。
    /// 同名的车站读法可能不同，如「日本橋」，`context` 用来区分：车站给所在线路，线路给车站；分不清的没有英文名，中文用通用的那一种
    public func japanName(_ name: String, context: String?) -> JapanName? {
        let found = rows("SELECT context, english, simplified, traditional FROM japan_name WHERE name = ?1", [name])
        guard let common = found.first(where: { $0[0].isEmpty }) else { return nil }
        let exact = found.first { !$0[0].isEmpty && $0[0] == context }
        func text(_ value: String) -> String? { value.isEmpty ? nil : value }
        return JapanName(english: text((exact ?? common)[1]), simplified: text(exact?[2] ?? "") ?? text(common[2]), traditional: text(exact?[3] ?? "") ?? text(common[3]))
    }

    struct JapanStation { var kind, line, station, operatorName: String }

    /// `code` 是地区、线区、站序各两位十六进制
    func japanStation(_ code: String) -> JapanStation? {
        rows("SELECT kind, line, station, operator FROM japan_station WHERE code = ?1", [code]).first
            .map { JapanStation(kind: $0[0], line: $0[1], station: $0[2], operatorName: $0[3]) }
    }

    func japanBus(_ code: String) -> String? { rows("SELECT operator FROM japan_bus WHERE code = ?1", [code]).first?[0] }

    /// yyyy-MM-dd
    public var date: String {
        let digits = String(version)
        return [digits.prefix(4), digits.dropFirst(4).prefix(2), digits.dropFirst(6).prefix(2)].joined(separator: "-")
    }
    public var upstreamRevision: String { rows("SELECT value FROM meta WHERE key = 'upstream'").first?[0] ?? "" }
    public var deviceCount: Int { Int(rows("SELECT count(*) FROM device").first?[0] ?? "") ?? 0 }

    func cities() -> [City] {
        rows("""
            SELECT city.code, city.name, count(*) FROM device JOIN city ON city.code = device.city
            GROUP BY city.code ORDER BY count(*) DESC, city.code
            """).map { City(code: $0[0], name: $0[1], deviceCount: Int($0[2]) ?? 0) }
    }

    func devices(inCity city: String) -> [Device] {
        devices("WHERE city = ?1 ORDER BY scheme DESC, code", [city])
    }

    // MARK: 匹配用

    /// 某前缀下的全部条目。去掉同码不同类型、无法判断的。
    func bucket(_ scheme: Scheme, prefix: String, family: TransitFamily? = nil) -> [Device] {
        let key = "\(scheme.rawValue)/\(prefix)/\(family?.rawValue ?? "")"
        if let cached = lock.withLock({ buckets[key] }) { return cached }
        let all = devices("WHERE scheme = ?1 AND prefix = ?2", [scheme.rawValue, prefix])
        let result = Self.unambiguous(all.filter { family?.contains($0.kind) ?? true })
        lock.withLock { buckets[key] = result }
        return result
    }

    static func unambiguous(_ devices: [Device]) -> [Device] {
        let kinds = Dictionary(grouping: devices, by: \.code).mapValues { Set($0.map(\.kind)).count }
        return devices.filter { kinds[$0.code] == 1 }
    }

    /// 含该城市交通联合条目的前缀；城市与前缀不总是一致。
    func prefixes(ofCity city: String) -> [String] {
        if let cached = lock.withLock({ prefixes[city] }) { return cached }
        let found = rows("SELECT DISTINCT prefix FROM device WHERE scheme = 'tu' AND city = ?1 ORDER BY prefix", [city]).map { $0[0] }
        let result = [city] + found.filter { $0 != city }
        lock.withLock { prefixes[city] = result }
        return result
    }

    /// 完整 12 位终端号，全库唯一才算命中。
    func terminal(_ code: String, scheme: Scheme) -> Device? {
        guard code.count == 12 else { return nil }
        let found = devices("WHERE scheme = ?1 AND code = ?2 LIMIT 2", [scheme.rawValue, code])
        return found.count == 1 ? found[0] : nil
    }

    // MARK: SQLite

    private func devices(_ clause: String, _ values: [String]) -> [Device] {
        rows("SELECT id, scheme, prefix, code, city, kind, line, station FROM device \(clause)", values).compactMap { row in
            guard let id = Int(row[0]), let scheme = Scheme(rawValue: row[1]) else { return nil }
            return Device(id: id, scheme: scheme, prefix: row[2], code: row[3], city: row[4], kind: row[5], line: row[6], station: row[7])
        }
    }

    private func rows(_ sql: String, _ values: [String] = []) -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            assertionFailure(String(cString: sqlite3_errmsg(handle)))
            return []
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() { sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) }
        var result: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            })
        }
        return result
    }
}
