import Foundation

/// 统计的时间段，按中国时间算，一周从周一开始。
public enum StatisticsPeriod: Hashable, Sendable {
    case today, week, month, quarter, halfYear, year, lastYear, all
    /// 首尾两天都算在内
    case custom(Date, Date)

    /// `all` 返回 nil
    public func interval(now: Date = .now) -> DateInterval? {
        var calendar = ChinaTime.calendar
        calendar.firstWeekday = 2
        let today = calendar.dateInterval(of: .day, for: now)!
        switch self {
        case .today: return today
        case .week: return calendar.dateInterval(of: .weekOfYear, for: now)
        case .month: return calendar.dateInterval(of: .month, for: now)
        case .quarter:
            let month = calendar.dateInterval(of: .month, for: now)!.start
            let start = calendar.date(byAdding: .month, value: -((calendar.component(.month, from: month) - 1) % 3), to: month)!
            return DateInterval(start: start, end: calendar.date(byAdding: .month, value: 3, to: start)!)
        case .halfYear: return DateInterval(start: calendar.date(byAdding: .month, value: -6, to: today.start)!, end: today.end)
        case .year: return calendar.dateInterval(of: .year, for: now)
        case .lastYear: return calendar.dateInterval(of: .year, for: calendar.date(byAdding: .year, value: -1, to: now)!)
        case .all: return nil
        case let .custom(from, to):
            return DateInterval(start: calendar.startOfDay(for: min(from, to)), end: calendar.dateInterval(of: .day, for: max(from, to))!.end)
        }
    }
}

/// 交通方式的大类，图表按它分色。
public enum RideMode: CaseIterable, Sendable {
    case rail, bus, other

    /// `kind` 是 `RideStatistics.kinds` 里的名称
    public init(kind: String) {
        self = TransitFamily.rail.contains(kind) ? .rail : TransitFamily.bus.contains(kind) ? .bus : .other
    }
}

extension Trip {
    public var mode: RideMode { RideMode(kind: start.stop.rideKind) }
}

/// 一段时间里坐了多少趟、去过哪里。认不出的城市、线路和车站不计入相应的排名。
public struct RideStatistics: Hashable, Sendable {
    public struct Rank: Hashable, Sendable {
        public var name: String
        /// 线路与车站所在的城市
        public var city: String?
        public var count: Int

        /// 排的是车站时，是不是这一站。`city` 是城市名，站点里的是代码
        public func isStation(_ stop: Stop, database: StationDatabase = .shared) -> Bool {
            !stop.station.isEmpty && name == stop.station && city == stop.city.flatMap(database.cityName)
        }
    }

    /// 从旧到新
    public private(set) var trips: [Trip] = []
    public var rides: Int { trips.count }
    /// 每张卡的趟数，与传入的 `cards` 顺序相同
    public private(set) var ridesByCard: [Int] = []
    /// 币种 → 车费，单位为分
    public private(set) var spent: [String: Int] = [:]
    public private(set) var cities: [Rank] = []
    public private(set) var kinds: [Rank] = []
    public private(set) var lines: [Rank] = []
    /// 在一站进、出各算一次，同一趟在同一站进出只算一次
    public private(set) var stations: [Rank] = []

    /// 按什么排名
    public enum Category: Sendable { case line, station, city, kind }

    private struct Key: Hashable {
        var name: String
        var city: String?

        /// 日本的一条里有进站与出站两处
        static func all(_ event: Event, _ category: Category, _ database: StationDatabase) -> [Key] {
            [event.origin, event.stop].compactMap { $0.flatMap { Key(event, $0, category, database) } }
        }

        private init?(_ event: Event, _ stop: Stop, _ category: Category, _ database: StationDatabase) {
            var city: String? { stop.city.flatMap(database.cityName) }
            switch category {
            case .line:
                guard stop.hasLine, stop.line != event.operatorName else { return nil }
                (name, self.city) = (stop.lineName, city)
            case .station:
                guard !stop.station.isEmpty else { return nil }
                (name, self.city) = (stop.station, city)
            case .city:
                guard let city else { return nil }
                name = city
            case .kind: name = stop.rideKind
            }
        }
    }

