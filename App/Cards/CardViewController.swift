import TransitKit
import UIKit

class CardViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating, LongPage {
    private enum Section: Hashable { case balance, hint, total, newAbove, month(String) }
    private enum Item: Hashable { case balance(String), hint(LimitedParsingHint), total(MonthlyTotal), event(Row), newAbove(isStandalone: Bool) }

    /// 一条记录的编号，内容到 `wallets` 里取。列表比新旧时每条都要散列、比较，不能带着原文
    private struct Row: Hashable {
        var wallet: Int
        var index: Int
        var date: Date
        /// 与上面、下面那条是同一趟车
        var joinsAbove = false
        var joinsBelow = false
    }

    /// 还没保存的卡为空
    private(set) var id: String?
    let store: CardStore
    private var wallets: [Wallet] = []
    private var selected = 0
    /// 这次读卡前各钱包最新一条的时间，之后的都是新记录。平时为空。
    var seen: [Application?: Date] = [:]
    private let search = UISearchController(searchResultsController: nil)
    private var searched = ""
    private var pinyin: [String: PinyinKey] = [:]
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    /// 分两栏时的左栏：余额与累计
    private var side: UICollectionView!
    private var sideSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var heights: RowHeights!
    private var isSplit = false
    /// 第一次出现时每一行都是刚画的，不必再画一遍
    private var isDrawn = false
    private var width: CGFloat = 0
    private let noResults = UIContentUnavailableView(configuration: .search())
    private let picker = UISegmentedControl()
    private let wash = WashView()
    private var moreButton: UIBarButtonItem!

