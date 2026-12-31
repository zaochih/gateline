import TransitKit
import UIKit

/// 选项后面的勾。选中时画出来，取消时收回去
final class CheckmarkView: UIImageView {
    private(set) var isChecked: Bool
    /// 照系统的速度，点完要等一会儿才看得出选了哪个
    private static let speed = SymbolEffectOptions.speed(2)

    init(isChecked: Bool) {
        self.isChecked = isChecked
        super.init(image: UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .medium).applying(UIImage.SymbolConfiguration(weight: .semibold))))
        tintColor = .accent
        sizeToFit()
        show(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setChecked(_ value: Bool) {
        guard value != isChecked else { return }
        isChecked = value
        show(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func show(animated: Bool) {
        if #available(iOS 26, *) {
            if isChecked { addSymbolEffect(.drawOn, options: Self.speed, animated: animated) } else { addSymbolEffect(.drawOff, options: Self.speed, animated: animated) }
        } else {
            if isChecked { addSymbolEffect(.appear, options: Self.speed, animated: animated) } else { addSymbolEffect(.disappear, options: Self.speed, animated: animated) }
        }
    }
}

/// 设置、致谢与各详情页共用的静态列表。够宽时分左右两栏。
class RowsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    struct Row {
        var title: String
        /// 标题下面的小字
        var caption: String?
        var value: String?
        /// `value` 里的站名与线路，各用各的字形
        var names: [LocalizedName] = []
        /// 等宽，另起一行
        var isCode = false
        /// 小标题在上、内容在下，同「通讯录」
        var isStacked = false
        var url: URL?
        var setting: Settings?
        /// 不只是存个设置的开关。`changed` 为空时不能动
        var toggle: (isOn: Bool, changed: ((Bool) -> Void)?)?
        /// 选项：选中的打勾
        var isChecked: Bool?
        var push: (() -> UIViewController)?
        var action: ((UIView) -> Void)?
        /// 打开别的 App 或页面的操作：普通颜色加箭头
        var opens = false
        /// 整行自己画
        var content: (() -> UIView)?

        static func stacked(_ title: String, _ value: String, names: [LocalizedName] = []) -> Row { Row(title: title, value: value, names: names, isStacked: true) }
        static func link(_ title: String, _ value: String?, _ url: String) -> Row { Row(title: title, value: value, url: URL(string: url)) }
    }

    var sections: [(title: String?, rows: [Row])]
    /// 分两栏时前几组放在左边，为零就不分
    var leading: Int
    let tableView = UITableView(frame: .zero, style: .insetGrouped)
    /// 左栏
    let side = UITableView(frame: .zero, style: .insetGrouped)
    private(set) var isSplit = false
    /// 分两栏时装着左右两栏，一起滚动
    let page = UIScrollView()
    /// 左栏固定、只滚右栏的页面为否
    var scrollsTogether: Bool { true }
    private var sizeObservers: [NSKeyValueObservation] = []

    init(title: String, sections: [(title: String?, rows: [Row])], leading: Int = 0) {
        (self.sections, self.leading) = (sections, leading)
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    var canSplit: Bool { leading > 0 && leading < sections.count }
    /// iPad 竖着也放得下两栏
    var isRoomy: Bool { view.fitsColumns || (!CardScanner.isPhone && !isBesideList && view.bounds.width >= 800) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        for table in [side, tableView] {
            table.backgroundColor = .clear
            table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
            table.softenEdges()
            table.dataSource = self
            table.delegate = self
            view.addSubview(table)
            // 行高量准之后总高会变
            sizeObservers.append(table.observe(\.contentSize) { [weak self] _, _ in
                MainActor.assumeIsolated { if self?.isSplit == true { self?.view.setNeedsLayout() } }
            })
        }
        page.alwaysBounceVertical = true
        page.softenEdges()
        side.scrollsToTop = false
        side.alwaysBounceVertical = false
        arrange()
    }

    /// 把两栏放进该在的地方
    private func arrange() {
        let isJoined = isSplit && scrollsTogether
        side.isHidden = !isSplit
        page.isHidden = !isJoined
        if isJoined { view.addSubview(page) } else { page.removeFromSuperview() }
        for table in [side, tableView] {
            if table.superview !== (isJoined ? page : view) { (isJoined ? page : view).addSubview(table) }
            table.isScrollEnabled = !isJoined
            table.contentInsetAdjustmentBehavior = isJoined ? .never : .automatic
        }
        for edge in [NSDirectionalRectEdge.top, .bottom] { setContentScrollView(isJoined ? page : tableView, for: edge) }
    }

    func scrollToTop() {
        for list in [page, side, tableView] {
            list.layoutIfNeeded()
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !FullPageScreenshot.isDrawing else { return }
        if isSplit != (isRoomy && canSplit) { reloadTables() }
        placeTables()
    }

    private func placeTables() {
        let (left, right) = view.columns
        guard isSplit, scrollsTogether else {
            side.frame = left
            tableView.frame = isSplit ? right : view.bounds
            return
        }
        page.frame = view.bounds
        // 系统给第一组留的空时大时小，这里按第一张卡片对齐两栏；有小标题才留出标题的高度
        let hasTitle = sections[0].title != nil || sections[leading].title != nil
        let top = hasTitle ? UIFontMetrics(forTextStyle: .headline).scaledValue(for: 38) : 0
        for (table, column) in [(side, left), (tableView, right)] {
            // 不自己滚，全部摊开。摊开后才量得准每一行，所以量到不变为止
            for _ in 0..<4 {
                let first = table.numberOfRows(inSection: 0) > 0 ? table.rectForRow(at: IndexPath(row: 0, section: 0)).minY : top
                let frame = CGRect(x: column.minX, y: top - first, width: column.width, height: max(table.contentSize.height, 1))
                if table.frame == frame { break }
                table.frame = frame
                table.layoutIfNeeded()
            }
        }
        page.contentSize = CGSize(width: view.bounds.width, height: max(side.frame.maxY, tableView.frame.maxY))
    }

    /// 改了 `sections` 之后调用
    func reloadTables() {
        guard isViewLoaded else { return }
        let wasSplit = isSplit
        isSplit = isRoomy && canSplit
        if isSplit != wasSplit { arrange() }
        side.reloadData()
        tableView.reloadData()
        placeTables()
        if isSplit != wasSplit { scrollToTop() }
    }

    /// 只有选中的一项变了时用，行不重建，勾才有动画
    func updateChecks() {
        guard isViewLoaded else { return }
        for table in [side, tableView] {
            for path in table.indexPathsForVisibleRows ?? [] {
                guard let isChecked = sections[index(path.section, in: table)].rows[path.row].isChecked, let cell = table.cellForRow(at: path) else { continue }
                (cell.accessoryView as? CheckmarkView)?.setChecked(isChecked)
                cell.accessibilityTraits = isChecked ? [.button, .selected] : .button
            }
        }
    }

    /// 只有某一行变了时用，别的行不动
    func updateRow(_ matches: (Row) -> Bool) {
        guard isViewLoaded else { return }
        for table in [side, tableView] {
            let paths = (table.indexPathsForVisibleRows ?? []).filter { matches(sections[index($0.section, in: table)].rows[$0.row]) }
            if !paths.isEmpty { table.reconfigureRows(at: paths) }
        }
    }

    /// 这一栏里的第几组，在 `sections` 里是第几组
    private func index(_ section: Int, in table: UITableView) -> Int { isSplit && table !== side ? section + leading : section }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let value = sections[index(indexPath.section, in: tableView)].rows[indexPath.row].value else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: [UIAction(title: String(localized: "拷贝"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = value }])
        })
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        tableView === side ? (isSplit ? leading : 0) : isSplit ? sections.count - leading : sections.count
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[index(section, in: tableView)].title }
    /// 第一组上方与最后一组下方照系统的，中间的空统一
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 || sections[index(section, in: tableView)].title != nil ? UITableView.automaticDimension : CardSpacing.plain
    }
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        guard section + 1 < numberOfSections(in: tableView) else { return UITableView.automaticDimension }
        // 写零会被当成没设
        return sections[index(section + 1, in: tableView)].title == nil ? .leastNonzeroMagnitude : CardSpacing.beforeTitle
    }
    /// 没有这个空视图，系统不理会上面给的高度
    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        section + 1 < numberOfSections(in: tableView) ? UIView() : nil
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[index(section, in: tableView)].rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[index(indexPath.section, in: tableView)].rows[indexPath.row]
        if let content = row.content?() {
            let cell = UITableViewCell()
            cell.selectionStyle = .none
            cell.separatorInset = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)
            content.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                content.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            ])
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = row.isCode || row.isStacked || row.caption != nil ? UIListContentConfiguration.subtitleCell() : .valueCell()
        content.text = row.title
        if let caption = row.caption {
            content.secondaryText = caption
            content.secondaryTextProperties.color = .secondaryLabel
            content.textToSecondaryTextVerticalPadding = 2
        } else {
            content.secondaryText = row.value
            if let value = row.value, !row.names.isEmpty { content.secondaryAttributedText = value.marking(row.names) }
        }
        if row.isStacked {
            content.textProperties.font = .preferredFont(forTextStyle: .footnote)
            content.textProperties.color = .secondaryLabel
            content.secondaryTextProperties.font = .digits(.body)
            content.secondaryTextProperties.color = .label
        }
        if row.isStacked || row.isCode {
            content.textToSecondaryTextVerticalPadding = 6
            // iOS 26 之前默认的上下留白很窄
            content.directionalLayoutMargins.top = max(content.directionalLayoutMargins.top, 12)
            content.directionalLayoutMargins.bottom = max(content.directionalLayoutMargins.bottom, 12)
        }
        if row.isCode {
            content.secondaryTextProperties.color = .secondaryLabel
            content.secondaryTextProperties.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
            content.secondaryTextProperties.lineBreakMode = .byCharWrapping
        }
        if row.action != nil, !row.opens, !row.isStacked, row.isChecked == nil { content.textProperties.color = .accent }
        cell.contentConfiguration = content
        if let setting = row.setting {
            let toggle = UISwitch(frame: .zero, primaryAction: UIAction { action in
                setting.isOn = (action.sender as! UISwitch).isOn
            })
            toggle.isOn = setting.isOn
            toggle.accessibilityLabel = row.title
            cell.accessoryView = toggle
            cell.selectionStyle = .none
            return cell
        }
        if let state = row.toggle {
            // 只是状态变了的，原来的开关留着，才有动画
            let toggle = (cell.accessoryView as? UISwitch).flatMap { $0.accessibilityLabel == row.title ? $0 : nil } ?? UISwitch()
            toggle.setOn(state.isOn, animated: toggle.window != nil)
            toggle.isEnabled = state.changed != nil
            toggle.removeAction(identifiedBy: .init("toggle"), for: .valueChanged)
            toggle.addAction(UIAction(identifier: .init("toggle")) { action in state.changed?((action.sender as! UISwitch).isOn) }, for: .valueChanged)
            toggle.accessibilityLabel = row.title
            cell.accessoryView = toggle
            cell.selectionStyle = .none
            return cell
        }
        cell.accessoryView = row.isChecked.map(CheckmarkView.init)
        cell.accessibilityTraits = row.action == nil ? [] : row.isChecked == true ? [.button, .selected] : .button
        let opens = row.opens || row.url != nil || row.push != nil
        cell.accessoryType = opens ? .disclosureIndicator : .none
        cell.selectionStyle = opens || row.action != nil ? .default : .none
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[index(indexPath.section, in: tableView)].rows[indexPath.row]
        if let url = row.url {
            UIApplication.shared.open(url)
        } else if let push = row.push {
            navigationController?.pushViewController(push(), animated: true)
        } else if let action = row.action {
            action(tableView.cellForRow(at: indexPath) ?? tableView)
        }
    }
}

