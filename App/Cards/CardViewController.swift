import TransitKit
import UIKit

class CardViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating {
    private enum Section: Hashable { case balance, total, month(String) }
    private enum Item: Hashable { case balance(String), total(MonthlyTotal), event(Int, Event), newAbove }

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
    private var isSplit = false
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
        moreButton.accessibilityLabel = "更多"
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "车站、线路、城市或备注"
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true

        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: CardStore.didChange, object: store)
        #if ONLINE_DATA
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: DataUpdater.didInstall, object: nil)
        #endif
        reload()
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
            let isLine = source.itemIdentifier(for: indexPath) == .newAbove
            if isLine { separator.topSeparatorVisibility = .hidden }
            if isLine || source.itemIdentifier(for: IndexPath(item: indexPath.item + 1, section: indexPath.section)) == .newAbove {
                separator.bottomSeparatorVisibility = .hidden
            }
            return separator
        }
        let layout = UICollectionViewCompositionalLayout { index, environment in
            var list = list
            let isBalance = find(weakView)?.sectionIdentifier(for: index) == .balance
            if isBalance {
                list.headerMode = .none
                list.showsSeparators = false
            }
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            // 默认的顶部间距随大标题变化，读到卡、标题变小后会跳一下
            if isBalance { section.contentInsets.top = 0 }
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
        let event = UICollectionView.CellRegistration<EventCell, (index: Int, event: Event)> { [unowned self] cell, _, item in
            let (index, event) = item
            let wallet = wallets[selected]
            // 只在外地标城市
            cell.show(event, currency: wallet.currency, showsCity: event.stop.city != wallet.info?.city || event.chongqingArea != nil,
                      isTransfer: wallet.transfer(of: index) != nil, note: card?.note(event))
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { view, _, indexPath in
            var content = UIListContentConfiguration.header()
            switch find(weakView)?.sectionIdentifier(for: indexPath.section) {
            case let .month(name): content.text = name
            case .total: content.text = "本月累计"
            default: break
            }
            view.contentConfiguration = content
        }
        let total = UICollectionView.CellRegistration<UICollectionViewListCell, MonthlyTotal> { cell, _, total in
            var content = UIListContentConfiguration.cell()
            content.text = total.discount.name
            content.secondaryText = Format.nextTier(total)
            content.secondaryTextProperties.font = .digits(.footnote)
            content.secondaryTextProperties.color = .secondaryLabel
            content.textToSecondaryTextVerticalPadding = 2
            cell.contentConfiguration = content
            cell.accessibilityValue = Format.total(total)
            cell.accessories = [.label(text: Format.total(total), options: .init(tintColor: .secondaryLabel, font: .digits(.body))), .disclosureIndicator()]
        }
        let newAbove = UICollectionView.CellRegistration<NewAboveCell, Void> { _, _, _ in }
        source = .init(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case let .balance(value): collectionView.dequeueConfiguredReusableCell(using: balance, for: indexPath, item: value)
            case let .total(value): collectionView.dequeueConfiguredReusableCell(using: total, for: indexPath, item: value)
            case let .event(index, value): collectionView.dequeueConfiguredReusableCell(using: event, for: indexPath, item: (index, value))
            case .newAbove: collectionView.dequeueConfiguredReusableCell(using: newAbove, for: indexPath, item: ())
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
            isSplit = view.fitsColumns
            width = view.bounds.width
            side.isHidden = !isSplit
            collectionView.frame = isSplit ? right : view.bounds
            if !wallets.isEmpty { apply() }
            for source in [sideSource!, dataSource!] { source.applySnapshotUsingReloadData(source.snapshot()) }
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
            wallet: wallet, name: card?.name, readAt: card?.snapshot.readAt, files: files,
            rename: id.map { id in { [store] in try store.rename(id, to: $0) } }), animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reconfigure() // 显示设置可能改过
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
        let card = card
        navigationItem.largeTitleDisplayMode = card == nil ? .always : .never
        wash.isHidden = card == nil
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
        wallets = CardDecoder().wallets(card.snapshot)
        selected = min(selected, wallets.count - 1)
        navigationItem.title = card.name ?? wallets.first?.name
        if wallets.count > 1 {
            picker.removeAllSegments()
            for (index, wallet) in wallets.enumerated() {
                picker.insertSegment(withTitle: wallet.application?.name ?? wallet.name, at: index, animated: false)
            }
            picker.selectedSegmentIndex = selected
            navigationItem.titleView = picker
        }
        navigationItem.searchController = wallets.contains { !$0.events.isEmpty } ? search : nil
        apply()
        reconfigure() // 备注不在条目里，改了也要重画
    }

    private func apply() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        let wallet = wallets[selected]
        let words = PinyinKey.words(searched)
        var summary = snapshot
        summary.appendSections([.balance])
        summary.appendItems([.balance(Format.money(wallet.balance, currency: wallet.currency))])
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
            for (index, event) in found { append(event, index, to: &snapshot) }
            noResults.isHidden = !found.isEmpty
            dataSource.apply(snapshot, animatingDifferences: false)
            return
        }
        if !isSplit { snapshot = summary }
        // 全是新的或没有新的，就不用分
        let newCount = seen[wallet.application].map { seen in wallet.events.prefix { $0.date > seen }.count } ?? 0
        for (index, event) in wallet.events.enumerated() {
            append(event, index, to: &snapshot)
            if index + 1 == newCount, newCount < wallet.events.count { snapshot.appendItems([.newAbove]) }
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func append(_ event: Event, _ index: Int, to snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>) {
        let section = Section.month(Format.month(event.date))
        if snapshot.sectionIdentifiers.last != section { snapshot.appendSections([section]) }
        snapshot.appendItems([.event(index, event)])
    }

    static func newest(_ snapshot: CardSnapshot) -> [Application?: Date] {
        Dictionary(CardDecoder().wallets(snapshot).compactMap { wallet in wallet.events.first.map { (wallet.application, $0.date) } }) { max($0, $1) }
    }

    // MARK: 搜索

    /// 空格隔开的每个词都要有，拼音与首字母也算
    private func matches(_ event: Event, _ words: [String]) -> Bool {
        let stop = event.stop
        let texts = [stop.station, stop.lineName, stop.kind, event.cityName, card?.note(event)].compactMap(\.self)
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
        var info: [UIMenuElement] = []
        info.append(UIAction(title: "导出原始数据", image: UIImage(systemName: "square.and.arrow.up")) { [unowned self] _ in
            let sheet = UIActivityViewController(activityItems: [store.file(id)], applicationActivities: nil)
            sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            present(sheet, animated: true)
        })
        let delete = UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [unowned self] _ in
            confirmDelete(id, in: store)
        }
        return [
            UIMenu(options: .displayInline, children: info),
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
        case let .event(index, _):
            navigationController?.pushViewController(EventViewController(wallets[selected], index, card: card, store: id == nil ? nil : store), animated: true)
        case let .total(total): navigationController?.pushViewController(MonthlyTotalViewController(total), animated: true)
        default: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let id, case let .event(_, event) = indexPaths.first.flatMap(source(of: collectionView).itemIdentifier) else { return nil }
        let title = card?.note(event) == nil ? "添加备注" : "编辑备注"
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
        caption.text = "余额"
        caption.font = .preferredFont(forTextStyle: .subheadline)
        caption.textColor = .secondaryLabel
        balance.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .rounded(52, weight: .semibold))
        balance.adjustsFontSizeToFitWidth = true
        balance.minimumScaleFactor = 0.5
        var configuration = if #available(iOS 26, *) { UIButton.Configuration.glass() } else { UIButton.Configuration.gray() }
        configuration.title = "卡片信息"
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.showInfo() })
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
        label.text = "以上为新记录"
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
}

