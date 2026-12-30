import Foundation

// 匹配次序参考 HaoTian22/TU-Reader（MIT），见 THIRD_PARTY.md。

/// 把卡里的代码对到站点库。
struct StationMatcher: Sendable {
    let database: StationDatabase

    struct Match {
        let device: Device
        let length: Int
        let aligned: Bool
        let index: Int
        let nonZero: Int

        func isBetter(than other: Match) -> Bool {
            if length != other.length { return length > other.length }
            if aligned != other.aligned { return aligned }
            if index != other.index { return index < other.index }
            return nonZero > other.nonZero
        }
    }

    /// 交通联合 1E 行程记录。`code` 为第 10–16 字节，`terminal` 为第 3–8 字节。
    func journey(_ plan: LineRules.Plan, records: LineRules.Records, terminal: String, code: String, family: TransitFamily?) -> Device? {
        var best: Match?
        for target in plan.targets {
            if let limit = target.fallbackBelow, let best, best.length >= limit { continue }
            guard let match = search(target, records: records, terminal: terminal, code: code,
                                     family: target.family.flatMap(TransitFamily.init(rawValue:)) ?? family) else { continue }
            if target.fallbackBelow != nil || best.map(match.isBetter) ?? true { best = match }
        }
        return best?.device
    }

    private func search(_ target: LineRules.Target, records: LineRules.Records, terminal: String, code: String,
                        family: TransitFamily?) -> Match? {
        let prefixes = target.city.map(database.prefixes(ofCity:)) ?? [target.code]
        var best: Match?
        for prefix in prefixes {
            var pool = database.bucket(.tUnion, prefix: prefix, family: target.types == nil ? family : nil)
            if prefix == "5180" { pool += database.bucket(.cityUnion, prefix: prefix, family: family) } // 深圳两套卡共用终端号
            if let city = target.city { pool = pool.filter { $0.city == city } }
            if let types = target.types { pool = pool.filter { types.contains($0.kind) } }

            let match: Match?
            switch target.mode ?? .overlap {
            case .key:
                let parts = (target.key ?? []).map { $0.count == 2 ? records.slice(records.journey, $0[0]..<$0[1]) : nil }
                let key = parts.contains(nil) ? "" : parts.compactMap(\.self).joined()
                let hits = pool.filter { $0.code == key }
                match = hits.count == 1 ? Self.exact(hits[0]) : nil
            case .stationPrefix:
                let head = code.prefix(8)
                match = pool.filter { head.hasPrefix($0.code) }.max { $0.code.count < $1.code.count }.map(Self.exact)
            case .overlap:
                match = overlap(prefix: prefix, pool: pool, terminal: terminal, code: code, family: family)
            }
            if let match, best.map(match.isBetter) ?? true { best = match }
        }
        return best
    }

    private static func exact(_ device: Device) -> Match {
        Match(device: device, length: device.code.count, aligned: true, index: 0, nonZero: device.code.filter { $0 != "0" }.count)
    }

    private func overlap(prefix: String, pool: [Device], terminal: String, code: String, family: TransitFamily?) -> Match? {
        if prefix == "5180" {
            let byCode = family == .bus ? longest(pool, in: code, byteAligned: true) : nil
            let byTerminal = longest(pool, in: terminal, byteAligned: false)
            guard let byCode, let byTerminal else { return byCode ?? byTerminal }
            return byTerminal.isBetter(than: byCode) ? byTerminal : byCode
        }
        return longest(pool, in: code, byteAligned: true)
            ?? longest(pool.filter { $0.code.count >= 8 }, in: terminal, byteAligned: false)
    }

    /// 各地线路与站点的位宽不同，所以不拆字段，找记录里出现的最长代码。
    /// `byteAligned` 时代码末尾须落在字节边界；轨道代码只在前 4 字节里找，公交代码前面只能是 0，
    /// 否则会把陌生线路后半截误认成别的线路。
    private func longest(_ pool: [Device], in body: String, byteAligned: Bool) -> Match? {
        let text = Array(body.utf8)
        var best: Match?
        for device in pool {
            // 一个城市有几千条，先看长度，免得逐条拆开
            let length = device.code.utf8.count
            guard length <= text.count, length >= best?.length ?? 1 else { continue }
            let pattern = Array(device.code.utf8)
            let isRail = TransitFamily.rail.contains(device.kind)
            let limit = byteAligned && isRail ? min(8, text.count) : text.count
            guard pattern.count <= limit else { continue }
            // 对齐的从后往前找，末尾每次退一个字节；不对齐的从前往后
            let last = limit - pattern.count
            var start = byteAligned ? last - limit % 2 : 0
            var index: Int?
            while index == nil, start >= 0, start <= last {
                if text[start] == pattern[0], text[start..<start + pattern.count].elementsEqual(pattern) { index = start }
                start += byteAligned ? -2 : 1
            }
            guard let index, !byteAligned || isRail || text[..<index].allSatisfy({ $0 == 0x30 }) else { continue }
            let match = Match(device: device, length: pattern.count, aligned: byteAligned || index.isMultiple(of: 2),
                              index: index, nonZero: pattern.filter { $0 != 0x30 }.count)
            if best.map(match.isBetter) ?? true { best = match }
        }
        return best
    }

    /// 18 等交易记录里的 12 位终端号。
    func terminal(_ terminal: String, application: Application) -> Device? {
        let scheme: Scheme = switch application {
        case .tUnion: .tUnion
        case .lingnan: .lingnan
        case .cityUnion, .shenzhen, .wuhan, .tianfu: .cityUnion
        }
        if let exact = database.terminal(terminal, scheme: scheme) { return exact }
        let prefix = application == .shenzhen ? "5180" : String(terminal.prefix(4))
        let body = String(terminal.dropFirst(4))
        if let match = embedded(scheme, prefix: prefix, body: body) { return match }
        if application == .tUnion, !terminal.hasPrefix("4131") { return embedded(.cityUnion, prefix: prefix, body: body) }
        // 双钱包卡会把交通联合的交易也写进城市一卡通钱包；4131 是交通联合的终端号段。
        if application == .cityUnion, terminal.hasPrefix("4131") { return database.terminal(terminal, scheme: .tUnion) }
        return nil
    }

    private func embedded(_ scheme: Scheme, prefix: String, body: String) -> Device? {
        longest(database.bucket(scheme, prefix: prefix), in: body, byteAligned: false)?.device
    }
}