    init(id: String?, store: CardStore) {
        self.id = id
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        wash.layer.zPosition = -1
        (side, sideSource) = makeList()
        (collectionView, dataSource) = makeList()
        heights = RowHeights(collectionView) { [weak self] path in
            guard let self, case let .event(row) = dataSource.itemIdentifier(for: path) else { return nil }
            return EventCell.plainHeight(scale: traitCollection.displayScale, joinsAbove: row.joinsAbove, joinsBelow: row.joinsBelow)
        }
        side.alwaysBounceVertical = false
        side.isHidden = true
        for edge in [NSDirectionalRectEdge.top, .bottom] { setContentScrollView(collectionView, for: edge) }

        noResults.isHidden = true
        noResults.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(noResults)
        NSLayoutConstraint.activate([
            noResults.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            noResults.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            noResults.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
            noResults.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
        ])

        picker.addAction(UIAction { [unowned self] _ in
            selected = picker.selectedSegmentIndex
            apply()
        }, for: .valueChanged)
        moreButton = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.menuItems() ?? []) },
        ]))
        moreButton.accessibilityLabel = String(localized: "更多")
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = String(localized: "车站、线路、城市或备注")
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true

        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: CardStore.didChange, object: store)
        NotificationCenter.default.addObserver(self, selector: #selector(removeHint), name: LimitedParsingHint.didDismiss, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: NameLanguage.didChange, object: nil)
        reload()
    }

    var longList: UICollectionView { collectionView }

    func copyLongList() -> (list: UICollectionView, source: AnyObject) {
        let (list, source) = makeList()
        source.applySnapshotUsingReloadData(dataSource.snapshot())
        return (list, source)
    }

    /// 左右两栏同一个样式
    private func makeList() -> (UICollectionView, UICollectionViewDiffableDataSource<Section, Item>) {
        var source: UICollectionViewDiffableDataSource<Section, Item>!
        // 列表的回调都由数据源经列表间接持有，弱引用免得成环
        let find = { [weak self] (list: UICollectionView?) in list === self?.side ? self?.sideSource : self?.dataSource }
        weak var weakView: UICollectionView?
        var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        list.headerMode = .supplementary
        list.backgroundColor = .clear // 露出后面的淡色
        // 新旧记录之间只留带字的那条线
        list.itemSeparatorHandler = { indexPath, separator in
            guard let source = find(weakView) else { return separator }
            var separator = separator
            let isLine: Bool
            if case .newAbove = source.itemIdentifier(for: indexPath) { isLine = true } else { isLine = false }
            // 同一趟车的出站与进站之间不画线
            if case let .event(row) = source.itemIdentifier(for: indexPath) {
                if row.joinsAbove { separator.topSeparatorVisibility = .hidden }
                if row.joinsBelow { separator.bottomSeparatorVisibility = .hidden }
            }
            if isLine { separator.topSeparatorVisibility = .hidden }
            let nextIsLine: Bool
            if case .newAbove = source.itemIdentifier(for: IndexPath(item: indexPath.item + 1, section: indexPath.section)) {
                nextIsLine = true
            } else {
                nextIsLine = false
            }
            if isLine || nextIsLine {
                separator.bottomSeparatorVisibility = .hidden
            }
            return separator
        }
        let layout = UICollectionViewCompositionalLayout { index, environment in
            var list = list
            let kind = find(weakView)?.sectionIdentifier(for: index)
            let isBalance = kind == .balance
            if isBalance || kind == .hint || kind == .newAbove {
                list.headerMode = .none
                list.showsSeparators = false
            }
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            // 默认的顶部间距随大标题变化，读到卡、标题变小后会跳一下
            if isBalance {
                section.contentInsets.top = 0
            } else if kind == .newAbove {
                section.contentInsets.top = 12
                section.contentInsets.bottom = 0
            } else {
                section.contentInsets.bottom = CardSpacing.beforeTitle
            }
            return section
        }
        let collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        weakView = collectionView
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.softenEdges()
        view.addSubview(collectionView)

        let balance = UICollectionView.CellRegistration<BalanceCell, String> { [unowned self] cell, _, balance in
            cell.show(balance) { [unowned self] in showInfo() }
        }
        let event = UICollectionView.CellRegistration<EventCell, Row> { [unowned self] cell, _, item in
            let wallet = wallets[item.wallet]
            let (index, event) = (item.index, wallet.events[item.index])
            // 同一趟坐的是一条线，只在上面一条写
            let hidesLine = item.joinsAbove && event.secondaryLine == wallet.events[index - 1].secondaryLine
            // 只在外地标城市
            cell.show(event, currency: wallet.currency, showsCity: event.stop.city != wallet.info?.city || event.labeledArea != nil,
                      isTransfer: wallet.transfer(of: index) != nil, note: card?.note(event), hidesLine: hidesLine, joinsAbove: item.joinsAbove, joinsBelow: item.joinsBelow)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { view, _, indexPath in
            var content = UIListContentConfiguration.header()
            switch find(weakView)?.sectionIdentifier(for: indexPath.section) {
            case let .month(name): content.text = name
            case .total: content.text = String(localized: "本月累计")
            default: break
            }
            view.contentConfiguration = content
        }
        let total = UICollectionView.CellRegistration<UICollectionViewListCell, MonthlyTotal> { cell, _, total in
            var content = UIListContentConfiguration.cell()
            content.text = NameLanguage.ofApp(total.discount.name)
            content.secondaryText = Format.nextTier(total)
            content.secondaryTextProperties.font = .digits(.footnote)
            content.secondaryTextProperties.color = .secondaryLabel
            content.textToSecondaryTextVerticalPadding = 2
            cell.contentConfiguration = content
            cell.accessibilityValue = Format.total(total)
            cell.accessories = [.label(text: Format.total(total), options: .init(tintColor: .secondaryLabel, font: .digits(.body))), .disclosureIndicator()]
        }
        let hint = UICollectionView.CellRegistration<LimitedParsingCell, LimitedParsingHint> { cell, _, hint in cell.show(hint) }
        let newAbove = UICollectionView.CellRegistration<NewAboveCell, Bool> { cell, _, isStandalone in cell.configure(isStandalone: isStandalone) }
        source = .init(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case let .balance(value): collectionView.dequeueConfiguredReusableCell(using: balance, for: indexPath, item: value)
            case let .hint(value): collectionView.dequeueConfiguredReusableCell(using: hint, for: indexPath, item: value)
            case let .total(value): collectionView.dequeueConfiguredReusableCell(using: total, for: indexPath, item: value)
            case let .event(value): collectionView.dequeueConfiguredReusableCell(using: event, for: indexPath, item: value)
            case let .newAbove(isStandalone): collectionView.dequeueConfiguredReusableCell(using: newAbove, for: indexPath, item: isStandalone)
            }
        }
        source.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
        return (collectionView, source)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let (left, right) = view.columns
        if isSplit != view.fitsColumns || width != view.bounds.width {
            // 宽度变了，一行能不能放下也会变，行高要重新量。
            // 余额移进移出左栏，列表里原来看到哪条还停在哪条
            let isAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
            let first = collectionView.indexPathsForVisibleItems.sorted().lazy.compactMap(dataSource.itemIdentifier).first { if case .event = $0 { true } else { false } }
            // 第一次排时内容刚放好，还没有一行量过，不分栏就不必重来
            let isReady = width == 0 && !view.fitsColumns
            isSplit = view.fitsColumns
            width = view.bounds.width
            side.isHidden = !isSplit
            collectionView.frame = isSplit ? right : view.bounds
            if !isReady {
                if !wallets.isEmpty { apply() }
                for source in [sideSource!, dataSource!] { source.applySnapshotUsingReloadData(source.snapshot()) }
                heights.update()
            }
            collectionView.layoutIfNeeded()
            if isAtTop {
                scrollToTop()
            } else if let path = first.flatMap(dataSource.indexPath) {
                collectionView.scrollToItem(at: path, at: .top, animated: false)
            }
        }
        wash.alpha = isBesideList ? 0 : 1
        side.frame = left
        collectionView.frame = isSplit ? right : view.bounds
        if isSplit {
            side.layoutIfNeeded()
            side.centerContent(side.contentSize.height)
            wash.pin(in: view, extent: 190)
        } else {
            wash.place(in: collectionView, extent: 190)
        }
    }

    private func scrollToTop() {
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
    }

    private func source(of list: UICollectionView) -> UICollectionViewDiffableDataSource<Section, Item> { list === side ? sideSource : dataSource }

    private func showInfo() {
        let wallet = wallets[selected]
        let files = card?.snapshot.wallets.first { $0.application == wallet.application }?.files ?? [:]
        navigationController?.pushViewController(CardInfoViewController(
            wallet: wallet, name: card?.name, readAt: card?.snapshot.readAt, files: files, uid: card?.snapshot.fixedUID,
            rename: id.map { id in { [store] in try store.rename(id, to: $0) } }), animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 只有「显示秒」改过才重画，切换标签才不卡
        let showsSeconds = Settings.showsSeconds.isOn
        if isDrawn, showsSeconds != showedSeconds { reconfigure() }
        showedSeconds = showsSeconds
        isDrawn = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent { carrySearchBar() }
    }

    /// 退回时搜索框要跟着页面走；滑到一半又取消，也还在原处
    private func carrySearchBar() {
        let bar = search.searchBar
        guard let transitionCoordinator, navigationItem.searchController === search, bar.bounds.height > 0 else { return }
        // 取消后系统会把搜索框收起来，先不许它收
        navigationItem.hidesSearchBarWhenScrolling = false
        // iOS 26 起搜索框由导航栏画着，停在原处不动。换成贴在页面上的截图。之前的系统此时已把它移进页面，不用管，但要等到下次滚动才能放开，否则马上又收起来
        guard bar.window != nil, let copy = bar.snapshotView(afterScreenUpdates: false) else { return }
        copy.frame = bar.convert(bar.bounds, to: view)
        view.addSubview(copy)
        bar.isHidden = true
        transitionCoordinator.animate(alongsideTransition: nil) { [navigationItem] _ in
            navigationItem.hidesSearchBarWhenScrolling = true // 不放开的话，搜索框会换成玻璃样式
            bar.isHidden = false
            copy.removeFromSuperview()
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if !navigationItem.hidesSearchBarWhenScrolling { navigationItem.hidesSearchBarWhenScrolling = true }
    }

    private var showedSeconds = false

    private func reconfigure() {
        for source in [sideSource!, dataSource!] {
            var snapshot = source.snapshot()
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            source.apply(snapshot, animatingDifferences: false)
        }
    }

    func show(_ id: String?) {
        self.id = id
        selected = 0
        reload()
        // 标题先变好，再定位内容
        navigationController?.view.layoutIfNeeded()
        scrollToTop()
    }

    var card: SavedCard? { id.flatMap(store.card) }

    func updateBar() { navigationItem.rightBarButtonItem = id == nil ? nil : moreButton }

    /// 卡在别处被删，或并入了另一张。
    func cardIsGone() { (navigationController?.parent as? CardsPaneViewController)?.cardIsGone() }

    @objc private func reload() {
        FullPageScreenshot.stop()
        let card = card
        navigationItem.largeTitleDisplayMode = card == nil ? .always : .never
        wash.isHidden = card == nil
        wash.customColor = card?.color.flatMap(UIColor.init(hex:))
        updateBar()
        navigationItem.titleView = nil
        // 没有内容时不让标题单独滚动
        collectionView.isScrollEnabled = card != nil
        guard let card else {
            wallets = []
            navigationItem.searchController = nil
            for source in [sideSource!, dataSource!] { source.apply(.init(), animatingDifferences: false) }
            if id != nil { cardIsGone() }
            return
        }
        wallets = store.wallets(card)
        selected = min(selected, wallets.count - 1)
        navigationItem.title = card.name ?? wallets.first?.name.term
        if wallets.count > 1 {
            picker.removeAllSegments()
            for (index, wallet) in wallets.enumerated() {
                picker.insertSegment(withTitle: (wallet.application?.name ?? wallet.name).term, at: index, animated: false)
            }
            picker.selectedSegmentIndex = selected
            navigationItem.titleView = picker
        }
        navigationItem.searchController = wallets.contains { !$0.events.isEmpty } ? search : nil
        apply()
        if isDrawn { reconfigure() } // 备注不在条目里，改了也要重画
    }

    private func apply() {
        FullPageScreenshot.stop()
        defer { heights.update() }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        let wallet = wallets[selected]
        let words = PinyinKey.words(searched)
        var summary = snapshot
        summary.appendSections([.balance])
        summary.appendItems([.balance(Format.money(wallet.balance, currency: wallet.currency))])
        // iPhone Duo 展开时列表就在旁边，那里有了就不重复
        let pane = navigationController?.parent as? CardsPaneViewController
        if pane?.isWide != true || pane?.list.showsHint != true, let hint = LimitedParsingHint(wallet) {
            summary.appendSections([.hint])
            summary.appendItems([.hint(hint)])
        }
        if let total = wallet.monthlyTotal() {
            summary.appendSections([.total])
            summary.appendItems([.total(total)])
        }
        sideSource.apply(isSplit ? summary : snapshot, animatingDifferences: false)
        view.setNeedsLayout()
        // 余额在左栏时搜索不影响它
        wash.isHidden = !words.isEmpty && !isSplit
        noResults.isHidden = true
        if !words.isEmpty {
            let found = wallet.events.enumerated().filter { matches($0.element, words) }
            append(found.map(\.offset), of: wallet, newCount: 0, to: &snapshot)
            noResults.isHidden = !found.isEmpty
            dataSource.apply(snapshot, animatingDifferences: false)
            return
        }
        if !isSplit { snapshot = summary }
        // 全是新的或没有新的，就不用分
        let newCount = seen[wallet.application].map { seen in wallet.events.prefix { $0.date > seen }.count } ?? 0
        append(wallet.events.indices, of: wallet, newCount: newCount < wallet.events.count ? newCount : 0, to: &snapshot)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    @objc private func removeHint() {
        for source in [sideSource!, dataSource!] {
            var snapshot = source.snapshot()
            guard snapshot.sectionIdentifiers.contains(.hint) else { continue }
            snapshot.deleteSections([.hint])
            source.apply(snapshot, animatingDifferences: view.window != nil) { [weak self] in self?.view.setNeedsLayout() }
        }
    }

    /// 逐条加进快照很慢，按月一次加一组。前 `newCount` 条是新记录
    private func append(_ rows: some Sequence<Int>, of wallet: Wallet, newCount: Int, to snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>) {
        var month: DateInterval?
        var items: [Item] = []
        func flush() {
            if !items.isEmpty { snapshot.appendItems(items) }
            items = []
        }
        let indices = Array(rows)
        for (offset, index) in indices.enumerated() {
            var row = Row(wallet: selected, index: index, date: wallet.events[index].date)
            let date = wallet.events[index].date
            if month.map({ $0.start <= date && date < $0.end }) != true {
                flush()
                month = ChinaTime.calendar.dateInterval(of: .month, for: date)
                let section = Section.month(Format.month(date))
                if snapshot.sectionIdentifiers.last != section { snapshot.appendSections([section]) }
            }
            // 上面正好是这趟的出站或取消进站，就并在一起，中间核销过的也并进来。隔着月份、新记录的线或没搜到的，各自成行
            if wallet.events[index].direction == .entry, let end = wallet.events[..<index].lastIndex(where: { !$0.isMidRideCheck }), wallet.otherEnd(of: end) != nil {
                let above = items.suffix(index - end).compactMap { if case let .event(row) = $0 { row } else { nil } }
                if above.map(\.index) == Array(end..<index) {
                    for (offset, var joined) in above.enumerated() {
                        joined.joinsAbove = offset > 0
                        joined.joinsBelow = true
                        items[items.count - above.count + offset] = .event(joined)
                    }
                    row.joinsAbove = true
                }
            }
            items.append(.event(row))
            if offset + 1 == newCount, offset + 1 < indices.count {
                let nextDate = wallet.events[indices[offset + 1]].date
                if month.map({ $0.start <= nextDate && nextDate < $0.end }) == true {
                    items.append(.newAbove(isStandalone: false))
                } else {
                    flush()
                    snapshot.appendSections([.newAbove])
                    snapshot.appendItems([.newAbove(isStandalone: true)])
                }
            }
        }
        flush()
    }

    static func newest(_ snapshot: CardSnapshot) -> [Application?: Date] {
        Dictionary(CardDecoder().wallets(snapshot).compactMap { wallet in wallet.events.first.map { (wallet.application, $0.date) } }) { max($0, $1) }
    }

    // MARK: 搜索

    /// 空格隔开的每个词都要有，拼音与首字母也算
    private func matches(_ event: Event, _ words: [String]) -> Bool {
        let stop = event.stop
        let texts = [stop.station, stop.lineName, event.placeName, event.secondaryLine, event.origin?.station, event.origin?.lineName, event.operatorName, stop.kind.term, event.cityName, card?.note(event)].compactMap(\.self)
        return words.allSatisfy { word in
            if texts.contains(where: { $0.localizedStandardContains(word) }) { return true }
            guard let letters = PinyinKey.query(word) else { return false }
            // 几乎每条地铁都有「号线」，按拼音找它没有意义
            return texts.contains { !$0.hasSuffix("号线") && pinyinKey($0).matches(letters) }
        }
    }

    private func pinyinKey(_ text: String) -> PinyinKey {
        if let key = pinyin[text] { return key }
        let key = PinyinKey(text)
        pinyin[text] = key
        return key
    }

    func updateSearchResults(for searchController: UISearchController) {
        // 点开结果再回来也会走到这里，字没变就留在原处
        let text = search.isActive ? search.searchBar.text ?? "" : ""
        guard !wallets.isEmpty, text != searched else { return }
        searched = text
        apply()
        scrollToTop()
    }

    // MARK: 菜单

    private func menuItems() -> [UIMenuElement] {
        guard let id else { return [] }
        let isPinned = card?.isPinned == true
        let pin = UIAction(title: isPinned ? String(localized: "取消置顶") : String(localized: "置顶"),
                           image: UIImage(systemName: isPinned ? "pin.slash" : "pin")) { [unowned self] _ in
            do { try store.setPinned(id, !isPinned) } catch { present(error: error.localizedDescription, title: String(localized: "未能保存")) }
        }
        let rename = UIAction(title: String(localized: "重命名"), image: UIImage(systemName: "pencil")) { [unowned self] _ in
            self.rename(id, placeholder: wallets.first?.name.term, in: store)
        }
        let color = UIAction(title: String(localized: "主题色"), image: UIImage(systemName: "paintpalette")) { [unowned self] _ in
            present(CardColorViewController.sheet(for: id, in: store) { popover in
                popover.barButtonItem = navigationItem.rightBarButtonItem
            }, animated: true)
        }
        // 调试用，直接给存着的 JSON
        let export = UIAction(title: String(localized: "导出原始数据"), image: UIImage(systemName: "square.and.arrow.up")) { [unowned self] _ in
            let sheet = UIActivityViewController(activityItems: [store.file(id)], applicationActivities: nil)
            sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            present(sheet, animated: true)
        }
        let delete = UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"), attributes: .destructive) { [unowned self] _ in
            confirmDelete(id, in: store)
        }
        return [
            UIMenu(options: .displayInline, children: [pin, rename, color]),
            UIMenu(options: .displayInline, children: [export]),
            UIMenu(options: .displayInline, children: [delete]),
        ]
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        switch source(of: collectionView).itemIdentifier(for: indexPath) {
        case .event, .total: true
        default: false
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch source(of: collectionView).itemIdentifier(for: indexPath) {
        case let .event(row):
            navigationController?.pushViewController(EventViewController(wallets[row.wallet], row.index, card: card, store: id == nil ? nil : store), animated: true)
        case let .total(total): navigationController?.pushViewController(MonthlyTotalViewController(total), animated: true)
        default: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let id, case let .event(row) = indexPaths.first.flatMap(source(of: collectionView).itemIdentifier) else { return nil }
        let event = wallets[row.wallet].events[row.index]
        let title = card?.note(event) == nil ? String(localized: "添加备注") : String(localized: "编辑备注")
        return UIContextMenuConfiguration(actionProvider: { [unowned self] _ in
            UIMenu(children: [UIAction(title: title, image: UIImage(systemName: "pencil")) { [unowned self] _ in present(NoteViewController.sheet(event, of: id, in: store), animated: true) }])
        })
    }
}

private final class BalanceCell: UICollectionViewListCell {
    private let balance = UILabel()
    private var showInfo: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        let caption = UILabel()
        caption.text = String(localized: "余额")
        caption.font = .preferredFont(forTextStyle: .subheadline)
        caption.textColor = .secondaryLabel
        balance.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .rounded(52, weight: .semibold))
        balance.adjustsFontSizeToFitWidth = true
        balance.minimumScaleFactor = 0.5
        var configuration = if #available(iOS 26, *) { UIButton.Configuration.glass() } else { UIButton.Configuration.gray() }
        configuration.title = String(localized: "卡片信息")
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .capsule
        configuration.titleLineBreakMode = .byTruncatingTail
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.showInfo() })
        // 改了系统字号，按钮不会自己重算宽度
        button.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: UIButton, _) in button.invalidateIntrinsicContentSize() }
        for label in [caption, balance] { label.adjustsFontForContentSizeCategory = true }
        let stack = UIStackView(arrangedSubviews: [caption, balance, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.setCustomSpacing(12, after: balance)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, showInfo: @escaping () -> Void) {
        balance.text = text
        self.showInfo = showInfo
    }
}

