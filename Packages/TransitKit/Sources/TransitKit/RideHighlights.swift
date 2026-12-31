import Foundation

/// 一趟：进站与出站，或只有一条。
public struct Trip: Hashable, Sendable {
    public var start: Event
    public var end: Event?
    /// 第几张卡，与统计时传入的顺序相同
    public var card = 0
    public var currency = "CNY"

    public var date: Date { start.date }
    public var amount: Int { start.amount + (end?.amount ?? 0) }

    /// 进站到出站
    public var duration: TimeInterval? { end.map { $0.date.timeIntervalSince(start.date) } }

    /// 出行日，凌晨四点才换日：夜里坐车回家还算前一天的
    public var travelDay: Date { ChinaTime.calendar.startOfDay(for: start.hasTime ? date - 4 * 3600 : date) }
    /// 出站，没有出站的就是上车
    public var last: Event { end ?? start }
    /// 这一端过了零点，但这趟还算前一天的
    public func isPastMidnight(_ event: Event) -> Bool { travelDay != ChinaTime.calendar.startOfDay(for: event.date) }

    fileprivate var isRail: Bool { [start, end].compactMap(\.self).allSatisfy { TransitFamily.rail.contains($0.stop.kind) } }

    /// 两头的站名都认得，且不是同站进出
    fileprivate var hasBothStations: Bool {
        guard let (from, to) = ends else { return false }
        return !from.station.isEmpty && !to.station.isEmpty && from.station != to.station
    }

    /// 日本的卡一条里就有两头
    fileprivate var ends: (from: Stop, to: Stop)? { end.map { (start.stop, $0.stop) } ?? start.origin.map { ($0, start.stop) } }

    /// 不分往返
    fileprivate var route: Set<String> { Set([ends?.from ?? start.stop, last.stop].map(\.routeKey)) }
}

extension Stop {
    fileprivate var routeKey: String { (city ?? "") + station }
}

/// 柱状图的一根。
public struct TripBucket: Hashable, Sendable {
    public enum Unit: Sendable { case day, week, month, quarter }

    public var interval: DateInterval
    public var unit: Unit
    public var trips: [Trip] = []
}

extension RideStatistics {
    /// 按时间段的长短分成天、周、月或季度，没坐车的也留着空位。不到两天的不分。
    public func buckets(in interval: DateInterval?) -> [TripBucket] {
        guard let first = trips.first?.date, let last = trips.last?.date else { return [] }
        let span = interval ?? DateInterval(start: first, end: last + 1)
        let days = span.duration / 86400
        guard days > 1.5 else { return [] }
        let unit: TripBucket.Unit = days < 32 ? .day : days < 100 ? .week : days < 750 ? .month : .quarter
        var calendar = ChinaTime.calendar
        calendar.firstWeekday = 2
        var start: Date
        let step: DateComponents
        switch unit {
        case .day: (start, step) = (calendar.startOfDay(for: span.start), DateComponents(day: 1))
        case .week: (start, step) = (calendar.dateInterval(of: .weekOfYear, for: span.start)!.start, DateComponents(day: 7))
        case .month: (start, step) = (calendar.dateInterval(of: .month, for: span.start)!.start, DateComponents(month: 1))
        case .quarter: (start, step) = (StatisticsPeriod.quarter.interval(now: span.start)!.start, DateComponents(month: 3))
        }
        var buckets: [TripBucket] = []
        var rest = trips[...]
        while start < span.end {
            let end = calendar.date(byAdding: step, to: start)!
            let mine = rest.prefix { $0.date < end }
            rest = rest.dropFirst(mine.count)
            buckets.append(TripBucket(interval: DateInterval(start: start, end: end), unit: unit, trips: Array(mine)))
            start = end
        }
        return buckets
    }

    /// 轨道交通进站到出站的总时长；公交只刷一次，算不出
    /// 每趟按显示的时刻（不带秒）算，免得和单趟的时长差一分钟
    public var railDuration: TimeInterval {
        func minute(_ date: Date) -> TimeInterval { (date.timeIntervalSince1970 / 60).rounded(.down) * 60 }
        return trips.filter(\.isRail).reduce(0) { total, trip in total + (trip.end.map { minute($0.date) - minute(trip.date) } ?? 0) }
    }

    public var longest: Trip? { trips.filter { $0.hasBothStations && $0.end != nil }.max { $0.duration! < $1.duration! } }

    /// 按出行日里的先后比，凌晨四点前的算前一晚。最早看进站，最晚看出站
    /// 零点后才出发的是前一晚的末尾，不当最早的一趟；只有这样的就没有
    public var earliest: Trip? { trips.filter { $0.start.hasTime && !$0.isPastMidnight($0.start) }.min { Self.clock($0, $0.start) < Self.clock($1, $1.start) } }
    public var latest: Trip? { trips.filter(\.start.hasTime).max { Self.clock($0, $0.last) < Self.clock($1, $1.last) } }

    private static func clock(_ trip: Trip, _ event: Event) -> TimeInterval { event.date.timeIntervalSince(trip.travelDay) }

    /// 往返算同一条路线；只走过一次的不算
    public var favoriteRoute: (from: Stop, to: Stop, count: Int)? {
        var routes: [Set<String>: (from: Stop, to: Stop, count: Int)] = [:]
        for trip in trips where trip.hasBothStations {
            let ends = trip.ends!
            routes[trip.route, default: (ends.from, ends.to, 0)].count += 1
        }
        // 次数相同的取走得早的那条，免得每次打开不一样
        guard let most = routes.values.map(\.count).max(), most > 1 else { return nil }
        for trip in trips where trip.hasBothStations {
            if let route = routes[trip.route], route.count == most { return route }
        }
        return nil
    }

    /// 两站之间的，不分往返
    public func trips(between a: Stop, _ b: Stop) -> [Trip] {
        let route = Set([a, b].map(\.routeKey))
        return trips.filter { $0.hasBothStations && $0.route == route }
    }

    /// 按出行日，首尾两天都算在内
    public func trips(from first: Date, to last: Date) -> [Trip] { trips.filter { (first...last).contains($0.travelDay) } }

    private var days: [(day: Date, count: Int)] {
        Dictionary(grouping: trips, by: \.travelDay).map { ($0.key, $0.value.count) }.sorted { $0.0 < $1.0 }
    }

    /// 一样多的取最近的
    public var busiestDay: (day: Date, count: Int)? { days.max { ($0.count, $0.day) < ($1.count, $1.day) } }

    /// 连续几天都坐了车，一样长的取最近的
    public var longestStreak: (from: Date, to: Date, days: Int)? {
        var best: (from: Date, to: Date, days: Int)?
        var current: (from: Date, to: Date, days: Int)?
        for (day, _) in days {
            if let running = current, ChinaTime.calendar.date(byAdding: .day, value: 1, to: running.to) == day {
                current = (running.from, day, running.days + 1)
            } else {
                current = (day, day, 1)
            }
            if current!.days >= best?.days ?? 0 { best = current }
        }
        return best
    }
}
