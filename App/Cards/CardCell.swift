import TransitKit
import UIKit

/// 列表里的一张卡，由卡内原文算出，也用来排序。
struct CardSummary: Hashable {
    var name: String
    var number: String?
    var balance: Int?
    var currency: String
    var readAt: Date
    var count: Int
    /// 发卡城市，用来排序
    var city: String?

    init?(_ card: SavedCard, decoder: CardDecoder) {
        let wallets = decoder.wallets(card.snapshot)
        guard let wallet = wallets.first else { return nil }
        name = card.name ?? wallet.name
        number = wallet.number
        balance = wallet.balance
        currency = wallet.currency
        readAt = card.snapshot.readAt
        count = wallets.reduce(0) { $0 + $1.events.count }
        if let feliCa = card.snapshot.feliCa {
            city = feliCa.currency == "JPY" ? "日本" : feliCa.currency == "HKD" ? "香港" : nil
        } else {
            city = wallet.homeCity.flatMap(StationDatabase.shared.cityName)
        }
    }
}

enum CardOrder: String, CaseIterable {
    case name, city, number, readAt, count, balance

    var title: String {
        switch self {
        case .name: "卡名"
        case .city: "城市"
        case .number: "卡号"
        case .readAt: "读取时间"
        case .count: "记录数"
        case .balance: "余额"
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
            order = Self.compare(x, y)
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
    private let name = UILabel()
    private let balance = UILabel()
    private let number = UILabel()
    private let count = UILabel()
    private let readAt = UILabel()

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
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            bottom,
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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
        if state.isSelected, !state.isHighlighted { background.backgroundColor = .systemGray5 }
        backgroundConfiguration = background
    }

    func show(_ card: CardSummary) {
        name.text = card.name
        balance.textColor = card.balance == 0 ? .secondaryLabel : .label
        balance.text = Format.money(card.balance, currency: card.currency)
        // 没读到卡号的用与数字等宽的短横占位
        number.text = "•••• " + (card.number?.suffix(4) ?? "\u{2012}\u{2012}\u{2012}\u{2012}")
        count.text = "\(card.count) 条"
        readAt.text = Format.read(card.readAt)
        accessibilityLabel = [name.text, card.city, balance.text, card.number.map { "尾号 " + $0.suffix(4) }, count.text, readAt.text]
            .compactMap(\.self).joined(separator: ", ")
    }
}
