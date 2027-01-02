import TransitKit
import UIKit

/// 列表里的一张卡，由卡内原文算出，也用来排序。
struct CardSummary: Hashable {
    var name: String
    var color: String?
    var number: String?
    var balance: Int?
    var currency: String
    var readAt: Date
    var count: Int
    /// 发卡城市，用来排序
    var city: String?
    /// 车站只写在 1A 里、又没赶上读卡，认不出车站的
    var lostRides: [Event]

    init?(_ card: SavedCard, _ wallets: [Wallet]) {
        guard let wallet = wallets.first else { return nil }
        name = card.name ?? wallet.name.term
        color = card.color
        number = wallet.number
        balance = wallet.balance
        currency = wallet.currency
        readAt = card.snapshot.readAt
        count = wallets.reduce(0) { $0 + $1.events.count }
        lostRides = wallets.flatMap(\.events).filter { $0.isStationOverwritten && $0.stop.station.isEmpty }
        if let feliCa = card.snapshot.feliCa {
            city = feliCa.currency == "JPY" ? String(localized: "日本") : feliCa.currency == "HKD" ? String(localized: "香港") : nil
        } else {
            city = wallet.homeCity.flatMap(StationDatabase.shared.cityName).map(NameLanguage.ofApp)
        }
    }
}

enum CardOrder: String, CaseIterable {
    case name, city, number, readAt, count, balance

    var title: String {
        switch self {
        case .name: String(localized: "卡名")
        case .city: String(localized: "城市")
        case .number: String(localized: "卡号")
        case .readAt: String(localized: "读取时间")
        case .count: String(localized: "记录数")
        case .balance: String(localized: "余额")
        }
    }

    private static let zh = Locale(identifier: "zh_Hans_CN")

    /// 没有这一项的卡总排在最后，相同的按读取时间从新到旧。
    func precedes(_ a: CardSummary, _ b: CardSummary, ascending: Bool) -> Bool {
        let order: ComparisonResult
        switch self {
        case .name: order = a.name.compare(b.name, options: [.numeric, .caseInsensitive], locale: Self.zh) // 中文按拼音
        case .city:
            guard let x = a.city, let y = b.city else { return a.city == nil && b.city == nil ? a.readAt > b.readAt : a.city != nil }
            order = x.compare(y, locale: Self.zh)
        case .number:
            guard let x = a.number, let y = b.number else { return a.number == nil && b.number == nil ? a.readAt > b.readAt : a.number != nil }
            order = x.compare(y)
        case .readAt: order = Self.compare(a.readAt, b.readAt)
        case .count: order = Self.compare(a.count, b.count)
        case .balance:
            guard let x = a.balance, let y = b.balance else { return a.balance == nil && b.balance == nil ? a.readAt > b.readAt : a.balance != nil }
            // 币种不同的不比大小，各自排在一起
            order = a.currency == b.currency ? Self.compare(x, y) : a.currency.compare(b.currency)
        }
        return order == .orderedSame ? a.readAt > b.readAt : order == (ascending ? .orderedAscending : .orderedDescending)
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }

    static var current: CardOrder {
        get { UserDefaults.standard.string(forKey: "cardOrder").flatMap(CardOrder.init) ?? .readAt }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "cardOrder") }
    }
    static var isAscending: Bool {
        get { UserDefaults.standard.bool(forKey: "cardOrderAscending") }
        set { UserDefaults.standard.set(newValue, forKey: "cardOrderAscending") }
    }
}

/// 上行卡名与余额，下行卡号末四位、记录数与读取时间。末四位等宽，所以各行的记录数对齐。
final class CardCell: UICollectionViewListCell {
    private var cardColor: String?
    private let markView = UIView()
    private let markLayer = CAShapeLayer()
    private let name = HighlightLabel()
    private let balance = UILabel()
    private let number = UILabel()
    private let count = UILabel()
    private let readAt = UILabel()
    private var leading = NSLayoutConstraint()

    override init(frame: CGRect) {
        super.init(frame: frame)
        name.font = .preferredFont(forTextStyle: .headline)
        balance.font = .digits(.headline, weight: .semibold)
        for label in [number, count, readAt] {
            label.font = .digits(.footnote)
            label.textColor = .secondaryLabel
        }
        for label in [name, balance, number, count, readAt] { label.adjustsFontForContentSizeCategory = true }
        for label in [balance, number, readAt] {
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let rows = [[name, balance], [number, count, readAt]].map { labels in
            let row = UIStackView(arrangedSubviews: labels)
            row.alignment = .firstBaseline
            row.spacing = 12
            return row
        }
        markView.isUserInteractionEnabled = false
        markView.translatesAutoresizingMaskIntoConstraints = false
        markView.layer.addSublayer(markLayer)
        contentView.addSubview(markView)
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14)
        bottom.priority = .defaultHigh
        leading = stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor)
        NSLayoutConstraint.activate([
            markView.topAnchor.constraint(equalTo: name.topAnchor),
            markView.bottomAnchor.constraint(equalTo: name.bottomAnchor),
            markView.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            markView.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            leading,
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            bottom,
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
        ])
        accessories = [.multiselect()]
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static let tileMargin: CGFloat = 20
    /// 分两列时每张卡单独一块，圆角要自己给；在列表里为零，由系统决定
    var cornerRadius: CGFloat = 0 { didSet { setNeedsUpdateConfiguration() } }

