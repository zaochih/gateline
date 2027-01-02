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
        super.init(title: String(localized: "统计"), sections: [])
        NotificationCenter.default.addObserver(self, selector: #selector(dataDidChange), name: CardStore.didChange, object: store)
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange), name: NameLanguage.didChange, object: nil)
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.periodMenu() ?? []) },
        ]))
        navigationItem.rightBarButtonItem?.title = period.title
        decode()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func languageDidChange() {
        // 点开的页面标题里有站名
        navigationController?.popToRootViewController(animated: false)
        day = nil
    }

    @objc private func dataDidChange() {
        cards = nil
        day = nil
        // 有卡增减，打开着的记录就对不上了；只改了备注的不用管
        if ids != store.cards.map(\.id) { navigationController?.popToRootViewController(animated: false) }
        decode()
    }

    private func decode() {
        decoding?.cancel()
        // 首页解过的直接用，其余的在后台解
        let cards = store.cards.map { (snapshot: $0.snapshot, wallets: store.decodedWallets($0)) }
        decoding = Task { [weak self] in
            let wallets = await Task.detached(priority: .userInitiated) {
                let decoder = CardDecoder()
                return cards.map { $0.wallets ?? decoder.wallets($0.snapshot) }
            }.value
            // 解的时候又变了，等下一次的
            guard let self, !Task.isCancelled else { return }
            self.cards = wallets
            if viewIfLoaded?.window != nil { reload() } else { warmUp() }
        }
    }

    /// 图表与排行第一次排版要停一下。没打开时，趁空闲先排好
    private func warmUp() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.day == nil, self.cards != nil, self.viewIfLoaded?.window == nil,
                      let window = UIApplication.shared.connectedScenes.lazy.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first else { return }
                self.view.frame = window.bounds
                self.reload()
                self.view.layoutIfNeeded()
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if day != ChinaTime.calendar.startOfDay(for: .now) { reload() } // 「今天」会过期
    }

    /// 「之最」那一块
    private var best: HighlightsView?

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        fitHighlights()
    }

    /// 行高由表格先量，所以要在它量之前说好有多宽
    private func fitHighlights() {
        let column = isRoomy && canSplit ? view.columns.left.width : view.bounds.width
        best?.width = column - view.layoutMargins.left - view.layoutMargins.right - 40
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
            empty.text = String(localized: "暂无乘车记录")
            contentUnavailableConfiguration = empty
        } else {
            contentUnavailableConfiguration = nil
            let chart = TripChart(title: interval.map(Self.range), trips: statistics.trips, isMixed: Format.isMixed(statistics.spent.keys), buckets: statistics.buckets(in: interval))
            sections = [(nil, [Row(title: String(localized: "乘车"), content: { Self.host(chart) })])]
            best = highlights(statistics, in: interval)
            if let highlights = best {
                sections.append((nil, [Row(title: String(localized: "之最"), content: { highlights })]))
            }
            leading = sections.count

            let showsCity = statistics.cities.count > 1
            // 点了才去找是哪几趟
            func ranks(_ ranks: [RideStatistics.Rank], _ category: RideStatistics.Category) -> [RankList.Item] {
                ranks.map { rank -> RankList.Item in
                    let localized = category == .line || category == .station ? NameLanguage.name(rank.name, city: rank.city) : nil
                    let name = localized?.text ?? (category == .kind ? rank.name.term : NameLanguage.ofApp(rank.name))
                    let names = [localized].compactMap(\.self)
                    let line = category == .line ? StationDatabase.shared.lineColor(rank.name, city: rank.city) : nil
                    // 交通方式与柱状图同色
                    return .init(name: name, names: names, line: line, caption: showsCity ? rank.city.map(NameLanguage.ofApp) : nil, count: rank.count, color: category == .kind ? RideMode(kind: rank.name).uiColor : .systemGray3) { [weak self] in
                        self?.open(statistics.trips(category, rank), title: name, names: names, showsCity: showsCity && category == .kind, station: category == .station ? rank : nil)
                    }
                }
            }
            // 同名的卡靠尾号分清；趟数相同的，最近读过的在前
            let used = zip(zip(store.cards, cards), statistics.ridesByCard).enumerated().filter { $0.element.1 > 0 }
                .sorted { ($1.element.1, $0.offset) < ($0.element.1, $1.offset) }
                .map { item -> RankList.Item in
                    let ((card, wallets), count) = item.element
                    let name = card.name ?? wallets.first?.name.term ?? ""
                    return .init(name: name, caption: wallets.first?.number.map { "•••• " + $0.suffix(4) }, count: count) { [weak self] in
                        self?.open(statistics.trips.filter { $0.card == item.offset }, title: name, showsCity: showsCity)
                    }
                }
            func rides(_ count: Int) -> String { String(localized: "\(count) 趟") }
            func times(_ count: Int) -> String { String(localized: "\(count) 次") }
            for (title, ranks, unit) in [(String(localized: "线路"), ranks(statistics.lines, .line), rides), (String(localized: "车站"), ranks(statistics.stations, .station), times), (String(localized: "城市"), ranks(statistics.cities, .city), rides),
                                         (String(localized: "交通方式"), ranks(statistics.kinds, .kind), rides), (String(localized: "卡片"), used, rides)] where !ranks.isEmpty {
                // 只多一个就不必另开一页
                let isLong = ranks.count > 6
                func list(_ items: [RankList.Item]) -> Row {
                    Row(title: title, content: { RankList(items: items, unit: unit, most: ranks[0].count) })
                }
                sections.append((title, [list(isLong ? Array(ranks.prefix(5)) : ranks)]))
                guard isLong else { continue }
                sections[sections.count - 1].rows.append(Row(title: String(localized: "全部"), value: "\(ranks.count)", push: {
                    let page = RowsViewController(title: title, sections: [(nil, [list(ranks)])])
                    page.navigationItem.largeTitleDisplayMode = .never
                    return page
                }))
            }
        }
        // 右栏也齐了才知道分不分两栏，早了会按整页的宽度排
        fitHighlights()
        reloadTables()
    }

    /// 字的上方自带一点空，上下 18 看着与左右 20 一样
    private static func host(_ view: some View) -> UIView {
        UIHostingConfiguration { view }.margins(.horizontal, 20).margins(.vertical, 18).makeContentView()
    }

    private func open(_ trips: [Trip], title: String, names: [LocalizedName] = [], showsCity: Bool, station: RideStatistics.Rank? = nil) {
        guard let cards else { return }
        navigationController?.pushViewController(TripsViewController(title: title, names: names, trips: trips, showsCity: showsCity, station: station, cards: cards, ids: ids, store: store), animated: true)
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
            HighlightsView.Item(title: String(localized: "最常走"), value: "\(route.from.stationName) – \(route.to.stationName)", detail: String(localized: "\(route.count) 趟"), names: [route.from, route.to].compactMap(\.localizedName)) { [weak self] in
                self?.open(statistics.trips(between: route.from, route.to), title: "\(route.from.stationName) – \(route.to.stationName)", names: [route.from, route.to].compactMap(\.localizedName), showsCity: showsCity)
            }
        }
        let longest = statistics.longest.map { trip in
            HighlightsView.Item(title: String(localized: "最长的一趟"), value: Format.duration(from: trip.date, to: trip.last.date), detail: "\(trip.start.stop.stationName) → \(trip.last.stop.stationName)", names: [trip.start.stop, trip.last.stop].compactMap(\.localizedName)) { [weak self] in self?.open(trip) }
        }
        var items: [HighlightsView.Item] = []
        func place(_ trip: Trip, _ event: Event) -> String { "\(day(trip.travelDay))\n\(event.stop.name)" }
        // 同时刻表，过了零点的写「次日」
        func departure(_ trip: Trip, _ event: Event) -> String {
            let time = Format.clock(event.date)
            return trip.isPastMidnight(event) ? String(localized: "次日 \(time) 出发") : time
        }
        func arrival(_ trip: Trip) -> String {
            guard let end = trip.end else { return departure(trip, trip.start) }
            let time = Format.clock(end.date)
            return trip.isPastMidnight(end) ? String(localized: "次日 \(time) 到达") : time
        }
        if let trip = statistics.earliest { items.append(.init(title: String(localized: "最早的一趟"), value: departure(trip, trip.start), detail: place(trip, trip.start), names: [trip.start.stop.localizedName].compactMap(\.self)) { [weak self] in self?.open(trip) }) }
        if let trip = statistics.latest { items.append(.init(title: String(localized: "最晚的一趟"), value: arrival(trip), detail: place(trip, trip.last), names: [trip.last.stop.localizedName].compactMap(\.self)) { [weak self] in self?.open(trip) }) }
        if let busiest = statistics.busiestDay, busiest.count > 1 {
            items.append(.init(title: String(localized: "最忙的一天"), value: String(localized: "\(busiest.count) 趟"), detail: day(busiest.day)) { [weak self] in
                self?.open(statistics.trips(from: busiest.day, to: busiest.day), title: day(busiest.day), showsCity: showsCity)
            })
        }
        if let streak = statistics.longestStreak, streak.days > 1 {
            items.append(.init(title: String(localized: "连续乘车"), value: String(localized: "\(streak.days) 天"), detail: String(localized: "\(day(streak.from))至\(day(streak.to))")) { [weak self] in
                self?.open(statistics.trips(from: streak.from, to: streak.to), title: String(localized: "连续 \(streak.days) 天"), showsCity: showsCity)
            })
        }
        if statistics.railDuration >= 60 {
            let total = Format.duration(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: statistics.railDuration))
            items.append(.init(title: String(localized: "轨道交通用时"), value: total))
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
        let custom = UIAction(title: String(localized: "自定义……"), state: isCustom ? .on : .off) { [weak self] _ in self?.pickDates() }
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
        case .today: String(localized: "今天")
        case .week: String(localized: "本周")
        case .month: String(localized: "本月")
        case .quarter: String(localized: "本季度")
        case .halfYear: String(localized: "近半年")
        case .lastYear: String(localized: "去年")
        case .year: String(localized: "今年")
        case .all: String(localized: "全部")
        case .custom: String(localized: "自定义")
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
            picker.locale = .app
            picker.maximumDate = .now
            picker.date = date
            picker.accessibilityLabel = label
            return picker
        }
        let (start, end) = (picker(from, String(localized: "开始")), picker(to, String(localized: "结束")))
        start.addAction(UIAction { _ in end.date = max(start.date, end.date) }, for: .valueChanged)
        end.addAction(UIAction { _ in start.date = min(start.date, end.date) }, for: .valueChanged)
        super.init(title: String(localized: "时间段"), sections: [(nil, [
            Row(title: String(localized: "开始"), content: { Self.row(String(localized: "开始"), start) }),
            Row(title: String(localized: "结束"), content: { Self.row(String(localized: "结束"), end) }),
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