/// 代替新旧记录之间的分隔线，线中间写着「以上为新记录」。
private final class NewAboveCell: UICollectionViewListCell {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let label = UILabel()
        label.text = String(localized: "以上为新记录")
        label.font = .preferredFont(forTextStyle: .caption2)
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        let lines = (0..<2).map { _ in
            let line = UIView()
            line.backgroundColor = .separator
            line.heightAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)).isActive = true
            return line
        }
        let stack = UIStackView(arrangedSubviews: [lines[0], label, lines[1]])
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        // 行高只比字高一点；比系统给的初始行高小，所以不能是必须
        let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            lines[0].widthAnchor.constraint(equalTo: lines[1].widthAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(isStandalone: Bool) {
        backgroundConfiguration = isStandalone ? .clear() : .listCell()
    }
}

/// 左边是站点与时间；右边是收支，和这笔之后的余额。
/// 位置自己算，不用自动布局：打开一张卡要当场排出一屏，用约束时光这些行就占去大半时间
final class EventCell: UICollectionViewListCell {
    private let title = UILabel()
    private let time = UILabel()
    private let direction = BadgeView.small()
    private let line = LineBadges(font: .digits(.footnote), badge: BadgeView.small)
    private let remark = UILabel()
    private let amount = UILabel()
    private let balance = UILabel()
    private let icon = UIImageView()
    private var iconStop: Stop?
    /// `remark` 里必须完整显示的部分：第几站、城市与换乘。备注可以截断
    private var place = ""
    /// 各部分单独一行时的大小，换了内容或字号才重量
    private var sizes: Sizes?
    private var (joinsAbove, joinsBelow) = (false, false)
    /// 标题是「起点 → 终点」，以及是不是已经拆成两行
    private var (isPair, isSplit) = (false, false)
    /// 从车站点开的，标题的全文与把那一站写成「本站」的写法。一行放不下全文才用后者
    private var titles: (full: Title, short: Title)?
    private var isShort = false