    /// `cards` 是每张卡的各个钱包
    public init(_ cards: [[Wallet]], in interval: DateInterval?, database: StationDatabase = .shared) {
        var (cities, kinds, lines, stations) = ([Key: Int](), [Key: Int](), [Key: Int](), [Key: Int]())
        for (card, wallets) in cards.enumerated() {
            // 双钱包卡的同一笔会记在两个钱包里，只算一次
            var seen: Set<String> = []
            let before = rides
            defer { ridesByCard.append(rides - before) }
            for wallet in wallets {
                var mine: Set<String> = []
                for ride in wallet.rides {
                    let id = "\(ride[0].date.timeIntervalSince1970) \(ride[0].amount)"
                    mine.insert(id)
                    // 跨零点的算在出发那天
                    guard !seen.contains(id), interval.map({ $0.start <= ride[0].date && ride[0].date < $0.end }) ?? true else { continue }
                    trips.append(Trip(start: ride[0], end: ride.count > 1 ? ride[1] : nil, card: card, currency: wallet.currency))
                    spent[wallet.currency, default: 0] += ride.reduce(0) { $0 + $1.amount }
                    func add(_ category: Category, to counts: inout [Key: Int]) {
                        for key in Set(ride.flatMap { Key.all($0, category, database) }) { counts[key, default: 0] += 1 }
                    }
                    add(.city, to: &cities)
                    add(.kind, to: &kinds)
                    add(.line, to: &lines)
                    add(.station, to: &stations)
                }
                seen.formUnion(mine)
            }
        }
        trips.sort { $0.date < $1.date }
        func ranked(_ counts: [Key: Int]) -> [Rank] {
            let zh = Locale(identifier: "zh_Hans_CN")
            return counts.map { Rank(name: $0.key.name, city: $0.key.city, count: $0.value) }.sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                let order = $0.name.compare($1.name, options: .numeric, locale: zh)
                return order == .orderedSame ? ($0.city ?? "") < ($1.city ?? "") : order == .orderedAscending
            }
        }
        (self.cities, self.kinds, self.lines, self.stations) = (ranked(cities), ranked(kinds), ranked(lines), ranked(stations))
    }

    /// 排名里的这一项是哪几趟，趟数与 `count` 相同
    public func trips(_ category: Category, _ rank: Rank, database: StationDatabase = .shared) -> [Trip] {
        trips.filter { trip in
            [trip.start, trip.end].contains { event in
                event.map { Key.all($0, category, database) }?.contains { $0.name == rank.name && $0.city == rank.city } ?? false
            }
        }
    }
}

extension Wallet {
    /// 一趟一组：进站与出站，或只有一条。
    /// 只用来数趟数，所以比 `otherEnd` 宽：余额对不上的也算同一趟；中间漏了刷卡的是两趟。
    var rides: [[Event]] {
        let events = events.filter(\.isRide).reversed().map(\.self)
        let others = self.events.filter { !$0.isRide }
        var rides: [[Event]] = []
        var index = 0
        while index < events.count {
            let event = events[index]
            index += 1
            if event.direction == .cancelledEntry { continue }
            guard event.direction == .entry, index < events.count else {
                rides.append([event])
                continue
            }
            let next = events[index]
            let gap = next.date.timeIntervalSince(event.date)
            let isSameCity = event.stop.city == nil || next.stop.city == nil || event.stop.isConnected(to: next.stop)
            if next.direction == .exit, isSameCity, (0..<5 * 3600).contains(gap), next.follows(event, others: others) {
                rides.append([event, next])
                index += 1
            } else if next.direction == .cancelledEntry, next.stop == event.stop, event.amount == 0, (0..<5 * 3600).contains(gap) {
                index += 1 // 进站又取消了，两条都不算
            } else if next.direction == .entry, !event.stop.station.isEmpty, next.stop == event.stop, event.amount == 0, (0..<1800).contains(gap) {
                continue // 刷了没进成，在同一站又刷了一次
            } else {
                rides.append([event])
            }
        }
        return rides
    }
}

extension Event {
    fileprivate var isRide: Bool {
        guard !isTopUp, !isMidRideCheck, direction != .monthlyReset else { return false }
        let isRail = TransitFamily.rail.contains(stop.kind)
        // 没有进出方向的零元轨道记录是闸机处理，不是乘车；BOM 的是补票
        if isRail, direction == nil, origin == nil { return amount > 0 && stop.kind != "BOM" }
        return isRail || TransitFamily.bus.contains(stop.kind) || ["公共交通", "轮渡", "出租车", "自行车"].contains(stop.kind)
    }
}

extension Stop {
    fileprivate var rideKind: String {
        if kind == "BOM" { return "地铁" }
        return facility ?? kind
    }

    /// 有些城市的公交只记到公司或车型
    fileprivate var hasLine: Bool {
        !line.isEmpty && !["公汽", "集团", "公司", "巴士", "公交", "空调车"].contains(where: line.hasSuffix)
    }
}
