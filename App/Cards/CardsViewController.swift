import TransitKit
import UIKit

/// 首页：存过的卡，置顶的单独一组，按城市排序时一城一组，底部是读卡按钮。
final class CardsViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Hashable {
        case pinned, all, city(String?)

        var title: String {
            switch self {
            case .pinned: "置顶"
            case .all: ""
            case let .city(name): name ?? "其他"
            }
        }
    }

    /// 置顶与否算两个条目：换组时旧行收起、新行出现。只移动的话，左滑还没收回的那一行会飞错地方。
    private struct Item: Hashable {
        var id: String
        var isPinned: Bool
    }

    private let store: CardStore
    private var decoder = CardDecoder()
    private let scanner = CardScanner()
    /// iPhone Duo 是否展开，展开后贴卡的位置不同
    private var isUnfolded = false { didSet { hint?.isUnfolded = isUnfolded } }
    private weak var hint: PlacementHintView?
    private lazy var scanButton = UIButton(configuration: Self.scanConfiguration, primaryAction: UIAction { [weak self] _ in self?.scan() })
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    /// 够宽时卡片排成两列。没有左滑，长按菜单里都有
    private var isGrid = false
    /// 旋转前停在最上面，转完也停在最上面
    private var wasAtTop = true
    /// 只在卡片变动后重算
    private var summaries: [String: (card: SavedCard, summary: CardSummary)] = [:]
    private lazy var orderButton: UIBarButtonItem = {
        let button = UIBarButtonItem(image: UIImage(systemName: "arrow.up.arrow.down"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.orderMenu() ?? []) },
        ]))
        button.accessibilityLabel = "排序"
        return button
    }()

    init(store: CardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = "卡片"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        collectionView.softenEdges()
        view.addSubview(collectionView)

        let cell = UICollectionView.CellRegistration<CardCell, Item> { [unowned self] cell, _, item in
            if let summary = summaries[item.id]?.summary { cell.show(summary) }
        }
        // 分两列时不是列表，圆角底和边距要自己给
        let tile = UICollectionView.CellRegistration<CardCell, Item> { [unowned self] cell, _, item in
            if let summary = summaries[item.id]?.summary { cell.show(summary) }
            cell.contentView.directionalLayoutMargins = .init(top: 0, leading: 20, bottom: 0, trailing: 20)
            // 与系统列表的圆角一致
            cell.cornerRadius = if #available(iOS 26, *) { 26 } else { 10 }
        }
        dataSource = .init(collectionView: collectionView) { [unowned self] collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: isGrid ? tile : cell, for: indexPath, item: item)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [unowned self] view, _, indexPath in
            var content = UIListContentConfiguration.header()
            content.text = dataSource.sectionIdentifier(for: indexPath.section)?.title
            view.contentConfiguration = content
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }

        scanButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scanButton)
        NSLayoutConstraint.activate([
            scanButton.centerXAnchor.constraint(equalTo: view.layoutMarginsGuide.centerXAnchor),
            scanButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
        // 列表滚到按钮下面时渐隐
        if #available(iOS 26, *) {
            let edge = UIScrollEdgeElementContainerInteraction()
            edge.scrollView = collectionView
            edge.edge = .bottom
            scanButton.addInteraction(edge)
        }

        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: CardStore.didChange, object: store)
        #if ONLINE_DATA
        NotificationCenter.default.addObserver(self, selector: #selector(dataDidChange), name: DataUpdater.didInstall, object: nil)
        #endif
        if #available(iOS 27.1, *) {
            view.addInteraction(UIHingeInteraction { [weak self] _, update in
                self?.isUnfolded = update.hinge.map { $0.status == .partiallyOpen || $0.status == .fullyOpen } ?? false
            })
        }
        reload()
    }

    #if ONLINE_DATA
    /// 换了站点数据，全部重算
    @objc private func dataDidChange() {
        decoder = CardDecoder()
        summaries = [:]
        reload()
    }
    #endif

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload() // 「今天」「昨天」会过期
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if DEBUG
        _ = demoOnce
        #endif
        if store.failedFiles > 0, !didReportFailures {
            didReportFailures = true
            present(error: "\(store.failedFiles) 个文件无法读取，未作改动", title: "有卡片没能打开")
        }
    }
    private var didReportFailures = false

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        wasAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
        super.viewWillTransition(to: size, with: coordinator)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if isGrid != view.fitsColumns {
            isGrid.toggle()
            collectionView.setCollectionViewLayout(layout(), animated: false)
            dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
            highlight()
            if wasAtTop {
                collectionView.layoutIfNeeded()
                collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
            }
        }
        let bottom = buttonClearance
        collectionView.contentInset.bottom = bottom
        collectionView.verticalScrollIndicatorInsets.bottom = bottom
    }

    /// 读卡按钮连同上下间距的高度
    var buttonClearance: CGFloat { scanButton.bounds.height + 24 }

    // MARK: 置顶与排序

    private func isPinned(_ id: String) -> Bool { store.card(id)?.isPinned ?? false }

    private func pinTitle(_ id: String) -> (String, UIImage?) {
        isPinned(id) ? ("取消置顶", UIImage(systemName: "pin.slash")) : ("置顶", UIImage(systemName: "pin"))
    }

    private func rename(_ id: String) {
        rename(id, placeholder: store.card(id).flatMap { decoder.wallets($0.snapshot).first?.name }, in: store)
    }

    private func togglePin(_ id: String) {
        do { try store.setPinned(id, !isPinned(id)) } catch { present(error: error.localizedDescription, title: "没能保存") }
    }

    private func orderMenu() -> [UIMenuElement] {
        let orders = CardOrder.allCases.map { order in
            UIAction(title: order.title, state: CardOrder.current == order ? .on : .off) { [weak self] _ in
                CardOrder.current = order
                self?.reload()
            }
        }
        let directions = [("升序", "arrow.up", true), ("降序", "arrow.down", false)].map { title, image, ascending in
            UIAction(title: title, image: UIImage(systemName: image), state: CardOrder.isAscending == ascending ? .on : .off) { [weak self] _ in
                CardOrder.isAscending = ascending
                self?.reload()
            }
        }
        return [orders, directions].map { UIMenu(options: [.displayInline, .singleSelection], children: $0) }
    }

    // MARK: 读卡

    private static var scanConfiguration: UIButton.Configuration {
        var configuration = if #available(iOS 26, *) { UIButton.Configuration.prominentGlass() } else { UIButton.Configuration.filled() }
        configuration.title = "读卡"
        configuration.baseBackgroundColor = .accentFill
        configuration.baseForegroundColor = .white
        configuration.image = UIImage(systemName: "wave.3.right")
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = .init(textStyle: .subheadline)
        configuration.contentInsets = .init(top: 11, leading: 22, bottom: 11, trailing: 22)
        configuration.cornerStyle = .capsule
        return configuration
    }

    private func scan() {
        guard CardScanner.isAvailable else { return present(error: "此设备不支持 NFC 读卡", title: "不能读卡") }
        scanButton.isEnabled = false
        let hint = view.window.map { PlacementHintView.show(in: $0, isUnfolded: isUnfolded) }
        hint?.dismissWithPanel()
        self.hint = hint
        Task {
            defer {
                scanButton.isEnabled = true
                hint?.dismiss()
            }
            // 读卡失败系统面板已经说明
            if let snapshot = try? await scanner.scan(isUnfolded: isUnfolded) { didRead(snapshot) }
        }
    }

    /// 存过的卡直接更新并打开；新卡由用户决定是否保存，除非打开了自动保存。
    private func didRead(_ snapshot: CardSnapshot) {
        if store.match(snapshot) == nil, !Settings.autoSave.isOn {
            present(ScannedCardViewController.sheet(snapshot, store: store) { [weak self] in self?.open($0) }, animated: true)
            return
        }
        let seen = store.match(snapshot).map { CardViewController.newest($0.snapshot) } ?? [:]
        do { open(try store.add(snapshot).id, seen: seen) } catch { present(error: error.localizedDescription, title: "没能保存") }
    }

    #if DEBUG
    /// `-DemoScan` 一启动就打开读卡面板。模拟器没有 NFC：`-DemoHint` 只显示贴卡提示，`-DemoRead` 假装读到新卡，`-DemoReread` 假装读到存过的卡，`-DemoNew` 假装其中三条是新的。
    private func demoRead() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-DemoScan") { return scan() }
        if arguments.contains("-DemoHint") { return hint = view.window.map { PlacementHintView.show(in: $0, isUnfolded: isUnfolded) } }
        guard let card = store.cards.first, arguments.contains("-DemoRead") || arguments.contains("-DemoReread") || arguments.contains("-DemoNew") else { return }
        if arguments.contains("-DemoRead") { try? store.delete(card.id) }
        // 当作最新三条是刚读到的
        if arguments.contains("-DemoNew"), let wallet = decoder.wallets(card.snapshot).first, wallet.events.count > 3 {
            return open(card.id, seen: [wallet.application: wallet.events[3].date])
        }
        didRead(card.snapshot)
    }
    private lazy var demoOnce: Void = demoRead()
    #endif

    private func layout() -> UICollectionViewLayout {
        if isGrid { return grid() }
        var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        list.leadingSwipeActionsConfigurationProvider = { [unowned self] indexPath in
            guard let id = dataSource.itemIdentifier(for: indexPath)?.id else { return nil }
            let (title, image) = pinTitle(id)
            let pin = UIContextualAction(style: .normal, title: title) { [unowned self] _, _, done in
                done(true)
                togglePin(id)
            }
            pin.image = image
            pin.backgroundColor = .systemOrange
            let rename = UIContextualAction(style: .normal, title: "重命名") { [unowned self] _, _, done in
                done(true)
                self.rename(id)
            }
            rename.image = UIImage(systemName: "pencil")
            rename.backgroundColor = .systemBlue
            return UISwipeActionsConfiguration(actions: [pin, rename])
        }
        list.trailingSwipeActionsConfigurationProvider = { [unowned self] indexPath in
            guard let id = dataSource.itemIdentifier(for: indexPath)?.id else { return nil }
            let delete = UIContextualAction(style: .destructive, title: "删除") { [unowned self] _, _, done in
                confirmDelete(id, in: store, completion: done)
            }
            delete.image = UIImage(systemName: "trash")
            let actions = UISwipeActionsConfiguration(actions: [delete])
            actions.performsFirstActionWithFullSwipe = false
            return actions
        }
        return UICollectionViewCompositionalLayout { _, environment in
            list.headerMode = CardOrder.current == .city ? .supplementary : .none
            return .list(using: list, layoutEnvironment: environment)
        }
    }

    private func grid() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [unowned self] _, environment in
            let hasHeader = CardOrder.current == .city
            // 左右边距与列表的一致
            var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            list.headerMode = hasHeader ? .supplementary : .none
            let insets = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment).contentInsets
            // 与别的页面同一条分界
            let (width, center, gap) = (environment.container.contentSize.width, view.columnCenter, UIView.columnGap)
            let items = [center - insets.leading, width - center - insets.trailing].map {
                NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute($0 - gap / 2), heightDimension: .estimated(68)))
            }
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(68)), subitems: items)
            group.interItemSpacing = .fixed(gap)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 12
            section.contentInsets = insets // 已含安全区
            section.contentInsetsReference = .none
            if hasHeader {
                section.boundarySupplementaryItems = [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(38)),
                                                            elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
            }
            return section
        }
    }

    @objc private func reload() {
        var latest: [String: (card: SavedCard, summary: CardSummary)] = [:]
        for card in store.cards {
            if let known = summaries[card.id], known.card == card {
                latest[card.id] = known
            } else if let summary = CardSummary(card, decoder: decoder) {
                latest[card.id] = (card, summary)
            }
        }
        summaries = latest
        let (order, ascending) = (CardOrder.current, CardOrder.isAscending)
        let ids = latest.sorted { order.precedes($0.value.summary, $1.value.summary, ascending: ascending) }.map(\.key)
        navigationItem.rightBarButtonItem = ids.count > 1 ? orderButton : nil

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        for id in ids.filter(isPinned) + ids.filter({ !isPinned($0) }) {
            let section: Section = isPinned(id) ? .pinned : order == .city ? .city(latest[id]?.summary.city) : .all
            if snapshot.sectionIdentifiers.last != section { snapshot.appendSections([section]) }
            snapshot.appendItems([Item(id: id, isPinned: isPinned(id))])
        }
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(shown.contains))
        dataSource.apply(snapshot, animatingDifferences: view.window != nil)
        highlight()

        collectionView.isScrollEnabled = !store.cards.isEmpty
        if store.cards.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "creditcard")
            empty.text = "还没有卡片"
            collectionView.backgroundView = UIContentUnavailableView(configuration: empty)
        } else {
            collectionView.backgroundView = nil
        }
    }

    /// `seen` 是读卡前各钱包最新一条的时间
    private func open(_ id: String, seen: [Application?: Date] = [:]) {
        let page = CardViewController(id: id, store: store)
        page.seen = seen
        pane?.open(page)
    }

    private var pane: CardsPaneViewController? { navigationController?.parent as? CardsPaneViewController }

    /// 分左右两栏时右边打开着的卡，那一行保持选中
    var selectedID: String? { didSet { highlight() } }

    private func highlight() {
        guard isViewLoaded else { return }
        let path = selectedID.flatMap { id in dataSource.snapshot().itemIdentifiers.first { $0.id == id } }.flatMap(dataSource.indexPath)
        for old in collectionView.indexPathsForSelectedItems ?? [] where old != path { collectionView.deselectItem(at: old, animated: false) }
        if let path { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
    }

    /// 列表里的第一张，刚删掉的不算
    var firstID: String? {
        loadViewIfNeeded()
        reload()
        return dataSource.snapshot().itemIdentifiers.first?.id
    }

    /// 转动之前在顶部的，转完仍在顶部，大标题也展开
    func keepAtTop() {
        guard wasAtTop, !collectionView.isDragging, !collectionView.isDecelerating else { return }
        navigationController?.navigationBar.sizeToFit()
        collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
    }

    func scrollToTop() {
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: true)
    }

    // MARK: 长按预览

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = indexPaths.first.flatMap(dataSource.itemIdentifier)?.id, summaries[id] != nil else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString) { [store] in
            CardViewController(id: id, store: store)
        } actionProvider: { [unowned self] _ in
            let (title, image) = pinTitle(id)
            var actions: [UIMenuElement] = [UIAction(title: title, image: image) { [unowned self] _ in togglePin(id) }]
            actions.append(UIAction(title: "重命名", image: UIImage(systemName: "pencil")) { [unowned self] _ in rename(id) })
            actions.append(UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [unowned self] _ in
                confirmDelete(id, in: store)
            })
            return UIMenu(children: actions)
        }
    }

    /// 点预览就打开这一页
    func collectionView(_ collectionView: UICollectionView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                        animator: any UIContextMenuInteractionCommitAnimating) {
        guard let page = animator.previewViewController as? CardViewController else { return }
        animator.addCompletion { [weak self] in self?.pane?.open(page, animated: false) }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if selectedID == nil { collectionView.deselectItem(at: indexPath, animated: true) }
        if let id = dataSource.itemIdentifier(for: indexPath)?.id { open(id) }
    }
}
