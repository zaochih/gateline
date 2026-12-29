import TransitKit
import UIKit
import UniformTypeIdentifiers

/// 设置、致谢与各详情页共用的静态列表。够宽时分左右两栏。
class RowsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    struct Row {
        var title: String
        /// 标题后面的小字
        var caption: String?
        var value: String?
        /// 等宽，另起一行
        var isCode = false
        /// 小标题在上、内容在下，同「通讯录」
        var isStacked = false
        var url: URL?
        var setting: Settings?
        var push: (() -> UIViewController)?
        var action: ((UIView) -> Void)?
        /// 打开别的 App 或页面的操作：普通颜色加箭头
        var opens = false
        /// 整行自己画
        var content: (() -> UIView)?

        static func stacked(_ title: String, _ value: String) -> Row { Row(title: title, value: value, isStacked: true) }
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
        if isSplit != (view.fitsColumns && canSplit) { reloadTables() }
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
        isSplit = view.fitsColumns && canSplit
        if isSplit != wasSplit { arrange() }
        side.reloadData()
        tableView.reloadData()
        placeTables()
        if isSplit != wasSplit { scrollToTop() }
    }

    /// 这一栏里的第几组，在 `sections` 里是第几组
    private func index(_ section: Int, in table: UITableView) -> Int { isSplit && table !== side ? section + leading : section }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let value = sections[index(indexPath.section, in: tableView)].rows[indexPath.row].value else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: [UIAction(title: "拷贝", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = value }])
        })
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        tableView === side ? (isSplit ? leading : 0) : isSplit ? sections.count - leading : sections.count
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[index(section, in: tableView)].title }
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
        var content = row.isCode || row.isStacked ? UIListContentConfiguration.subtitleCell() : .valueCell()
        content.text = row.title
        if let caption = row.caption {
            let text = NSMutableAttributedString(string: row.title + "  ", attributes: [.font: UIFont.preferredFont(forTextStyle: .body)])
            text.append(NSAttributedString(string: caption, attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.secondaryLabel]))
            content.attributedText = text
        }
        content.secondaryText = row.value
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
        if row.action != nil, !row.opens, !row.isStacked { content.textProperties.color = .accent }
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
        cell.accessoryView = nil
        cell.accessibilityTraits = row.action == nil ? [] : .button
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

final class SettingsViewController: RowsViewController, UIDocumentPickerDelegate {
    private let store: CardStore

    init(store: CardStore) {
        self.store = store
        super.init(title: "设置", sections: [])
        sections = makeSections()
        // 「关于」起放右边
        leading = sections.firstIndex { $0.title == "关于" } ?? 0
        #if ONLINE_DATA
        for name in [DataUpdater.didChange, DataUpdater.didInstall] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
        #endif
    }

    #if ONLINE_DATA
    @objc private func refresh() {
        sections = makeSections()
        reloadTables()
    }

    private static let dataSection = 1
    #endif

    private func makeSections() -> [(title: String?, rows: [Row])] {
        var sections: [(title: String?, rows: [Row])] = [
            (nil, [
                Row(title: "读卡后自动保存", setting: .autoSave),
                Row(title: "显示秒", setting: .showsSeconds),
            ]),
            ("卡片数据", [
                Row(title: "导入", action: { [unowned self] _ in pickFile() }),
                Row(title: "导出", action: { [unowned self] source in export(from: source) }),
            ]),
            ("关于", [
                Row(title: "版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String),
                Row(title: "数据日期", value: StationDatabase.shared.date),
                Row(title: "QQ 群", value: Self.group, action: { [unowned self] _ in joinGroup() }, opens: true),
                .link("隐私政策", nil, "https://gateline.zaochih.com/privacy"),
                Row(title: "致谢", push: { AcknowledgementsViewController() }),
            ]),
        ]
        #if ONLINE_DATA
        sections.insert(("站点与优惠数据", [Row(title: "静默更新", setting: .silentUpdate), updateRow]), at: Self.dataSection)
        #endif
        #if DEBUG
        sections.append(("调试", [Row(title: "读取全部文件", setting: .readsEverything)]))
        #endif
        return sections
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
            self?.present(error: "已拷贝群号 \(Self.group)", title: "没能打开 QQ")
        }
    }

    #if ONLINE_DATA
    private var updateRow: Row {
        let updater = DataUpdater.shared
        let check: (UIView) -> Void = { _ in updater.check() }
        return switch updater.state {
        case .idle: Row(title: "检查更新", action: check)
        case .checking: Row(title: "正在检查…")
        case .upToDate: Row(title: "检查更新", value: "已是最新", action: check)
        case let .available(manifest): Row(title: "更新数据", value: manifest.date, action: { _ in updater.update() })
        case .downloading: Row(title: "正在更新…")
        case .failed: Row(title: "重试", value: "没能更新", action: check)
        }
    }
    #endif

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func export(from source: UIView) {
        guard !store.cards.isEmpty else { return present(error: "", title: "还没有卡片") }
        do {
            let url = try CardFile.write(store.cards)
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = source
            present(sheet, animated: true)
        } catch {
            present(error: error.localizedDescription, title: "没能导出")
        }
    }

    private func pickFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        CardImporter.run(urls, into: store, from: self)
    }
}

final class AcknowledgementsViewController: RowsViewController {
    init() {
        super.init(title: "致谢", sections: [
            ("站点数据", [
                .link("读卡识途 domosekai 与贡献者", "CC BY 4.0", "https://github.com/domosekai/tripreader-data"),
                .link("HaoTian22 维护分支", "CC BY 4.0", "https://github.com/HaoTian22/tripreader-data"),
                .link("许可全文", nil, "https://creativecommons.org/licenses/by/4.0/"),
            ]),
            ("开源组件", [
                .link("CoreExtendedNFC", "MIT", "https://github.com/Lakr233/CoreExtendedNFC"),
                .link("TU-Reader 行旅录", "MIT", "https://github.com/HaoTian22/TU-Reader"),
                Row(title: "许可声明", push: { LicensesViewController() }),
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
        title = "许可声明"
        navigationItem.largeTitleDisplayMode = .never
    }
}