final class SettingsViewController: RowsViewController {
    private let store: CardStore
    /// 没有配置 iCloud 的版本为空
    private let sync: CloudSync?

    init(store: CardStore, sync: CloudSync?) {
        (self.store, self.sync) = (store, sync)
        super.init(title: String(localized: "设置"), sections: [])
        sections = makeSections()
        // 「关于」起放右边
        leading = sections.firstIndex { $0.title == String(localized: "关于") } ?? 0
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NameLanguage.didChange, object: nil)
        if let sync { NotificationCenter.default.addObserver(self, selector: #selector(syncDidChange), name: CloudSync.didChange, object: sync) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let sync {
            syncDidChange() // 「今天」会过期
            Task { await sync.checkAccount() }
        }
    }

    // MARK: iCloud 同步

    @objc private func syncDidChange() {
        sections = makeSections()
        updateRow { $0.toggle != nil }
    }

    private func syncRow(_ sync: CloudSync) -> Row {
        let caption: String? = switch sync.status {
        case .off: nil
        case .noAccount: String(localized: "没有登录 iCloud")
        case .unavailable: String(localized: "iCloud 暂时不可用")
        case .syncing: String(localized: "正在同步")
        case let .synced(date): date.map { String(localized: "上次同步：\(Format.read($0))") } ?? String(localized: "等待同步")
        case .full: String(localized: "iCloud 储存空间不足")
        case .failed: String(localized: "没能同步")
        }
        let canChange = sync.isOn || sync.status == .off
        return Row(title: String(localized: "iCloud 同步"), caption: caption, toggle: (sync.isOn, canChange ? { [unowned self] in setSync($0) } : nil))
    }