    /// 选中的一行常亮着，用比系统默认浅一档的灰
    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        var background = UIBackgroundConfiguration.listCell().updated(for: state)
        if cornerRadius > 0 {
            background.cornerRadius = cornerRadius
            // 不在分组列表里，系统给的底色在深色下是纯黑，与页面分不开
            if !state.isHighlighted { background.backgroundColor = .secondarySystemGroupedBackground }
        }
        if state.isSelected, !state.isHighlighted {
            // 选卡时有勾就够了
            background.backgroundColor = state.isEditing ? .secondarySystemGroupedBackground : .systemGray5
        }
        // 选卡时与左边的圆圈隔开
        leading.constant = state.isEditing ? (cornerRadius > 0 ? 12 - Self.tileMargin : 12) : 0
        backgroundConfiguration = background
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cardColor = nil
        markLayer.mask = nil
        markLayer.path = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMarkPath(animated: false)
    }

    func show(_ card: CardSummary, isMixed: Bool) {
        let shouldAnimate = window != nil && cardColor != card.color && card.color != nil && !UIAccessibility.isReduceMotionEnabled
        cardColor = card.color
        name.text = card.name
        balance.textColor = card.balance == 0 ? .secondaryLabel : .label
        balance.text = Format.money(card.balance, currency: card.currency, isMixed: isMixed)
        // 没读到卡号的用与数字等宽的短横占位
        number.text = "•••• " + (card.number?.suffix(4) ?? "\u{2012}\u{2012}\u{2012}\u{2012}")
        count.text = String(localized: "\(card.count) 条")
        readAt.text = Format.read(card.readAt)
        accessibilityLabel = [name.text, card.city, balance.text, card.number.map { String(localized: "尾号 \(String($0.suffix(4)))") }, count.text, readAt.text]
            .compactMap(\.self).joined(separator: ", ")
        setNeedsLayout()
        layoutIfNeeded()
        updateMarkPath(animated: shouldAnimate)
    }

    private func updateMarkPath(animated: Bool) {
        guard let hex = cardColor, let color = UIColor(hex: hex) else {
            markLayer.mask = nil
            markLayer.path = nil
            return
        }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let path = name.highlightPath(in: name)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        markLayer.fillColor = color.resolvedColor(with: traitCollection).withAlphaComponent(isDark ? 0.36 : 0.24).cgColor
        markLayer.path = path.cgPath
        CATransaction.commit()
        guard animated else { return }

        let bounds = path.bounds.insetBy(dx: -2, dy: -2)
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.anchorPoint = CGPoint(x: 0, y: 0.5)
        mask.position = CGPoint(x: bounds.minX, y: bounds.midY)
        mask.bounds = CGRect(origin: .zero, size: bounds.size)
        markLayer.mask = mask

        let wipe = CABasicAnimation(keyPath: "bounds.size.width")
        wipe.fromValue = 0
        wipe.toValue = bounds.width
        wipe.duration = 0.35
        wipe.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mask.add(wipe, forKey: "wipe")
    }
}

/// 计算荧光笔 / `<mark>` 的逐行路径，高度约为行高的 60%，贴近字脚。
private final class HighlightLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        numberOfLines = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func highlightPath(in targetView: UIView) -> UIBezierPath {
        let path = UIBezierPath()
        guard let text, !text.isEmpty, let font, bounds.width > 0 else { return path }
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = numberOfLines
        container.lineBreakMode = lineBreakMode
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)

        let range = manager.glyphRange(for: container)
        manager.enumerateLineFragments(forGlyphRange: range) { _, usedRect, _, _, _ in
            let height = usedRect.height * 0.6
            let bottomInset = usedRect.height * 0.04
            let rect = CGRect(x: usedRect.minX - 3, y: usedRect.maxY - height - bottomInset, width: usedRect.width + 6, height: height)
            path.append(UIBezierPath(roundedRect: self.convert(rect, to: targetView), cornerRadius: 2))
        }
        return path
    }
}
