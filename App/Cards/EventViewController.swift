import TransitKit
import UIKit

/// 一条记录：上面是金额与站点，下面是行程与其他信息，卡内原文另放一页。
final class EventViewController: RowsViewController {
    private var hero: EventHeroView
    private let wash = WashView()

    private let wallet: Wallet
    private let index: Int
    private let cardID: String?
    /// 还没保存的卡为空，不能写备注
    private let store: CardStore?
    /// 从统计点开时要写明是哪张卡，给出它的第一个钱包；从卡片点开的为空
    private let owner: Wallet?

    init(_ wallet: Wallet, _ index: Int, card: SavedCard?, store: CardStore?, owner: Wallet? = nil) {
        (self.wallet, self.index, self.cardID, self.store, self.owner) = (wallet, index, card?.id, store, owner)
        hero = EventHeroView(event: wallet.events[index], currency: wallet.currency)
        super.init(title: "", sections: [])
        sections = makeSections(card)
        navigationItem.largeTitleDisplayMode = .never
        if let store { NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: CardStore.didChange, object: store) }
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange), name: NameLanguage.didChange, object: nil)
    }

    @objc private func languageDidChange() {
        hero = EventHeroView(event: wallet.events[index], currency: wallet.currency)
        sections = makeSections(cardID.flatMap { store?.card($0) })
        reloadTables()
        viewIfLoaded?.setNeedsLayout()
    }

    @objc private func refresh() {
        guard let card = cardID.flatMap({ store?.card($0) }) else { return }
        sections = makeSections(card)
        reloadTables()
    }

    private func makeSections(_ card: SavedCard?) -> [(title: String?, rows: [Row])] {
        let (event, otherEnd, transfer, currency) = (wallet.events[index], wallet.otherEnd(of: index), wallet.transfer(of: index), wallet.currency)
        let note = card?.note(event)
        // 顶部已有的不再列
        var rows: [Row] = event.amount == 0 && event.isAmountKnown && !event.isIssue ? [.stacked(String(localized: "金额"), Format.noCharge(isTransfer: transfer != nil))] : []
        if event.amount > 0, let discount = transfer?.discount { rows.append(.stacked(String(localized: "换乘优惠"), "-" + Format.money(discount, currency: currency))) }
        if let stop = transfer?.origin.stop { rows.append(.stacked(String(localized: "换乘自"), [stop.name, stop.secondaryLine].compactMap(\.self).joined(separator: "  "), names: [stop.localizedName, stop.localizedSecondaryLine].compactMap(\.self))) }
        if let balance = event.balance { rows.append(.stacked(String(localized: "余额"), Format.money(balance, currency: currency))) }
        if let city = event.cityName { rows.append(.stacked(String(localized: "城市"), city)) }
        if let name = event.operatorName, name != event.stop.title {
            let company = NameLanguage.name(name, city: event.stop.city)
            rows.append(.stacked(String(localized: "运营公司"), company.text, names: [company]))
        }
        if let channel = event.channel { rows.append(.stacked(String(localized: "扣款渠道"), channel.name.term)) }
        if let sequence = event.sequence { rows.append(.stacked(String(localized: "交易序号"), "\(sequence)")) }
        // 同名的卡靠尾号分清
        if let owner { rows.append(.stacked(String(localized: "卡片"), [card?.name ?? owner.name.term, owner.number.map { "•••• " + $0.suffix(4) }].compactMap(\.self).joined(separator: "  "))) }
        var noteRow = note.map { Row.stacked(String(localized: "备注"), $0) } ?? Row(title: String(localized: "添加备注"))
        if let cardID, let store { noteRow.action = { [unowned self] _ in present(NoteViewController.sheet(event, of: cardID, in: store), animated: true) } }
        if note != nil || noteRow.action != nil { rows.append(noteRow) }
        rows.append(Row(title: String(localized: "原始数据"), push: { [wallet] in RawEventViewController(event: event, wallet: wallet) }))
        var sections: [(title: String?, rows: [Row])] = [(nil, rows)]
        if let otherEnd {
            let (entry, exit) = event.direction == .entry ? (event, otherEnd) : (otherEnd, event)
            sections.insert((nil, [Row(title: String(localized: "行程"), content: { TripView(entry: entry, exit: exit) })]), at: 0)
        }
        return sections
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        wash.layer.zPosition = -1
    }

    override var canSplit: Bool { true }
    override var scrollsTogether: Bool { false }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !FullPageScreenshot.isDrawing else { return }
        // 分栏时金额与站点单独在左边，不随右边滚动
        let (table, other) = isSplit ? (side, tableView) : (tableView, side)
        let width = table.bounds.width
        if table.tableHeaderView !== hero {
            other.tableHeaderView = nil
            hero.frame.size.width = width
            table.tableHeaderView = hero
        }
        let oldSize = hero.frame.size
        let height = hero.height(width: width)
        if oldSize != CGSize(width: width, height: height) {
            hero.frame.size = CGSize(width: width, height: height)
            table.tableHeaderView = hero // 重新赋值才会按新高度排
        }
        side.centerContent(isSplit ? height : nil)
        wash.alpha = isBesideList ? 0 : 1
        if isSplit { wash.pin(in: view, extent: height) } else { wash.place(in: tableView, extent: height) }
    }
}