    private func setSync(_ isOn: Bool) {
        guard let sync else { return }
        guard isOn else { return sync.turnOff() }
        Task {
            // 没登录之类的，状态里会写
            do { try await sync.turnOn() } catch is CloudSync.Unavailable {} catch { present(error: error.localizedDescription, title: String(localized: "没能打开 iCloud 同步")) }
            syncDidChange()
        }
    }

    @objc private func refresh() {
        sections = makeSections()
        reloadTables()
    }

    private func makeSections() -> [(title: String?, rows: [Row])] {
        var sections: [(title: String?, rows: [Row])] = [
            (nil, (CardScanner.isPhone || CardReaderWatcher.shared.isConnected ? [Row(title: String(localized: "读卡后自动保存"), setting: .autoSave)] : [])
                + [Row(title: String(localized: "显示秒"), setting: .showsSeconds)]),
            (String(localized: "语言"), [
                // iOS 自己管各 App 的界面语言，换了会重新打开 App
                Row(title: String(localized: "界面"), value: Locale.app.localizedString(forIdentifier: Locale.app.identifier),
                    action: { [unowned self] _ in openLanguageSettings() }, opens: true),
                Row(title: String(localized: "线路与站名"), value: NameLanguage.current.title, push: { NameLanguageViewController() }),
            ]),
            (String(localized: "卡片数据"), (sync.map { [syncRow($0)] } ?? []) + [
                Row(title: String(localized: "导入"), action: { [unowned self] _ in CardImporter.pick(into: store, from: self) }),
                Row(title: String(localized: "导出全部"), action: { [unowned self] source in export(from: source) }),
            ]),
            (String(localized: "关于"), [
                Row(title: String(localized: "版本"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String),
                Row(title: String(localized: "数据日期"), value: StationDatabase.shared.date),
                Row(title: String(localized: "QQ 群"), value: Self.group, action: { [unowned self] _ in joinGroup() }, opens: true),
                .link("GitHub", nil, "https://github.com/zaochih/gateline"),
                .link(String(localized: "隐私政策"), nil, "https://gateline.zaochih.com/privacy"),
                Row(title: String(localized: "致谢"), push: { AcknowledgementsViewController() }),
            ]),
        ]
        #if DEBUG
        if CardScanner.isPhone { sections.append((String(localized: "调试"), [Row(title: String(localized: "读取全部文件"), setting: .readsEverything)])) }
        #endif
        return sections
    }

    /// 真机上打开的是过闸自己那一页。模拟器会停在设置首页或 App 列表，是模拟器的问题，不用管
    private func openLanguageSettings() {
        // Mac 上各 App 的语言在「语言与地区」下面
        let (page, path) = ProcessInfo.processInfo.isMacCatalystApp
            ? ("x-apple.systempreferences:com.apple.Localization-Settings.extension", "")
            : (UIApplication.openSettingsURLString, String(localized: "设置 → App → 过闸 → 语言"))
        UIApplication.shared.open(URL(string: page)!) { [weak self] opened in
            guard !opened else { return }
            self?.present(error: path, title: String(localized: "在系统设置里更改语言"))
        }
    }

    private static let group = "780572420"

    /// 打开 QQ 的加群页；没装 QQ 就拷贝群号
    private func joinGroup() {
        // authSig 里的 / 与 + 已转义
        let url = URL(string: "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(Self.group)"
            + "&authSig=KOysTRK9eIxx2UGubiIT3nTP%2FX2u4Le1LuDwBK20AaAiFIC4JZ34%2B5jOo0zeOiWB&card_type=group&source=external&jump_from=webapi")!
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened else { return }
            UIPasteboard.general.string = Self.group
            self?.present(error: String(localized: "已拷贝群号 \(Self.group)"), title: String(localized: "没能打开 QQ"))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func export(from source: UIView) {
        guard !store.cards.isEmpty else { return present(error: "", title: String(localized: "还没有卡片")) }
        CardExporter.share(store.cards, from: self, source: { $0.sourceView = source })
    }
}

final class AcknowledgementsViewController: RowsViewController {
    init() {
        super.init(title: String(localized: "致谢"), sections: [
            (String(localized: "站点数据"), [
                .link(String(localized: "读卡识途 domosekai 与贡献者"), "CC BY 4.0", "https://github.com/domosekai/tripreader-data"),
                .link(String(localized: "HaoTian22 维护分支"), "CC BY 4.0", "https://github.com/HaoTian22/tripreader-data"),
                .link(String(localized: "许可全文"), nil, "https://creativecommons.org/licenses/by/4.0/"),
            ]),
            (String(localized: "开源组件"), [
                .link("CoreExtendedNFC", "MIT", "https://github.com/Lakr233/CoreExtendedNFC"),
                .link(String(localized: "TU-Reader 行旅录"), "MIT", "https://github.com/HaoTian22/TU-Reader"),
                .link("suica-viewer", "MIT", "https://github.com/soltia48/suica-viewer"),
                .link("nfcpy-suica-sample", "MIT", "https://github.com/m2wasabi/nfcpy-suica-sample"),
                .link("TransitICReader", "BSD 3-Clause", "https://github.com/iebb/TransitICReader"),
                .link("TrafArch", "MPL 2.0", "https://github.com/TrafArch/TrafArch"),
                .link("nfctap", "MIT", "https://github.com/yufunagi/nfctap"),
                .link("Wikidata", "CC0", "https://www.wikidata.org/wiki/Wikidata:Licensing"),
                .link("Wikipedia", "CC BY-SA 4.0", "https://en.wikipedia.org/"),
                .link("OpenCC", "Apache 2.0", "https://github.com/BYVoid/OpenCC"),
                .link("Fluent Emoji", "MIT", "https://github.com/microsoft/fluentui-emoji"),
                Row(title: String(localized: "许可声明"), push: { LicensesViewController() }),
            ]),
        ], leading: 1)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

final class LicensesViewController: UIViewController {
    override func loadView() {
        let text = UITextView()
        text.softenEdges()
        text.isEditable = false
        text.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
        text.adjustsFontForContentSizeCategory = true
        text.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        text.text = Bundle.main.url(forResource: "Licenses", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        view = text
        title = String(localized: "许可声明")
        navigationItem.largeTitleDisplayMode = .never
    }
}
