import SwiftUI
import TransitKit
import UIKit

/// 所有卡合在一起，一段时间里坐了多少趟、去过哪里。
final class StatisticsViewController: RowsViewController {
    private let store: CardStore
    /// 解过的卡，与 `store.cards` 顺序相同。卡多时要大半秒，所以一启动就在后台解好；卡片或站点数据变了再解一次
    private var cards: [[Wallet]]?
    private var decoding: Task<Void, Never>?
    private var period = StatisticsPeriod.year
    /// 眼前的统计是哪天算的。数据变了清空，从记录退回来时没变就不重算
    private var day: Date?
    private var ids: [String] = []

    init(store: CardStore) {
        self.store = store
        super.init(title: "统计", sections: [])
        NotificationCenter.default.addObserver(self, selector: #selector(dataDidChange), name: CardStore.didChange, object: store)
        #if ONLINE_DATA
        NotificationCenter.default.addObserver(self, selector: #selector(dataDidChange), name: DataUpdater.didInstall, object: nil)
        #endif
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.periodMenu() ?? []) },
        ]))
        navigationItem.rightBarButtonItem?.title = period.title
        decode()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func dataDidChange() {
        cards = nil
        day = nil
        // 有卡增减，打开着的记录就对不上了；只改了备注的不用管
        if ids != store.cards.map(\.id) { navigationController?.popToRootViewController(animated: false) }
        decode()
    }

    private func decode() {
        decoding?.cancel()
        let snapshots = store.cards.map(\.snapshot)
        decoding = Task { [weak self] in
            let cards = await Task.detached(priority: .userInitiated) {
                let decoder = CardDecoder()
                return snapshots.map { decoder.wallets($0) }
            }.value
            // 解的时候又变了，等下一次的
            guard let self, !Task.isCancelled else { return }
            self.cards = cards
            if viewIfLoaded?.window != nil { reload() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if day != ChinaTime.calendar.startOfDay(for: .now) { reload() } // 「今天」会过期
    }

    private func reload() {
        guard let cards else { return } // 解好了会再来
        day = ChinaTime.calendar.startOfDay(for: .now)
        ids = store.cards.map(\.id)
        let interval = period.interval()
        let statistics = RideStatistics(cards, in: interval)
        navigationItem.rightBarButtonItem?.title = period.title
        if statistics.rides == 0 {
            sections = []
            var empty = UIContentUnavailableConfiguration.empty()
            empty.text = "没有乘车记录"
            contentUnavailableConfiguration = empty
        } else {
            contentUnavailableConfiguration = nil
            let spent = statistics.spent.sorted { $0.key < $1.key }.map { Format.money($0.value, currency: $0.key) }.joined(separator: "  ")
            let chart = TripChart(title: interval.map(Self.range), trips: statistics.trips, spent: spent, buckets: statistics.buckets(in: interval))
            sections = [(nil, [Row(title: "乘车", content: { Self.host(chart) })])]
            if let highlights = highlights(statistics, in: interval) {
                sections.append((nil, [Row(title: "之最", content: { highlights })]))
            }
            leading = sections.count

            let showsCity = statistics.cities.count > 1
            // 点了才去找是哪几趟
            func ranks(_ ranks: [RideStatistics.Rank], _ category: RideStatistics.Category) -> [RankList.Item] {
                ranks.map { rank in
                    // 交通方式与柱状图同色
                    .init(name: rank.name, caption: showsCity ? rank.city : nil, count: rank.count, color: category == .kind ? RideMode(kind: rank.name).uiColor : .accent) { [weak self] in
                        self?.open(statistics.trips(category, rank), title: rank.name, showsCity: showsCity && category == .kind)
                    }
                }
            }
            // 同名的卡靠尾号分清；趟数相同的，最近读过的在前
            let used = zip(zip(store.cards, cards), statistics.ridesByCard).enumerated().filter { $0.element.1 > 0 }
                .sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }
                .map { item -> RankList.Item in
                    let ((card, wallets), count) = item.element
                    let name = card.name ?? wallets.first?.name ?? ""
                    return .init(name: name, caption: wallets.first?.number.map { "•••• " + $0.suffix(4) }, count: count) { [weak self] in
                        self?.open(statistics.trips.filter { $0.card == item.offset }, title: name, showsCity: showsCity)
                    }
                }
            for (title, ranks, unit) in [("线路", ranks(statistics.lines, .line), "趟"), ("车站", ranks(statistics.stations, .station), "次"), ("城市", ranks(statistics.cities, .city), "趟"),
                                         ("交通方式", ranks(statistics.kinds, .kind), "趟"), ("卡片", used, "趟")] where !ranks.isEmpty {
                // 只多一个就不必另开一页
                let isLong = ranks.count > 6
                func list(_ items: [RankList.Item]) -> Row {
                    Row(title: title, content: { RankList(items: items, unit: unit, most: ranks[0].count) })
                }
                sections.append((title, [list(isLong ? Array(ranks.prefix(5)) : ranks)]))
                guard isLong else { continue }
                sections[sections.count - 1].rows.append(Row(title: "全部", value: "\(ranks.count)", push: {
                    let page = RowsViewController(title: title, sections: [(nil, [list(ranks)])])
                    page.navigationItem.largeTitleDisplayMode = .never
                    return page
                }))
            }
        }
        reloadTables()
    }

    /// 字的上方自带一点空，上下 18 看着与左右 20 一样
    private static func host(_ view: some View) -> UIView {
        UIHostingConfiguration { view }.margins(.horizontal, 20).margins(.vertical, 18).makeContentView()
    }

    private func open(_ trips: [Trip], title: String, showsCity: Bool) {
        guard let cards else { return }
        navigationController?.pushViewController(TripsViewController(title: title, trips: trips, showsCity: showsCity, cards: cards, ids: ids, store: store), animated: true)
    }

    private func open(_ trip: Trip) {
        guard let cards, let page = TripsViewController.page(for: trip, cards: cards, ids: ids, store: store) else { return }
        navigationController?.pushViewController(page, animated: true)
    }

    /// 只有一两趟时说不上「最」
    private func highlights(_ statistics: RideStatistics, in interval: DateInterval?) -> HighlightsView? {
        guard statistics.rides > 2 else { return nil }
        // 顶上的时间段在同一年里，就不必再写年份
        let showsYear = interval.map { !ChinaTime.calendar.isDate($0.start, equalTo: $0.end - 1, toGranularity: .year) } ?? true
        func day(_ date: Date) -> String { Format.short(date, showsYear: showsYear) }
        let showsCity = statistics.cities.count > 1
        let route = statistics.favoriteRoute.map { route in
            HighlightsView.Item(title: "最常走", value: "\(route.from.station) – \(route.to.station)", detail: "\(route.count) 趟") { [weak self] in
                self?.open(statistics.trips(between: route.from, route.to), title: "\(route.from.station) – \(route.to.station)", showsCity: showsCity)
            }
        }
        let longest = statistics.longest.map { trip in
            HighlightsView.Item(title: "最长的一趟", value: Format.duration(from: trip.date, to: trip.last.date), detail: "\(trip.start.stop.station) → \(trip.last.stop.station)") { [weak self] in self?.open(trip) }
        }
        var items: [HighlightsView.Item] = []
        func place(_ trip: Trip, _ event: Event) -> String { "\(day(trip.travelDay))\n\(event.stop.title)" }
        // 同时刻表，过了零点的写「次日」
        func clock(_ trip: Trip, _ event: Event) -> String { (trip.isPastMidnight(event) ? "次日 " : "") + Format.clock(event.date) }
        if let trip = statistics.earliest { items.append(.init(title: "最早的一趟", value: clock(trip, trip.start), detail: place(trip, trip.start)) { [weak self] in self?.open(trip) }) }
        if let trip = statistics.latest { items.append(.init(title: "最晚的一趟", value: clock(trip, trip.last), detail: place(trip, trip.last)) { [weak self] in self?.open(trip) }) }
        if let busiest = statistics.busiestDay, busiest.count > 1 {
            items.append(.init(title: "最忙的一天", value: "\(busiest.count) 趟", detail: day(busiest.day)) { [weak self] in
                self?.open(statistics.trips(from: busiest.day, to: busiest.day), title: day(busiest.day), showsCity: showsCity)
            })
        }
        if let streak = statistics.longestStreak, streak.days > 1 {
            items.append(.init(title: "连续乘车", value: "\(streak.days) 天", detail: "\(day(streak.from))至\(day(streak.to))") { [weak self] in
                self?.open(statistics.trips(from: streak.from, to: streak.to), title: "连续 \(streak.days) 天", showsCity: showsCity)
            })
        }
        if statistics.railDuration >= 60 {
            let total = Format.duration(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: statistics.railDuration))
            items.append(.init(title: "轨道交通用时", value: total))
        }
        return HighlightsView(route: route, longest: longest, items: items)
    }

    private static func range(_ interval: DateInterval) -> String {
        Format.span(interval.start, interval.end - 1)
    }

    // MARK: 时间段

    private func periodMenu() -> [UIMenuElement] {
        let fixed = [StatisticsPeriod.today, .week, .month, .quarter, .halfYear, .year, .lastYear, .all].map { choice in
            UIAction(title: choice.title, state: choice == period ? .on : .off) { [weak self] _ in
                self?.show(choice)
            }
        }
        let isCustom = if case .custom = period { true } else { false }
        let custom = UIAction(title: "自选…", state: isCustom ? .on : .off) { [weak self] _ in self?.pickDates() }
        return [UIMenu(options: .displayInline, children: fixed), UIMenu(options: .displayInline, children: [custom])]
    }

    private func show(_ period: StatisticsPeriod) {
        self.period = period
        reload()
        scrollToTop()
    }

    private func pickDates() {
        let interval = period.interval() ?? StatisticsPeriod.year.interval()!
        let page = DateRangeViewController(from: interval.start, to: min(interval.end - 1, .now)) { [weak self] from, to in
            self?.show(.custom(from, to))
        }
        let navigation = UINavigationController(rootViewController: page)
        navigation.sheetPresentationController?.detents = [.medium()]
        present(navigation, animated: true)
    }
}