    private struct Title { var text: String; var names: [LocalizedName]; var keepsLastWords: Bool }

    private static let separator = Locale.app.language.languageCode == .chinese ? "  " : ", "

    private struct Sizes { var title, shortTitle, time, direction, line, remark, amount, balance: CGSize; var place: CGFloat }
    private enum Metrics {
        /// 同一趟的两条之间窄些。中文字少，行与行之间不用另外放宽
        static let (vertical, joined): (CGFloat, CGFloat) = (Locale.app.language.languageCode == .chinese ? 13 : 17, 6)
        /// 图标占的宽，与它到文字的空
        static let (icon, iconGap): (CGFloat, CGFloat) = (36, 8)
        static let (line, gap, trailing): (CGFloat, CGFloat, CGFloat) = (4, 6, 8)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.font = .preferredFont(forTextStyle: .headline)
        title.numberOfLines = 0
        title.lineBreakStrategy = [] // 与 lastLineWidth 的折法一致
        amount.font = .digits(.headline, weight: .semibold)
        for label in [time, remark, balance] {
            label.font = .digits(.footnote)
            label.textColor = .secondaryLabel
        }
        for label in [title, time, remark, amount, balance] {
            label.adjustsFontForContentSizeCategory = true
            contentView.addSubview(label)
        }
        contentView.addSubview(direction)
        contentView.addSubview(line)
        contentView.addSubview(icon)
        // 线从图标画到金额，左右留一样的空：同一趟的两条之间不画线，连图标一起隔开才看得出一趟到哪里为止
        separatorLayoutGuide.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor).isActive = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: EventCell, _) in
            cell.showIcon()
            cell.resize()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func measure() -> Sizes {
        if let sizes { return sizes }
        func size(_ label: UILabel) -> CGSize { label.isHidden || label.text?.isEmpty ?? true ? .zero : label.intrinsicContentSize }
        func titleSize() -> CGSize { title.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)) }
        if isSplit { splitPair(false) } // 先按一行量
        var short = CGSize.zero
        if titles != nil {
            showTitle(short: true)
            short = titleSize()
            showTitle(short: false)
        }
        let sizes = Sizes(title: titleSize(), shortTitle: short, time: size(time), direction: direction.isHidden ? .zero : direction.size, line: line.size, remark: size(remark), amount: size(amount), balance: size(balance), place: place.isEmpty ? 0 : (place as NSString).size(withAttributes: [.font: remark.font!]).width.rounded(.up))
        self.sizes = sizes
        return sizes
    }

    private func showTitle(short: Bool) {
        guard let titles else { return }
        isShort = short
        let new = short ? titles.short : titles.full
        title.show(new.text, names: new.names)
        if new.keepsLastWords { keepLastWords() }
    }

    /// 两头的站名一行放不下时各起一行，箭头留在起点后面。各自最后两个词也连着
    private func splitPair(_ splits: Bool) {
        isSplit = splits
        guard let text = title.attributedText.map(NSMutableAttributedString.init(attributedString:)) else { return }
        func replace(_ range: NSRange, _ character: String) {
            if range.location != NSNotFound { text.replaceCharacters(in: range, with: character) }
        }
        let all = NSRange(location: 0, length: text.length)
        if splits {
            // 两站之间比站名自己折行处宽一点，看得出从哪里分开
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = Metrics.line
            style.lineBreakStrategy = []
            text.addAttribute(.paragraphStyle, value: style, range: all)
            let string = text.string as NSString
            let arrow = string.range(of: " → ")
            guard arrow.location != NSNotFound else { return }
            replace(NSRange(location: arrow.location, length: 1), "\u{A0}")
            replace(NSRange(location: NSMaxRange(arrow) - 1, length: 1), "\n")
            if !traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                replace(string.range(of: " ", options: .backwards, range: NSRange(location: 0, length: arrow.location)), "\u{A0}")
                replace(string.range(of: " ", options: .backwards, range: NSRange(location: NSMaxRange(arrow), length: string.length - NSMaxRange(arrow))), "\u{A0}")
            }
        } else {
            text.removeAttribute(.paragraphStyle, range: all)
            for (index, character) in Array(text.string.utf16).enumerated() where character == 0xA0 || character == 0x0A {
                replace(NSRange(location: index, length: 1), " ")
            }
        }
        title.attributedText = text
    }

    /// 最后两个词连着，折行时不把一个词单独甩到下一行，如 North Square。字特别大时一行未必放得下两个词，不连
    private func keepLastWords() {
        if !traitCollection.preferredContentSizeCategory.isAccessibilityCategory { title.keepLastWords() }
    }

    /// 站名按这个宽度折行后，最后一行有多宽。只有放不下的站名才用得到
    private func lastLineWidth(_ width: CGFloat) -> CGFloat {
        guard let text = title.text, width > 0 else { return 0 }
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: title.font!]))
        let length = (text as NSString).length
        var start = 0
        while true {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, width))
            guard start + count >= length else { start += count; continue }
            return CTLineGetTypographicBounds(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length - start)), nil, nil, nil).rounded(.up)
        }
    }

    /// 站名与线路都不折行时的行高，要与 `arrange` 排出来的一样
    static func plainHeight(scale: CGFloat, joinsAbove: Bool = false, joinsBelow: Bool = false) -> CGFloat {
        let scale = max(scale, 1)
        func line(_ font: UIFont) -> CGFloat { (font.lineHeight * scale).rounded(.up) / scale }
        let text = line(.preferredFont(forTextStyle: .headline)) + Metrics.line + line(.digits(.footnote))
        let height = (joinsAbove ? Metrics.joined : Metrics.vertical) + text + (joinsBelow ? Metrics.joined : Metrics.vertical)
        return (height * scale).rounded(.up) / scale
    }

    /// 排好各部分，返回行高。只量高度时不动它们
    @discardableResult
    private func arrange(width: CGFloat, moves: Bool) -> CGFloat {
        let sizes = measure()
        let margins = contentView.layoutMargins
        let (left, right) = (margins.left + Metrics.icon + Metrics.iconGap, width - margins.right)
        let (above, below) = (joinsAbove ? Metrics.joined : Metrics.vertical, joinsBelow ? Metrics.joined : Metrics.vertical)
        let scale = max(traitCollection.displayScale, 1)
        func place(_ view: UIView, _ x: CGFloat, _ y: CGFloat, _ size: CGSize) {
            if moves { view.frame = CGRect(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale, width: size.width, height: size.height) }
        }

        // 进出站跟在站名后面，下面一行就放得下线路与城市。站名折了行就跟在最后一行后面
        let badge = direction.isHidden ? 0 : Metrics.gap + sizes.direction.width
        let titleWidth = max(0, right - (sizes.amount.width > 0 ? sizes.amount.width + Metrics.trailing : 0) - left)
        let overflows = sizes.title.width > titleWidth
        if titles != nil {
            if isShort != overflows { showTitle(short: overflows) }
        } else if isPair, isSplit != overflows {
            splitPair(!isSplit)
        }
        var titleSize = isShort ? sizes.shortTitle : sizes.title
        var last = titleSize.width
        if titleSize.width + badge > titleWidth {
            last = badge > 0 ? lastLineWidth(titleWidth) : 0
            // 最后一行也放不下时，整个站名让出标签的宽
            let width = last + badge > titleWidth ? titleWidth - badge : titleWidth
            if width < titleWidth { last = lastLineWidth(width) }
            titleSize = CGSize(width: width, height: title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        place(title, left, above, titleSize)
        place(direction, left + last + Metrics.gap, above + titleSize.height - title.font.lineHeight + (title.font.lineHeight - sizes.direction.height) / 2, sizes.direction)
        // 与标题第一行、时间各在同一条基线上
        place(amount, right - sizes.amount.width, above + title.font.ascender - amount.font.ascender, sizes.amount)

        // 线路等放得下就接在时间后面，放不下另起一行
        let details = [sizes.line.width, sizes.place].filter { $0 > 0 }
        let needed = details.reduce(sizes.time.width) { $0 + Metrics.gap + $1 } + Metrics.trailing + sizes.balance.width
        let wraps = !details.isEmpty && needed > right - left
        let top = above + titleSize.height + Metrics.line
        let tagsHeight = max(sizes.line.height, sizes.remark.height)
        let firstHeight = wraps ? sizes.time.height : max(sizes.time.height, tagsHeight)
        let timeTop = top + (firstHeight - sizes.time.height) / 2
        place(time, left, timeTop, sizes.time)
        place(balance, right - sizes.balance.width, timeTop + time.font.ascender - balance.font.ascender, sizes.balance)
        let x = wraps ? left : left + sizes.time.width + Metrics.gap
        let tagsTop = wraps ? top + firstHeight + Metrics.line : top
        let rowHeight = wraps ? tagsHeight : firstHeight
        let end = wraps ? right : right - sizes.balance.width - Metrics.trailing
        place(line, x, tagsTop + (rowHeight - sizes.line.height) / 2, CGSize(width: max(0, min(sizes.line.width, end - x)), height: sizes.line.height))
        let remarkX = sizes.line.width > 0 ? x + sizes.line.width + Metrics.gap : x
        place(remark, remarkX, tagsTop + (rowHeight - sizes.remark.height) / 2, CGSize(width: max(0, min(sizes.remark.width, end - remarkX)), height: sizes.remark.height))

        let height = (wraps ? tagsTop + tagsHeight : top + firstHeight) + below
        // 图标上沿与标题第一行的字齐平
        if let size = icon.image?.size {
            place(icon, margins.left + (Metrics.icon - size.width) / 2, above + title.font.ascender - title.font.capHeight, size)
        }
        return (height * scale).rounded(.up) / scale
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        arrange(width: contentView.bounds.width, moves: true)
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        attributes.size.height = arrange(width: attributes.size.width, moves: false)
        return attributes
    }

    /// `end` 是同一趟的另一头，线路不同时两头都写
    func show(_ event: Event, to end: Event? = nil, currency: String, isMixed: Bool = false, showsCity: Bool, isTransfer: Bool, note: String?, hidesLine: Bool = false, joinsAbove: Bool = false, joinsBelow: Bool = false) {
        let stop = event.stop
        (self.joinsAbove, self.joinsBelow) = (joinsAbove, joinsBelow)
        iconStop = joinsAbove ? nil : stop // 一趟只画一个
        showIcon()

        (isPair, isSplit) = (false, false)
        (titles, isShort) = (nil, false)
        title.show(event.placeName, names: event.placeNames)
        keepLastWords()
        let city = showsCity ? event.shortCityName : nil
        // 备注就是站名时不重复
        let note = note == stop.station ? nil : note?.split(whereSeparator: \.isNewline).joined(separator: " ")
        time.text = Format.recent(event)
        direction.isHidden = event.direction == nil
        direction.show(event)
        let stops = [event.origin, stop, end?.stop].compactMap(\.self)
        line.show(hidesLine ? [] : stops)
        var lines = hidesLine ? nil : event.secondaryLine
        if let first = lines, let last = end?.secondaryLine, first != last { lines = "\(first) → \(last)" }
        place = [line.isHidden ? lines : nil, city, isTransfer && event.amount > 0 ? Format.noCharge(isTransfer: true) : nil].compactMap(\.self).joined(separator: Self.separator)
        remark.show([place, note ?? ""].filter { !$0.isEmpty }.joined(separator: Self.separator), names: line.isHidden ? stops.compactMap(\.localizedSecondaryLine) : [])
        remark.isHidden = remark.text?.isEmpty ?? true
        // 后面有备注时，至少留出省略号的位置
        if note != nil { place += Self.separator + "…" }

        // 进站、取消进站、核销与清零本来就不扣费，不必每条都写
        amount.text = [.entry, .cancelledEntry, .businessCheck, .monthlyReset].contains(event.direction) && event.amount == 0 ? nil : Format.change(event, currency: currency, isMixed: isMixed, isTransfer: isTransfer)
        amount.textColor = event.isTopUp ? .systemGreen : event.amount == 0 ? .secondaryLabel : .label
        amount.font = event.amount == 0 ? .preferredFont(forTextStyle: .subheadline) : .digits(.headline, weight: .semibold)
        balance.text = event.balance.map { String(localized: "余额 \(Format.number($0, currency: currency))") }
        resize()
        accessibilityLabel = [event.placeName, time.text, event.directionName, hidesLine ? event.secondaryLine : line.text, remark.text, amount.text, balance.text].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func showIcon() {
        icon.image = iconStop?.icon(width: min(Metrics.icon, UIFontMetrics(forTextStyle: .title1).scaledValue(for: 34, compatibleWith: traitCollection).rounded()))
    }

    private func resize() {
        sizes = nil
        setNeedsLayout()
    }

    /// 图标跟这一页的车站走。一行写不下两头的站名时，这一站写成「本站」。日本的一条里就有进站与出站；没有另一头的照原样
    private func showOtherEnd(of trip: Trip, from station: RideStatistics.Rank) {
        let (start, end) = (trip.end == nil ? trip.start.origin : trip.start.stop, trip.last.stop)
        guard let start, start.title != end.title else { return }
        func name(_ stop: Stop) -> String { stop.station.isEmpty ? String(localized: "未知车站") : stop.stationName }
        let text: String, other: Stop
        if station.isStation(start) {
            (text, other) = (String(localized: "本站 → \(name(end))"), end)
        } else if station.isStation(end) {
            (text, other) = (String(localized: "\(name(start)) → 本站"), start)
        } else { return }
        iconStop = other == end ? start : end
        showIcon()
        // 「→ 本站」跟着站名走，不单独折到下一行
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titles = (Title(text: title.text ?? "", names: [start, end].compactMap(\.localizedName), keepsLastWords: false),
                  Title(text: isLarge || other == end ? text : text.replacing(" → ", with: "\u{A0}→\u{A0}"), names: [other].compactMap(\.localizedName), keepsLastWords: other == end))
        resize()
    }

    /// 一趟一行：标题是两头的站，余额的位置写用时。给了 `station` 的，标题写不下时把这一站写成「本站」
    func show(_ trip: Trip, currency: String, isMixed: Bool, showsCity: Bool, isTransfer: Bool, note: String?, station: RideStatistics.Rank? = nil) {
        var event = trip.start
        event.amount = trip.amount
        if trip.end != nil { event.direction = nil }
        event.balance = nil
        show(event, to: trip.end, currency: currency, isMixed: isMixed, showsCity: showsCity, isTransfer: isTransfer, note: note)
        defer { if let station { showOtherEnd(of: trip, from: station) } }
        guard let end = trip.end else { return }
        if end.stop.title != event.stop.title {
            title.show("\(event.stop.name) → \(end.stop.name)", names: [event.stop, end.stop].compactMap(\.localizedName))
            isPair = true
        }
        balance.text = Format.duration(from: trip.date, to: end.date)
        resize()
        accessibilityLabel = [title.text, time.text, line.text, remark.text, amount.text, balance.text].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
