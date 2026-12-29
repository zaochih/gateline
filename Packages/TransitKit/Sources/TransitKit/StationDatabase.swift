import Foundation
import os
import SQLite3

/// 站点库的卡系，与 Data/stations 里的文件名后缀一致。
public enum Scheme: String, Sendable {
    case tUnion = "tu", cityUnion = "cu", lingnan = "yct", macau = "mpass"

    public var name: String {
        switch self {
        case .tUnion: "交通联合"
        case .cityUnion: "城市一卡通"
        case .lingnan: "岭南通"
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

    func contains(_ kind: String) -> Bool {
        switch self {
        case .bus: ["公交", "定制公交", "BRT", "有轨电车"].contains(kind)
        case .rail: ["地铁", "城际", "磁浮", "铁路", "BOM"].contains(kind) || kind.contains("轨")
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

/// 站点、卡名、线路规则与累计优惠，都在一个 SQLite 里，换就一起换。
public final class StationDatabase: @unchecked Sendable {
    /// 正在用的一份：起初是内置的，下载了更新的就换掉。
    public static var shared: StationDatabase { current.withLock { $0 } }
    static let bundled = try! StationDatabase(url: Bundle.module.url(forResource: "stations", withExtension: "sqlite")!)
    private static let current = OSAllocatedUnfairLock(initialState: bundled)
    static func use(_ database: StationDatabase) { current.withLock { $0 = database } }

    /// 表结构或规则写法不兼容时才加一，同时换发布路径。
    static let format = 1

    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var buckets: [String: [Device]] = [:]
    private var prefixes: [String: [String]] = [:]
    private var cityNames: [String: String] = [:]
    let rules: LineRules
    let discounts: [MonthlyDiscount]
    /// 日期加当天序号，yyyyMMddNN，越大越新
    public let version: Int

    init(url: URL) throws {
        var handle: OpaquePointer?
        do {
            // 文件只会整个换掉，不会改动。不声明 immutable 的话，运行中文件被移走后查询会失败
            guard sqlite3_open_v2(url.absoluteURL.absoluteString + "?immutable=1", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
            func value(_ sql: String) throws -> String {
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW,
                      let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.fileReadCorruptFile) }
                return String(cString: text)
            }
            guard try value("SELECT value FROM meta WHERE key = 'format'") == String(Self.format),
                  let version = Int(try value("SELECT value FROM meta WHERE key = 'version'")) else { throw CocoaError(.fileReadCorruptFile) }
            self.version = version
            // 缺表的不能用
            for table in ["city", "card_name", "device"] { _ = try value("SELECT 1 FROM \(table) LIMIT 1") }
            rules = try LineRules(json: Data(value("SELECT json FROM document WHERE name = 'line-rules'").utf8))
            discounts = try MonthlyDiscount.decode(Data(value("SELECT json FROM document WHERE name = 'monthly-discounts'").utf8))
        } catch {
            sqlite3_close(handle)
            throw error
        }
        self.handle = handle
        for row in rows("SELECT code, name FROM city") { cityNames[row[0]] = row[1] }
    }

    deinit { sqlite3_close(handle) }

    // MARK: 查询

    public func cityName(_ code: String) -> String? { cityNames[code] }

    /// 卡号开头的发卡行识别码对应的卡名，取最长匹配。
    public func cardName(number: String) -> String? {
        rows("SELECT name FROM card_name WHERE substr(?1, 1, length(iin)) = iin ORDER BY length(iin) DESC LIMIT 1", [number])
            .first?[0]
    }

    /// yyyy-MM-dd
    public var date: String { DataManifest.date(version) }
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
