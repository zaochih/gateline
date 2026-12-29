import TransitKit
import UIKit

/// 统计里点开的一项：是哪几趟，一趟一行，从新到旧。各张卡的混在一起。
final class TripsViewController: UIViewController, UICollectionViewDelegate {
    private let trips: [Trip]
    private let showsCity: Bool
    /// 解过的卡与各自的编号，`Trip.card` 按这个顺序
    private let cards: [[Wallet]]
    private let ids: [String]
    private let store: CardStore
    private var dataSource: UICollectionViewDiffableDataSource<String, Int>!

    init(title: String, trips: [Trip], showsCity: Bool, cards: [[Wallet]], ids: [String], store: CardStore) {
        self.trips = trips.reversed()
        (self.showsCity, self.cards, self.ids, self.store) = (showsCity, cards, ids, store)
        super.init(nibName: nil, bundle: nil)
        self.title = title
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

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        list.headerMode = .supplementary
        let collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: list))
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.softenEdges()
        view.addSubview(collectionView)

        // 滚到哪行才画哪行
        let cell = UICollectionView.CellRegistration<EventCell, Int> { [unowned self] cell, _, index in
            let trip = trips[index]
            guard let (wallet, place) = Self.find(trip, in: cards) else { return }
            let card = store.card(ids[trip.card])
            let notes = [trip.start, trip.end].compactMap { $0.flatMap { card?.note($0) } }
            cell.show(trip, currency: wallet.currency, showsCity: showsCity, isTransfer: wallet.transfer(of: place) != nil, note: notes.first)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [unowned self] view, _, indexPath in
            var content = UIListContentConfiguration.header()
            content.text = dataSource.sectionIdentifier(for: indexPath.section)
            view.contentConfiguration = content
        }
        dataSource = .init(collectionView: collectionView) { $0.dequeueConfiguredReusableCell(using: cell, for: $1, item: $2) }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
        var snapshot = NSDiffableDataSourceSnapshot<String, Int>()
        for (index, trip) in trips.enumerated() {
            let month = Format.month(trip.date)
            if snapshot.sectionIdentifiers.last != month { snapshot.appendSections([month]) }
            snapshot.appendItems([index])
        }
        dataSource.applySnapshotUsingReloadData(snapshot)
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
