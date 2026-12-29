import Foundation

// 规则格式与求值步骤来自 HaoTian22/TU-Reader（MIT）的 line_rules.json，见 THIRD_PARTY.md。

/// 站点库装不下的城市级规律：写错的城市码该查哪里、公交线路号怎么算。
struct LineRules: Sendable {
    static let empty = LineRules(rules: [], skipped: [])
    let rules: [Rule]
    /// 无法识别而跳过的规则
    let skipped: [String]

    struct Target: Decodable, Sendable {
        enum Mode: String, Decodable { case overlap, stationPrefix, key }
        var prefix: String?
        var city: String?
        var family: String?
        var mode: Mode?
        var key: [[Int]]?
        var types: [String]?
        var fallbackBelow: Int?

        var code: String { prefix ?? city ?? "" }
    }

    struct Condition: Decodable, Sendable {
        var target: OneOrMany?
        var rec: String?
        var bytes: [Int]?
        var nibbles: [Int]?
        var eq: String?
        var `in`: [String]?
        var regex: String?
        var range: [Int]?
        var radix: Int?
        var mod: Int?
        var not: Bool?

        func holds(_ records: Records) -> Bool {
            test(records) != (not ?? false)
        }

        private func test(_ records: Records) -> Bool {
            let bounds = bytes.map { $0.map { $0 * 2 } } ?? nibbles ?? []
            guard bounds.count == 2, let text = records.slice(rec == "18" ? records.fare : records.journey, bounds[0]..<bounds[1])
            else { return false }
            if let mod, let eq { return Int(text, radix: radix ?? 10).map { String($0 % mod) == eq } ?? false }
            if let eq { return text == eq }
            if let options = self.in { return options.contains(text) }
            if let regex { return text.range(of: regex, options: .regularExpression) != nil }
            if let range, range.count == 2, let value = Int(text, radix: radix ?? 10) { return (range[0]...range[1]).contains(value) }
            return false
        }
    }

    enum OneOrMany: Decodable, Sendable {
        case values([String])
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            self = .values(try (try? container.decode([String].self)) ?? [container.decode(String.self)])
        }
        func contains(_ value: String) -> Bool {
            guard case let .values(values) = self else { return false }
            return values.contains(value)
        }
    }

    enum Line: Decodable, Sendable {
        case fixed(String)
        case number(Number)

        struct Number: Decodable, Sendable {
            var nibbles: [Int]
            var radix: Int?
            var ops: [Operation]?
            var min: Int?
            var max: Int?
            var prefix: String?
            var append: String?
        }

        struct Operation: Decodable, Sendable {
            enum Name: String, Decodable { case mod, div, add, sub, mul }
            let name: Name
            let value: Int
            init(from decoder: any Decoder) throws {
                var container = try decoder.unkeyedContainer()
                name = try container.decode(Name.self)
                value = try container.decode(Int.self)
                if name == .mod || name == .div, value == 0 {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "除以零")
                }
            }
        }

        init(from decoder: any Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                self = .fixed(text)
            } else {
                self = .number(try Number(from: decoder))
            }
        }

        func text(_ records: Records) -> String? {
            switch self {
            case let .fixed(text): return text
            case let .number(spec):
                guard spec.nibbles.count == 2, let digits = records.slice(records.journey, spec.nibbles[0]..<spec.nibbles[1]),
                      var value = Int(digits, radix: spec.radix ?? 10) else { return nil }
                for operation in spec.ops ?? [] {
                    switch operation.name {
                    case .mod: value %= operation.value
                    case .div: value /= operation.value
                    case .add: value += operation.value
                    case .sub: value -= operation.value
                    case .mul: value *= operation.value
                    }
                }
                if let min = spec.min, value < min { return nil }
                if let max = spec.max, value > max { return nil }
                return (spec.prefix ?? "") + String(value) + (spec.append ?? "")
            }
        }
    }

    struct Rule: Decodable, Sendable {
        struct Then: Decodable, Sendable {
            var targets: [Target]?
            var city: String?
            var family: String?
            var line: Line?
        }
        struct Sample: Decodable, Sendable {
            struct Expect: Decodable, Sendable {
                var city: String?
                var targets: [String]?
                var line: String?
            }
            var journey: String?
            var fare: String?
            var expect: Expect?
            enum CodingKeys: String, CodingKey { case journey = "1E", fare = "18", expect }
        }
        var id: String
        var when: [Condition]?
        var any: [[Condition]]?
        var then: Then
        var samples: [Sample]?

        func matches(_ records: Records, target: String?) -> Bool {
            (when ?? []).allSatisfy { condition in
                if let codes = condition.target { return target.map(codes.contains) ?? false }
                return condition.holds(records)
            } && (any.map { $0.contains { $0.allSatisfy { $0.holds(records) } } } ?? true)
        }
    }

    /// 1E 行程记录与同一时刻的 18 交易记录，未知半字节为 `?`。
    struct Records: Sendable {
        var journey: String?
        var fare: String?

        init(journey: String?, fare: String?) {
            self.journey = journey.flatMap { $0.utf8.count >= 68 ? $0 : nil }
            self.fare = fare
        }

        var city: String? { slice(journey, 64..<68) }

        func slice(_ hex: String?, _ range: Range<Int>) -> String? {
            guard let hex, range.lowerBound >= 0, range.upperBound <= hex.utf8.count else { return nil }
            let text = String(decoding: Array(hex.utf8)[range], as: UTF8.self)
            return text.contains("?") ? nil : text
        }
    }

    struct Plan: Sendable {
        /// 实际城市；nil 表示用命中条目或记录里的城市
        var city: String?
        var family: TransitFamily?
        var targets: [Target]
    }

    init(rules: [Rule], skipped: [String]) {
        self.rules = rules
        self.skipped = skipped
    }

    init(json: Data) throws {
        struct File: Decodable {
            struct Item: Decodable {
                let rule: Rule?
                init(from decoder: any Decoder) throws { rule = try? Rule(from: decoder) }
            }
            struct Name: Decodable { var id: String? }
            var format: Int
            var rules: [Item]
        }
        struct Names: Decodable { var rules: [File.Name] }
        let file = try JSONDecoder().decode(File.self, from: json)
        guard file.format == 2 else { throw CocoaError(.coderReadCorrupt) }
        let names = try JSONDecoder().decode(Names.self, from: json).rules
        rules = file.rules.compactMap(\.rule)
        skipped = zip(file.rules, names).filter { $0.0.rule == nil }.map { $0.1.id ?? "?" }
    }

    /// 命中的规则按文件顺序叠加，每项取最先给出的。
    func plan(_ records: Records) -> Plan? {
        var targets: [Target]?
        var city: String?
        var family: String?
        for rule in rules {
            let then = rule.then
            guard then.targets != nil || then.city != nil || then.family != nil, rule.matches(records, target: nil) else { continue }
            targets = targets ?? then.targets
            city = city ?? then.city
            family = family ?? then.family
        }
        guard let resolved = targets ?? records.city.map({ [Target(prefix: $0)] }) else { return nil }
        return Plan(city: city, family: family.flatMap(TransitFamily.init(rawValue:)), targets: resolved)
    }

    func line(_ plan: Plan, _ records: Records) -> String? {
        guard records.journey != nil else { return nil }
        var tried = Set<String>()
        for target in plan.targets where tried.insert(target.code).inserted {
            for rule in rules {
                guard let line = rule.then.line, rule.matches(records, target: target.code) else { continue }
                if let text = line.text(records) { return text }
            }
        }
        return nil
    }
}