/// 左边是站点与时间；右边两行始终都在：收支，和这笔之后的余额。
final class EventCell: UICollectionViewListCell {
    private let title = UILabel()
    private let time = UILabel()
    private let direction = BadgeView.small()
    private let remark = UILabel()
    private let amount = UILabel()
    private let balance = UILabel()
    private let emoji = UILabel()
    /// 进出站与线路。放得下时接在时间后面，放不下就另起一行
    private let tags = UIStackView()
    private let detail = UIStackView()
    private lazy var besideBalance = detail.trailingAnchor.constraint(lessThanOrEqualTo: balance.leadingAnchor, constant: -8)
    /// 必须完整显示的部分：线路、城市与换乘。备注可以截断
    private var place = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        emoji.font = .preferredFont(forTextStyle: .title1)
        emoji.adjustsFontForContentSizeCategory = true
        title.font = .preferredFont(forTextStyle: .headline)
        title.numberOfLines = 0
        remark.numberOfLines = 1
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        tags.addArrangedSubview(direction)
        tags.addArrangedSubview(remark)
        tags.spacing = 6
        tags.alignment = .center
        detail.addArrangedSubview(time)
        detail.addArrangedSubview(tags)
        detail.spacing = 6
        detail.alignment = .center
        detail.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(detail)
        amount.font = .digits(.headline, weight: .semibold)
        for label in [time, remark, balance] {
            label.font = .digits(.footnote)
            label.textColor = .secondaryLabel
        }
        for label in [title, time, remark, amount, balance] { label.adjustsFontForContentSizeCategory = true }
        for label in [title, amount, balance] {
            label.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(label)
        }
        for label in [amount, balance] {
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let margins = contentView.layoutMarginsGuide
        let bottom = detail.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -13)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 13),
            title.leadingAnchor.constraint(equalTo: margins.leadingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: amount.leadingAnchor, constant: -8),
            amount.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            amount.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: margins.trailingAnchor),
            time.trailingAnchor.constraint(lessThanOrEqualTo: balance.leadingAnchor, constant: -8),
            besideBalance,
            balance.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            balance.firstBaselineAnchor.constraint(equalTo: time.firstBaselineAnchor),
            bottom,
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        ])
        accessories = [.customView(configuration: .init(customView: emoji, placement: .leading(), reservedLayoutWidth: .custom(36)))]
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 量高度之前先按这次的宽度决定分不分行
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        bounds.size.width = attributes.size.width
        layoutIfNeeded()
        let available = contentView.layoutMarginsGuide.layoutFrame.width - 8
        var widths = [time.intrinsicContentSize.width]
        if !direction.isHidden { widths.append(direction.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width) }
        if !place.isEmpty { widths.append((place as NSString).size(withAttributes: [.font: remark.font!]).width.rounded(.up)) }
        let needed = widths.reduce(0, +) + CGFloat(widths.count - 1) * 6 + 8 + balance.intrinsicContentSize.width
        let wraps = !tags.isHidden && needed > available
        if wraps != (detail.axis == .vertical) {
            besideBalance.isActive = !wraps
            detail.axis = wraps ? .vertical : .horizontal
            detail.alignment = wraps ? .leading : .center
            detail.spacing = wraps ? 4 : 6
        }
        return super.preferredLayoutAttributesFitting(attributes)
    }

    func show(_ event: Event, currency: String, showsCity: Bool, isTransfer: Bool, note: String?) {
        let stop = event.stop
        emoji.text = stop.emoji

        title.text = stop.title
        let city = showsCity ? event.cityName : nil
        // 备注就是站名时不重复
        let note = note == stop.station ? nil : note?.split(whereSeparator: \.isNewline).joined(separator: " ")
        time.text = Format.recent(event.date)
        direction.isHidden = event.direction == nil
        if let way = event.direction { direction.show(way) }
        place = [stop.secondaryLine, city, isTransfer && event.amount > 0 ? Format.noCharge(isTransfer: true) : nil].compactMap(\.self).joined(separator: "  ")
        remark.text = [place, note ?? ""].filter { !$0.isEmpty }.joined(separator: "  ")
        remark.isHidden = remark.text?.isEmpty ?? true
        // 后面有备注时，至少留出省略号的位置
        if note != nil { place += "  …" }
        tags.isHidden = direction.isHidden && remark.isHidden

        amount.text = Format.change(event, currency: currency, isTransfer: isTransfer)
        amount.textColor = event.isTopUp ? .systemGreen : event.amount == 0 ? .secondaryLabel : .label
        amount.font = event.amount == 0 ? .preferredFont(forTextStyle: .subheadline) : .digits(.headline, weight: .semibold)
        balance.text = event.balance.map { "余额 " + Format.number($0, currency: currency) }
        accessibilityLabel = [stop.title, time.text, event.direction?.name, remark.text, amount.text, balance.text].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// 一趟一行：标题是两头的站，余额的位置写用时
    func show(_ trip: Trip, currency: String, showsCity: Bool, isTransfer: Bool, note: String?) {
        var event = trip.start
        event.amount = trip.amount
        if trip.end != nil { event.direction = nil }
        event.balance = nil
        // 线路两头都写，下面自己拼
        show(event, currency: currency, showsCity: showsCity, isTransfer: isTransfer, note: note)
        guard let end = trip.end else { return }
        if end.stop.title != event.stop.title { title.text = "\(event.stop.title) → \(end.stop.title)" }
        if let line = end.stop.secondaryLine, let first = event.stop.secondaryLine, line != first {
            place = place.replacing(first, with: "\(first) → \(line)", maxReplacements: 1)
            remark.text = remark.text?.replacing(first, with: "\(first) → \(line)", maxReplacements: 1)
        }
        balance.text = Format.duration(from: trip.date, to: end.date)
        accessibilityLabel = [title.text, time.text, remark.text, amount.text, balance.text].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