extension StatisticsPeriod {
    fileprivate var title: String {
        switch self {
        case .today: "今天"
        case .week: "本周"
        case .month: "本月"
        case .quarter: "本季度"
        case .halfYear: "近半年"
        case .lastYear: "去年"
        case .year: "今年"
        case .all: "全部"
        case .custom: "自选"
        }
    }
}

/// 选起止日期。
private final class DateRangeViewController: RowsViewController {
    init(from: Date, to: Date, done: @escaping (Date, Date) -> Void) {
        func picker(_ date: Date, _ label: String) -> UIDatePicker {
            let picker = UIDatePicker()
            picker.datePickerMode = .date
            picker.preferredDatePickerStyle = .compact
            picker.calendar = ChinaTime.calendar
            picker.timeZone = ChinaTime.zone
            picker.locale = Locale(identifier: "zh_Hans_CN")
            picker.maximumDate = .now
            picker.date = date
            picker.accessibilityLabel = label
            return picker
        }
        let (start, end) = (picker(from, "开始"), picker(to, "结束"))
        start.addAction(UIAction { _ in end.date = max(start.date, end.date) }, for: .valueChanged)
        end.addAction(UIAction { _ in start.date = min(start.date, end.date) }, for: .valueChanged)
        super.init(title: "时间段", sections: [(nil, [
            Row(title: "开始", content: { Self.row("开始", start) }),
            Row(title: "结束", content: { Self.row("结束", end) }),
        ])])
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            done(start.date, end.date)
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem?.tintColor = .accentFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func row(_ title: String, _ picker: UIDatePicker) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [label, picker])
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        return stack
    }
}
