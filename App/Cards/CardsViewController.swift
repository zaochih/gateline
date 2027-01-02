import TransitKit
import UIKit

/// 首页：存过的卡，置顶的单独一组，按城市排序时一城一组，iPhone 上底部是读卡按钮。
final class CardsViewController: UIViewController, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    private enum Section: Hashable {
        case hint, pinned, all, city(String?)

        var title: String {
            switch self {
            case .pinned: String(localized: "置顶")
            case .hint, .all: ""
            case let .city(name): name ?? String(localized: "其他")
            }
        }
    }

    /// 置顶与否算两个条目：换组时旧行收起、新行出现。只移动的话，左滑还没收回的那一行会飞错地方。
    private struct Item: Hashable {
        /// 提示那一条没有
        var id: String?
        var isPinned = false
        var hint: LimitedParsingHint?
    }

    private let store: CardStore
    private let scanner = CardScanner()
    /// iPhone Duo 是否展开，展开后贴卡的位置不同
    private var isUnfolded = false { didSet { hint?.isUnfolded = isUnfolded } }
    private weak var hint: PlacementHintView?
    /// iPad 与 Mac 没有 NFC，接了读卡器才显示，只作提示：卡放上去就会读
    private lazy var scanButton = UIButton(configuration: Self.configuration(String(localized: "读卡"), "wave.3.right"), primaryAction: UIAction { [weak self] _ in self?.scan() })
    /// 选卡时顶替读卡按钮
    private lazy var exportButton = UIButton(configuration: Self.configuration(String(localized: "导出"), "square.and.arrow.up"), primaryAction: UIAction { [weak self] _ in self?.export() })
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    /// 够宽时卡片排成两列。没有左滑，长按菜单里都有
    private var isGrid = false
    /// 旋转前停在最上面，转完也停在最上面
    private var wasAtTop = true
    /// 只在卡片变动后重算
    private var summaries: [String: (card: SavedCard, summary: CardSummary)] = [:]
    private lazy var moreButton: UIBarButtonItem = {
        let button = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else { return completion([]) }
                let select = UIAction(title: String(localized: "选择"), image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in self?.setEditing(true, animated: true) }
                completion([UIMenu(options: .displayInline, children: [select])] + orderMenu())
            },
        ]))
        button.accessibilityLabel = String(localized: "更多")
        return button
    }()

    init(store: CardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "卡片")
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
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.softenEdges()
        view.addSubview(collectionView)
        // 列表自己的按下要等它分清是不是滚动，太晚
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        press.minimumPressDuration = 0.03
        press.allowableMovement = 4
        press.cancelsTouchesInView = false
        press.delegate = self
        collectionView.addGestureRecognizer(press)

        let hint = UICollectionView.CellRegistration<LimitedParsingCell, LimitedParsingHint> { cell, _, hint in cell.show(hint) }
        let cell = UICollectionView.CellRegistration<CardCell, Item> { [unowned self] cell, _, item in
            if let summary = item.id.flatMap({ summaries[$0] })?.summary { cell.show(summary, isMixed: Format.isMixed(summaries.values.map(\.summary.currency))) }
        }
        // 分两列时不是列表，圆角底和边距要自己给
        let tile = UICollectionView.CellRegistration<CardCell, Item> { [unowned self] cell, _, item in
            if let summary = item.id.flatMap({ summaries[$0] })?.summary { cell.show(summary, isMixed: Format.isMixed(summaries.values.map(\.summary.currency))) }
            let margins = NSDirectionalEdgeInsets(top: 0, leading: CardCell.tileMargin, bottom: 0, trailing: CardCell.tileMargin)
            cell.directionalLayoutMargins = margins // 勾选圈按这个留边
            cell.contentView.directionalLayoutMargins = margins
            // 与系统列表的圆角一致
            cell.cornerRadius = if #available(iOS 26, *) { 26 } else { 10 }
        }
        dataSource = .init(collectionView: collectionView) { [unowned self] collectionView, indexPath, item in
            if let value = item.hint { return collectionView.dequeueConfiguredReusableCell(using: hint, for: indexPath, item: value) }
            return collectionView.dequeueConfiguredReusableCell(using: isGrid ? tile : cell, for: indexPath, item: item)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [unowned self] view, _, indexPath in
            var content = UIListContentConfiguration.header()
            content.text = dataSource.sectionIdentifier(for: indexPath.section)?.title
            view.contentConfiguration = content
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }

        for button in [scanButton, exportButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: view.layoutMarginsGuide.centerXAnchor),
                button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            ])
            // 列表滚到按钮下面时渐隐
            if #available(iOS 26, *) {
                let edge = UIScrollEdgeElementContainerInteraction()
                edge.scrollView = collectionView
                edge.edge = .bottom
                button.addInteraction(edge)
            }
        }
        exportButton.isHidden = true
        scanButton.isHidden = !canScan
        watchReader()

        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: CardStore.didChange, object: store)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: LimitedParsingHint.didDismiss, object: nil)
        if #available(iOS 27.1, *) {
            view.addInteraction(UIHingeInteraction { [weak self] _, update in
                self?.isUnfolded = update.hinge.map { $0.status == .partiallyOpen || $0.status == .fullyOpen } ?? false
            })
        }
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 「今天」「昨天」会过期，城市名随站名的语言变。都没变就不重画，切换标签才不卡
        let now = (ChinaTime.calendar.startOfDay(for: .now), NameLanguage.current)
        if let drawn, drawn == now { return }
        drawn = now
        reload()
    }
    private var drawn: (Date, NameLanguage)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        warmUp()
        #if DEBUG
        _ = demoOnce
        #endif
        if store.failedFiles > 0, !didReportFailures {
            didReportFailures = true
            present(error: String(localized: "\(store.failedFiles) 个文件无法读取，未作改动"), title: String(localized: "部分卡片未能打开"))
        }
    }
    private var didReportFailures = false

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        wasAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
        super.viewWillTransition(to: size, with: coordinator)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !FullPageScreenshot.isDrawing else { return }
        if isGrid != view.fitsColumns {
            isGrid.toggle()
            collectionView.setCollectionViewLayout(layout(), animated: false)
            let picked = isEditing ? (collectionView.indexPathsForSelectedItems ?? []).compactMap(dataSource.itemIdentifier) : []
            dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
            highlight()
            // 重新载入会丢掉勾选
            for path in picked.compactMap(dataSource.indexPath) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
            if wasAtTop {
                collectionView.layoutIfNeeded()
                collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
            }
        }
        let bottom = buttonClearance
        collectionView.contentInset.bottom = bottom
        collectionView.verticalScrollIndicatorInsets.bottom = bottom
    }

    /// 底部按钮连同上下间距的高度，没有按钮时为零
    var buttonClearance: CGFloat { canScan || isEditing ? exportButton.bounds.height + 24 : 0 }

    // MARK: 置顶与排序

    private func isPinned(_ id: String) -> Bool { store.card(id)?.isPinned ?? false }

    private func pinTitle(_ id: String) -> (String, UIImage?) {
        isPinned(id) ? (String(localized: "取消置顶"), UIImage(systemName: "pin.slash")) : (String(localized: "置顶"), UIImage(systemName: "pin"))
    }

    private func rename(_ id: String) {
        rename(id, placeholder: store.card(id).flatMap { store.wallets($0).first?.name.term }, in: store)
    }

    private func togglePin(_ id: String) {
        do { try store.setPinned(id, !isPinned(id)) } catch { present(error: error.localizedDescription, title: String(localized: "未能保存")) }
    }

    private func orderMenu() -> [UIMenuElement] {
        let orders = CardOrder.allCases.map { order in
            UIAction(title: order.title, state: CardOrder.current == order ? .on : .off) { [weak self] _ in
                CardOrder.current = order
                self?.reload()
            }
        }
        let directions = [(String(localized: "升序"), "arrow.up", true), (String(localized: "降序"), "arrow.down", false)].map { title, image, ascending in
            UIAction(title: title, image: UIImage(systemName: image), state: CardOrder.isAscending == ascending ? .on : .off) { [weak self] _ in
                CardOrder.isAscending = ascending
                self?.reload()
            }
        }
        return [orders, directions].map { UIMenu(options: [.displayInline, .singleSelection], children: $0) }
    }

    // MARK: 选几张导出

    private lazy var doneButton = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.setEditing(false, animated: true) })
    private lazy var allButton = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in self?.toggleAll() })

    private var cardPaths: [IndexPath] { dataSource.snapshot().itemIdentifiers.filter { $0.id != nil }.compactMap(dataSource.indexPath) }
    #if targetEnvironment(macCatalyst)
    /// 这次点击之前已勾选的
    private var pickedBefore: Set<IndexPath> = []
    #endif
    private var chosen: [SavedCard] {
        (collectionView.indexPathsForSelectedItems ?? []).sorted().compactMap { dataSource.itemIdentifier(for: $0)?.id.flatMap(store.card) }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
        collectionView.isEditing = editing
        collectionView.collectionViewLayout.invalidateLayout() // 分割线重算
        highlight()
        updateBar()
        swapButtons(animated: animated)
        view.setNeedsLayout() // 列表底下留的空
    }

    private func toggleAll() {
        let isAll = chosen.count == cardPaths.count
        for path in cardPaths {
            if isAll { collectionView.deselectItem(at: path, animated: false) } else { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
        }
        updateBar()
    }

    private func updateBar() {
        let count = isEditing ? chosen.count : 0
        navigationItem.rightBarButtonItem = isEditing ? doneButton : store.cards.count > 1 ? moreButton : nil
        navigationItem.leftBarButtonItem = isEditing ? allButton : nil
        allButton.title = count > 0 && count == cardPaths.count ? String(localized: "取消全选") : String(localized: "全选")
        let canExport = count > 0
        guard exportButton.isEnabled != canExport else { return }
        let change = { [exportButton] in
            exportButton.isEnabled = canExport
            exportButton.layoutIfNeeded()
        }
        // 露着的时候才过渡颜色
        if isEditing, view.window != nil, !exportButton.isHidden {
            UIView.animate(springDuration: 0.3, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
        } else {
            change()
        }
    }

    /// 旧的缩下去，新的弹出来
    private func swapButtons(animated: Bool) {
        let (new, old) = isEditing ? (exportButton, scanButton) : (scanButton, exportButton)
        let small = CGAffineTransform(scaleX: 0.7, y: 0.7)
        if new.isHidden, isEditing || canScan { (new.alpha, new.transform, new.isHidden) = (0, small, false) }
        old.isUserInteractionEnabled = false
        new.isUserInteractionEnabled = true
        let hide = {
            old.alpha = 0
            old.transform = small
        }
        let show = {
            new.alpha = 1
            new.transform = .identity
        }
        let finish = { [weak self] (_: Bool) in
            // 中途又切回来的，留给后一次收尾
            guard let self else { return }
            (isEditing ? scanButton : exportButton).isHidden = true
        }
        guard animated, view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            hide()
            show()
            return finish(true)
        }
        UIView.animate(springDuration: 0.3, bounce: 0, options: .beginFromCurrentState, animations: hide)
        UIView.animate(springDuration: 0.5, bounce: 0.4, options: [.beginFromCurrentState, .allowUserInteraction], animations: show, completion: finish)
    }

    private func export() {
        CardExporter.share(chosen, from: self, source: { $0.sourceView = exportButton }) { [weak self] done in
            if done { self?.setEditing(false, animated: true) }
        }
    }

    // MARK: 读卡

    private static func configuration(_ title: String, _ image: String) -> UIButton.Configuration {
        var configuration = if #available(iOS 26, *) { UIButton.Configuration.prominentGlass() } else { UIButton.Configuration.filled() }
        configuration.title = title
        configuration.baseBackgroundColor = .accentFill
        configuration.baseForegroundColor = .white
        configuration.image = UIImage(systemName: image)
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = .init(textStyle: .subheadline)
        configuration.contentInsets = .init(top: 11, leading: 22, bottom: 11, trailing: 22)
        configuration.cornerStyle = .capsule
        return configuration
    }

    private func scan(onlyFeliCa: Bool = false) {
        // 外接的读卡器不用按
        guard CardScanner.isPhone else { return }
        guard CardScanner.isAvailable else { return present(error: String(localized: "此设备不支持 NFC 读卡"), title: String(localized: "未能读卡")) }
        scanButton.isEnabled = false
        let hint = view.window.map { PlacementHintView.show(in: $0, isUnfolded: isUnfolded) }
        hint?.dismissWithPanel()
        self.hint = hint
        Task {
            defer {
                scanButton.isEnabled = true
                hint?.dismiss()
            }
            do {
                if let snapshot = try await scanner.scan(isUnfolded: isUnfolded, onlyFeliCa: onlyFeliCa) { didRead(snapshot) }
            } catch is CardScanner.FoundAppleDevice {
                askToContinue()
            } catch {
                // 读卡失败系统面板已经说明
            }
        }
    }

    /// iOS 26.4 之前读另一台设备里的日本卡，要另开一次读卡，由用户自己点
    private func askToContinue() {
        let alert = UIAlertController(title: String(localized: "继续读取另一台设备上的日本交通卡"),
                                      message: String(localized: "若要继续读取，请先确保另一台设备上的目标卡片仍被选中，并在轻点“继续”后重新将两台设备贴在一起。"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        let confirm = UIAlertAction(title: String(localized: "继续"), style: .default) { [weak self] _ in self?.scan(onlyFeliCa: true) }
        alert.addAction(confirm)
        alert.preferredAction = confirm
        present(alert, animated: true)
    }

    private var canScan: Bool { CardScanner.isPhone || CardReaderWatcher.shared.isConnected }

    private func watchReader() {
        guard !CardScanner.isPhone else { return }
        // 不能按，但字要看得清，所以不用停用的样子
        scanButton.accessibilityTraits = .staticText
        if #available(iOS 26, *) { scanButton.configuration?.background = UIButton.Configuration.glass().background }
        scanButton.configuration?.baseBackgroundColor = .secondarySystemGroupedBackground
        scanButton.configuration?.baseForegroundColor = .label
        let reader = CardReaderWatcher.shared
        reader.isReady = { [weak self] in
            guard let self, let scene = view.window?.windowScene else { return false }
            return scene.activationState != .background && !isEditing && (tabBarController ?? self).presentedViewController == nil
        }
        reader.didRead = { [weak self] result in
            switch result {
            case let .success(snapshot): self?.didRead(snapshot)
            case let .failure(error):
                self?.present(error: error as? CardReadError == .unsupportedCard ? String(localized: "这张卡里没有可识别的交通卡数据") : String(localized: "请重新放置卡片，直到读取完成"),
                              title: String(localized: "未能读卡"))
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(readerChanged), name: CardReaderWatcher.didChange, object: nil)
        reader.start()
        readerChanged()
    }

    @objc private func readerChanged() {
        let isReading = CardReaderWatcher.shared.isReading
        scanButton.configuration?.title = isReading ? String(localized: "正在读取，请勿移动") : String(localized: "请将卡放在读卡器上")
        scanButton.configuration?.showsActivityIndicator = isReading
        if !isEditing {
            (scanButton.alpha, scanButton.transform) = (1, .identity)
            scanButton.isHidden = !canScan
        }
        view.setNeedsLayout()
    }

    /// 存过的卡直接更新并打开；新卡由用户决定是否保存，除非打开了自动保存。
    private func didRead(_ snapshot: CardSnapshot) {
        if store.match(snapshot) == nil, !Settings.autoSave.isOn {
            present(ScannedCardViewController.sheet(snapshot, store: store) { [weak self] in self?.open($0) }, animated: true)
            return
        }
        let seen = store.match(snapshot).map { CardViewController.newest($0.snapshot) } ?? [:]
        do { open(try store.add(snapshot).id, seen: seen) } catch { present(error: error.localizedDescription, title: String(localized: "未能保存")) }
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
        if arguments.contains("-DemoNew"), let wallet = store.wallets(card).first, wallet.events.count > 3 {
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
            let rename = UIContextualAction(style: .normal, title: String(localized: "重命名")) { [unowned self] _, _, done in
                done(true)
                self.rename(id)
            }
            rename.image = UIImage(systemName: "pencil")
            rename.backgroundColor = .systemBlue
            return UISwipeActionsConfiguration(actions: [pin, rename])
        }
        list.trailingSwipeActionsConfigurationProvider = { [unowned self] indexPath in
            guard let id = dataSource.itemIdentifier(for: indexPath)?.id else { return nil }
            let delete = UIContextualAction(style: .destructive, title: String(localized: "删除")) { [unowned self] _, _, done in
                confirmDelete(id, in: store, completion: done)
            }
            delete.image = UIImage(systemName: "trash")
            let actions = UISwipeActionsConfiguration(actions: [delete])
            actions.performsFirstActionWithFullSwipe = false
            return actions
        }
        // 系统会藏起选中行上下的线。选卡时选中只打勾、不变底色，线要留着
        list.itemSeparatorHandler = { [unowned self] indexPath, separator in
            guard isEditing, indexPath.item + 1 < collectionView.numberOfItems(inSection: indexPath.section) else { return separator }
            var separator = separator
            separator.bottomSeparatorVisibility = .visible
            return separator
        }
        return UICollectionViewCompositionalLayout { [unowned self] index, environment in
            if isHint(index) { return hintSection(environment) }
            list.headerMode = CardOrder.current == .city ? .supplementary : .none
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            if CardOrder.current == .city { section.contentInsets.bottom = CardSpacing.beforeTitle }
            return section
        }
    }

    var showsHint: Bool { isViewLoaded && dataSource.snapshot().sectionIdentifiers.contains(.hint) }

    private func isHint(_ section: Int) -> Bool { dataSource.sectionIdentifier(for: section) == .hint }

    private func hintSection(_ environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let section = NSCollectionLayoutSection.list(using: .init(appearance: .insetGrouped), layoutEnvironment: environment)
        // 没有小标题时，下一组上方自带的空就是 `CardSpacing.plain`
        section.contentInsets.bottom = CardOrder.current == .city ? CardSpacing.beforeTitle : 0
        return section
    }

    private func grid() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [unowned self] index, environment in
            // 提示占满两列
            if isHint(index) { return hintSection(environment) }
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
                section.contentInsets.bottom = CardSpacing.beforeTitle
                section.boundarySupplementaryItems = [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(38)),
                                                            elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
            }
            return section
        }
    }

    /// 启动后第一次打开卡片，系统要现准备搜索框、玻璃按钮与各种字体，会停一下。趁空闲先在后面排好一张，用完就丢
    private func warmUp() {
        guard !isWarm, let id = firstID else { return }
        isWarm = true
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let page = CardViewController(id: id, store: self.store)
                page.view.frame = self.view.bounds
                page.view.layoutIfNeeded()
                // 垫在最底下画一次，字形与玻璃才真正备好。界面盖着，看不见
                guard let window = self.view.window else { return }
                page.view.accessibilityElementsHidden = true
                window.insertSubview(page.view, at: 0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { page.view.removeFromSuperview() }
            }
        }
    }
    private var isWarm = false

    @objc private func reload() {
        var latest: [String: (card: SavedCard, summary: CardSummary)] = [:]
        for card in store.cards {
            if let known = summaries[card.id], known.card == card {
                latest[card.id] = known
            } else if let summary = CardSummary(card, store.wallets(card)) {
                latest[card.id] = (card, summary)
            }
        }
        summaries = latest
        prepared = nil // 可能是没点开的那张，卡已经变了
        let (order, ascending) = (CardOrder.current, CardOrder.isAscending)
        let ids = latest.sorted { order.precedes($0.value.summary, $1.value.summary, ascending: ascending) }.map(\.key)
        if isEditing, ids.isEmpty { setEditing(false, animated: false) }
        updateBar()

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        if let hint = LimitedParsingHint(ids.flatMap { latest[$0]?.summary.lostRides ?? [] }) {
            snapshot.appendSections([.hint])
            snapshot.appendItems([Item(hint: hint)])
        }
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
            empty.text = String(localized: "暂无卡片")
            collectionView.backgroundView = UIContentUnavailableView(configuration: empty)
        } else {
            collectionView.backgroundView = nil
        }
    }

    /// `seen` 是读卡前各钱包最新一条的时间
    private func open(_ id: String, seen: [Application?: Date] = [:]) {
        let ready = prepared
        prepared = nil
        let page = seen.isEmpty && ready?.id == id ? ready! : CardViewController(id: id, store: store)
        page.seen = seen
        pane?.open(page)
    }

    /// 手指刚按下时就排好的那一页
    private var prepared: CardViewController?

    /// 排一屏记录要二三十毫秒，等松手再做，推入动画就晚一拍。按下到松手有几十毫秒，先做好。一碰就划走的不做
    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, !isEditing, pane?.isWide == false, !collectionView.isDragging, !collectionView.isDecelerating,
              let id = collectionView.indexPathForItem(at: press.location(in: collectionView)).flatMap(dataSource.itemIdentifier)?.id else { return }
        let page = CardViewController(id: id, store: store)
        page.view.frame = view.bounds
        page.view.layoutIfNeeded()
        prepared = page
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private var pane: CardsPaneViewController? { navigationController?.parent as? CardsPaneViewController }

    /// 分左右两栏时右边打开着的卡，那一行保持选中
    var selectedID: String? { didSet { highlight() } }

    private func highlight() {
        // 正在选卡时，选中的是要导出的
        guard isViewLoaded, !isEditing else { return }
        let path = selectedID.flatMap { id in dataSource.snapshot().itemIdentifiers.first { $0.id == id } }.flatMap(dataSource.indexPath)
        for old in collectionView.indexPathsForSelectedItems ?? [] where old != path { collectionView.deselectItem(at: old, animated: false) }
        if let path { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
    }

    /// 列表里的第一张，刚删掉的不算
    var firstID: String? {
        loadViewIfNeeded()
        reload()
        return dataSource.snapshot().itemIdentifiers.lazy.compactMap(\.id).first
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
        guard !isEditing, let id = indexPaths.first.flatMap(dataSource.itemIdentifier)?.id, summaries[id] != nil else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString) { [store] in
            CardViewController(id: id, store: store)
        } actionProvider: { [unowned self] _ in
            let (title, image) = pinTitle(id)
            var actions: [UIMenuElement] = [UIAction(title: title, image: image) { [unowned self] _ in togglePin(id) }]
            actions.append(UIAction(title: String(localized: "重命名"), image: UIImage(systemName: "pencil")) { [unowned self] _ in rename(id) })
            actions.append(UIAction(title: String(localized: "主题色"), image: UIImage(systemName: "paintpalette")) { [unowned self] _ in
                present(CardColorViewController.sheet(for: id, in: store) { popover in
                    popover.sourceView = indexPaths.first.flatMap(collectionView.cellForItem) ?? collectionView
                }, animated: true)
            })
            actions.append(UIAction(title: String(localized: "导出"), image: UIImage(systemName: "square.and.arrow.up")) { [unowned self] _ in
                guard let card = store.card(id) else { return }
                CardExporter.share([card], from: self, source: { popover in
                    popover.sourceView = indexPaths.first.flatMap(collectionView.cellForItem) ?? collectionView
                })
            })
            actions.append(UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"), attributes: .destructive) { [unowned self] _ in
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

    /// 提示不能点开，也不能抢走选中
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath)?.id != nil
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        #if targetEnvironment(macCatalyst)
        pickedBefore = Set(collectionView.indexPathsForSelectedItems ?? [])
        #endif
        return dataSource.itemIdentifier(for: indexPath)?.id != nil
    }

    #if targetEnvironment(macCatalyst)
    /// 选卡时默认不调用下面那个
    func collectionView(_ collectionView: UICollectionView, canPerformPrimaryActionForItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath)?.id != nil
    }

    /// Mac 上直接点一张会取消其余的，按住 ⌘ 才是多选。这里带勾选圈，点一下就该只切换这一张；按住 ⌘ 或 ⇧ 时不会调用
    func collectionView(_ collectionView: UICollectionView, performPrimaryActionForItemAt indexPath: IndexPath) {
        guard isEditing else { return }
        let picked = pickedBefore.symmetricDifference([indexPath])
        for path in cardPaths {
            if picked.contains(path) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) } else { collectionView.deselectItem(at: path, animated: false) }
        }
        updateBar()
    }
    #endif

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if isEditing { return updateBar() }
        if selectedID == nil { collectionView.deselectItem(at: indexPath, animated: true) }
        if let id = dataSource.itemIdentifier(for: indexPath)?.id { open(id) }
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if isEditing { updateBar() }
    }
}