private final class EventHeroView: UIView {
    /// 不与底边相连：改系统字号后内容照自己的高度排，不会被旧高度压扁或撑开
    private let stack = UIStackView()
    private var contentHeight: CGFloat { (stack.frame.maxY + 20).rounded(.up) }

    func height(width: CGFloat) -> CGFloat {
        frame.size.width = width
        layoutIfNeeded()
        return contentHeight
    }

    /// 表头的高度由页面定，内容高度变了要它重排
    override func layoutSubviews() {
        super.layoutSubviews()
        stack.layoutIfNeeded()
        if contentHeight != bounds.height { superview?.superview?.setNeedsLayout() }
    }

    init(event: Event, currency: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        func label(_ text: String, _ font: UIFont, _ color: UIColor = .label, names: [LocalizedName] = []) -> UILabel {
            let label = UILabel()
            label.font = font
            label.textColor = color
            label.show(text, names: names)
            label.textAlignment = .center
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            return label
        }
        let stop = event.stop
        let isFree = event.amount == 0
        let icon = UIImageView(image: stop.icon(width: 76))
        // 没有收支时，站点才是重点。一行放不下的小一号，免得「Chongqing North Station」这样的从中间断开
        let isLong = event.placeName.size(withAttributes: [.font: UIFont.rounded(34, weight: .semibold)]).width > 340
        let headline = label(isFree ? event.placeName : Format.signedMoney(event, currency: currency),
                             UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .rounded(!isFree ? 48 : isLong ? 28 : 34, weight: .semibold)),
                             event.isTopUp && !event.isIssue ? .systemGreen : .label, names: isFree ? event.placeNames : [])
        headline.accessibilityTraits = .header
        for view in [icon, headline] { stack.addArrangedSubview(view) }
        stack.setCustomSpacing(8, after: icon)
        var titled = headline
        if !isFree {
            titled = label(event.placeName, UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .semibold)), names: event.placeNames)
            stack.addArrangedSubview(titled)
        }
        func showPlace(_ label: UILabel) {
            label.show(event.placeName, names: event.placeNames)
            label.textAlignment = .center
            if !label.traitCollection.preferredContentSizeCategory.isAccessibilityCategory { label.keepLastWords() }
        }
        showPlace(titled)
        titled.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (label: UILabel, _) in showPlace(label) }
        // 线路另起一行，站名再长也摆得下
        var details: [UIView] = []
        let badges = LineBadges(font: .preferredFont(forTextStyle: .body), badge: BadgeView.large)
        badges.show([event.origin, stop].compactMap(\.self))
        if !badges.isHidden { details.append(badges) } else if let line = event.secondaryLine { details.append(label(line, .preferredFont(forTextStyle: .body), .secondaryLabel, names: event.lineNames)) }
        if event.direction != nil {
            let badge = BadgeView.large()
            badge.show(event)
            details.append(badge)
        }
        if !details.isEmpty {
            let row = UIStackView(arrangedSubviews: details)
            row.spacing = 8
            row.alignment = .firstBaseline
            stack.setCustomSpacing(8, after: titled)
            stack.addArrangedSubview(row)
            stack.setCustomSpacing(10, after: row)
        }
        stack.addArrangedSubview(label(Format.long(event), .preferredFont(forTextStyle: .subheadline), .secondaryLabel))
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // iPhone Duo 两侧边距不等，跟着列表的边距才能和下面的卡片对齐
        preservesSuperviewLayoutMargins = true
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 终端号与卡内原文，补站点数据时用。
final class RawEventViewController: RowsViewController {
    /// 竖着时的次序，与分两栏时的次序
    private var orders: (single: [(title: String?, rows: [Row])], double: [(title: String?, rows: [Row])]) = ([], [])

    /// 分两栏时哪几组放左边，两栏才最接近一样高。第一组总在左上，各栏里先后不变，一个文件不拆开
    private static func balance(_ sections: [(title: String?, rows: [Row])]) -> (left: [Int], right: [Int]) {
        // 以一行为单位估算：原文每行约 32 个字，另加标题；组与组之间也占地方
        let heights = sections.map { section in
            section.rows.reduce(section.title == nil ? 0.5 : 1) { $0 + ($1.isCode ? 1.3 + Double(($1.value?.count ?? 1) - 1) / 32 * 0.3 : 1) }
        }
        let all = Array(sections.indices)
        let choices = (0..<(1 << (sections.count - 1))).map { mask in
            let left = all.filter { $0 == 0 || mask >> ($0 - 1) & 1 == 1 }
            return (left: left, right: all.filter { !left.contains($0) })
        }
        func cost(_ choice: (left: [Int], right: [Int])) -> Double {
            let gap = abs(choice.left.reduce(0) { $0 + heights[$1] } - choice.right.reduce(0) { $0 + heights[$1] })
            // 差不多时宁可不打乱次序
            return gap + (choice.left.last! == choice.left.count - 1 ? 0 : 2)
        }
        return choices.min { cost($0) < cost($1) }!
    }

