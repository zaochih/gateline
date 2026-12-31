import TransitKit
import UIKit

/// 统计里点开的一项：是哪几趟，一趟一行，从新到旧。各张卡的混在一起。
final class TripsViewController: UIViewController, UICollectionViewDelegate, LongPage {
    private let trips: [Trip]
    private let showsCity: Bool
    /// 从车站点开的，站名已在标题里。一行写不下两个站名的，把它写成「本站」
    private let station: RideStatistics.Rank?
    private let isMixed: Bool
    /// 解过的卡与各自的编号，`Trip.card` 按这个顺序
    private let cards: [[Wallet]]
    private let ids: [String]
    private let store: CardStore
    private var list: UICollectionView!
    var longList: UICollectionView { list }
    private var dataSource: UICollectionViewDiffableDataSource<String, Int>!
    private var heights: RowHeights!

    init(title: String, names: [LocalizedName] = [], trips: [Trip], showsCity: Bool, station: RideStatistics.Rank? = nil, cards: [[Wallet]], ids: [String], store: CardStore) {
        self.trips = trips.reversed()
        self.station = station
        isMixed = Format.isMixed(trips.map(\.currency))
        (self.showsCity, self.cards, self.ids, self.store) = (showsCity, cards, ids, store)
        super.init(nibName: nil, bundle: nil)
        self.title = title
        guard !names.isEmpty else { return }
        if #available(iOS 26, *) {
            navigationItem.attributedTitle = AttributedString(title.marking(names))
        } else {
            navigationItem.titleView = UILabel.make(title, .preferredFont(forTextStyle: .headline), lines: 1, names: names)
        }
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 一趟的详情：有出站的打开出站，车费和行程都在那里
    static func page(for trip: Trip, cards: [[Wallet]], ids: [String], store: CardStore) -> UIViewController? {
        guard let (wallet, index) = find(trip, in: cards) else { return nil }
        let card = store.card(ids[trip.card])
        return EventViewController(wallet, index, card: card, store: card == nil ? nil : store, owner: cards[trip.card].first)
    }

    private static func find(_ trip: Trip, in cards: [[Wallet]]) -> (Wallet, Int)? {
        for wallet in cards[trip.card] {
            if let index = wallet.events.firstIndex(of: trip.last) { return (wallet, index) }
        }
        return nil
    }

    func copyLongList() -> (list: UICollectionView, source: AnyObject) {
        let (list, source) = makeList()
        source.applySnapshotUsingReloadData(dataSource.snapshot())
        return (list, source)
    }

    private func makeList() -> (UICollectionView, UICollectionViewDiffableDataSource<String, Int>) {
        var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        list.headerMode = .supplementary
        let collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: UICollectionViewCompositionalLayout { _, environment in
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            section.contentInsets.bottom = CardSpacing.beforeTitle
            return section
        })
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.softenEdges()

        // 滚到哪行才画哪行
        let cell = UICollectionView.CellRegistration<EventCell, Int> { [unowned self] cell, _, index in
            let trip = trips[index]
            guard let (wallet, place) = Self.find(trip, in: cards) else { return }
            let card = store.card(ids[trip.card])
            let notes = [trip.start, trip.end].compactMap { $0.flatMap { card?.note($0) } }
            cell.show(trip, currency: wallet.currency, isMixed: isMixed, showsCity: showsCity, isTransfer: wallet.transfer(of: place) != nil, note: notes.first, station: station)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [unowned self] view, _, indexPath in
            var content = UIListContentConfiguration.header()
            content.text = dataSource.sectionIdentifier(for: indexPath.section)
            view.contentConfiguration = content
        }
        let source = UICollectionViewDiffableDataSource<String, Int>(collectionView: collectionView) { $0.dequeueConfiguredReusableCell(using: cell, for: $1, item: $2) }
        source.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
        return (collectionView, source)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        (list, dataSource) = makeList()
        view.addSubview(list)
        var snapshot = NSDiffableDataSourceSnapshot<String, Int>()
        // 逐条加进快照很慢，按月一次加一组
        var start = 0
        while start < trips.count, let month = ChinaTime.calendar.dateInterval(of: .month, for: trips[start].date) {
            let end = trips[start...].firstIndex { $0.date < month.start || $0.date >= month.end } ?? trips.count
            let section = Format.month(trips[start].date)
            if snapshot.sectionIdentifiers.last != section { snapshot.appendSections([section]) }
            snapshot.appendItems(Array(start..<end))
            start = end
        }
        dataSource.applySnapshotUsingReloadData(snapshot)
        heights = RowHeights(list) { [weak self] _ in self.map { EventCell.plainHeight(scale: $0.traitCollection.displayScale) } }
        heights.update()
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: CardStore.didChange, object: store)
    }

    /// 备注可能改了
    @objc private func redraw() {
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let index = dataSource.itemIdentifier(for: indexPath),
              let page = Self.page(for: trips[index], cards: cards, ids: ids, store: store) else { return }
        navigationController?.pushViewController(page, animated: true)
    }
}