    /// 代码对应的名称或状态，认不出的为空
    private static func meaning(_ field: RecordField, isTUnion: Bool) -> String? {
        let database = StationDatabase.shared
        // 机构字段带着城市，全卡统一
        if field.name.hasSuffix("机构") { return database.agencyName(field.hex) }
        // 其余的代码，城市一卡通等另有一套
        guard isTUnion else { return nil }
        switch field.name {
        case "发卡机构代码": return database.issuerName(field.hex).map(NameLanguage.ofApp)
        case "国家代码": return ["00000156": "CN", "00000344": "HK", "00000446": "MO"][field.hex].flatMap { Locale.app.localizedString(forRegionCode: $0) }
        case "省级代码": return NameLanguage.province(field.hex)
        case "城市代码", "城市", "进站城市", "出站城市", "上车城市", "下车城市": return database.cityName(field.hex).map(NameLanguage.ofApp)
        case "互联互通标识": return field.hex.allSatisfy { $0 == "0" } ? String(localized: "未启用") : String(localized: "启用")
        case "卡种": return Int(field.hex, radix: 16).flatMap(CardInfo.kindName)?.term
        default: return nil
        }
    }

    /// 原文与逐个字段
    static func rows(_ record: RawRecord, _ wallet: Wallet) -> [Row] {
        [Row(title: String(localized: "原文"), value: record.hex, isCode: true)]
            + record.fields(in: record.sfi == 0x1E ? .tUnion : wallet.application, city: wallet.info?.city).map { field in
                return Row(title: field.name.term, value: [field.hex, field.money.map { Format.money($0, currency: wallet.currency) }, meaning(field, isTUnion: record.sfi == 0x1E || wallet.application == .tUnion)].compactMap(\.self).joined(separator: "  "))
            }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // 分栏与否一变，接着就会整个重排
        sections = isRoomy ? orders.double : orders.single
    }

    init(event: Event, wallet: Wallet) {
        var rows = [Row(title: String(localized: "时间"), value: event.hasTime ? Format.full(event.date) : Format.day(event.date), isCode: true)]
        if !event.terminal.isEmpty { rows.append(Row(title: String(localized: "终端"), value: event.terminal, isCode: true)) }
        if let dataRow = event.dataRow { rows.append(Row(title: String(localized: "站点数据行"), value: dataRow, isCode: true)) }
        var sections: [(title: String?, rows: [Row])] = [(nil, rows)]
        for record in event.raw + event.related {
            sections.append((record.sfi == 0 ? nil : "SFI " + String(format: "%02X", record.sfi), Self.rows(record, wallet)))
        }
        let columns = Self.balance(sections)
        super.init(title: String(localized: "原始数据"), sections: sections, leading: columns.left.count)
        orders = (sections, (columns.left + columns.right).map { sections[$0] })
        navigationItem.largeTitleDisplayMode = .never
        // 反馈时整条贴出去就够用，不带卡号
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let shown = [event.isTopUp && !event.isIssue ? String(localized: "充值") : event.directionName,
                     event.cityName, event.secondaryLine, event.placeName].compactMap(\.self).joined(separator: " ")
        var summary = [String(localized: "过闸 \(version)，数据 \(StationDatabase.shared.date)"), String(localized: "卡片 \(wallet.name.term)"), String(localized: "显示为 \(shown)"),
                       String(localized: "金额 \(Format.signedMoney(event, currency: wallet.currency))")]
        if let balance = event.balance { summary.append(String(localized: "余额 \(Format.money(balance, currency: wallet.currency))")) }
        if let channel = event.channel { summary.append(String(localized: "扣款渠道 \(channel.name.term)")) }
        let text = ([summary.joined(separator: "\n")] + sections.map { section in
            ([section.title].compactMap(\.self) + section.rows.map { "\($0.title) \($0.value ?? "")" }).joined(separator: "\n")
        }).joined(separator: "\n\n")
        let copy = UIBarButtonItem(primaryAction: UIAction(title: String(localized: "拷贝")) { action in
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: String(localized: "已拷贝"))
            guard let button = action.sender as? UIBarButtonItem else { return }
            button.title = String(localized: "已拷贝")
            Task {
                try? await Task.sleep(for: .seconds(2))
                button.title = String(localized: "拷贝")
            }
        })
        navigationItem.rightBarButtonItem = copy
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
