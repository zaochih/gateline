import UIKit

/// 按比例填色的横条。
final class BarView: UIView {
    private let share: CGFloat
    private let height: CGFloat
    private let done = UIView()

    init(_ share: CGFloat, track: UIColor, height: CGFloat) {
        (self.share, self.height) = (share, height)
        super.init(frame: .zero)
        backgroundColor = track
        clipsToBounds = true
        layer.cornerRadius = height / 2
        done.backgroundColor = .accent
        addSubview(done)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }

    override func layoutSubviews() {
        super.layoutSubviews()
        done.frame = CGRect(x: 0, y: 0, width: bounds.width * share, height: bounds.height)
    }
}

/// 排名。名字底下的横条按第一名的比例画，次数写在横条末尾，长短与数字连着看
final class RankList: UIView {
    struct Item {
        var name: String
        var names: [LocalizedName] = []
        /// 线路的标志色，有的把名字画成标签
        var line: UInt32?
        var caption: String?
        var count: Int
        /// 横条的颜色
        var color = UIColor.systemGray3
        var action: () -> Void = {}
    }

    init(items: [Item], unit: (Int) -> String, most: Int) {
        super.init(frame: .zero)
        let stack = UIStackView(arrangedSubviews: items.map { item in
            let name: UIView
            if let line = item.line, let text = item.names.first {
                let badge = BadgeView.medium()
                badge.show(text, color: line)
                name = badge
            } else {
                name = UILabel.make(item.name, .preferredFont(forTextStyle: .body), names: item.names)
            }
            name.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            var parts = [name]
            if let caption = item.caption {
                let label = UILabel.make(caption, .preferredFont(forTextStyle: .footnote), .secondaryLabel, lines: 1)
                label.setContentHuggingPriority(.required, for: .horizontal)
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                parts.append(label)
            }
            // 空白都归最后这一格
            let title = UIStackView(arrangedSubviews: parts + [UIView()])
            title.alignment = .firstBaseline
            title.spacing = 8
            let texts = UIStackView(arrangedSubviews: [title, CountBar(CGFloat(item.count) / CGFloat(most), text: unit(item.count), longest: unit(most), color: item.color)])
            texts.axis = .vertical
            texts.spacing = 4
            let row = UIStackView(arrangedSubviews: [texts, .chevron()])
            row.alignment = .center
            row.spacing = 12
            return TapView(row, label: [item.name, item.caption, unit(item.count)].compactMap(\.self).joined(separator: ", "), margins: CGSize(width: 20, height: 9), action: item.action)
        })
        stack.axis = .vertical
        stack.spacing = 18
        fill(with: stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 横条，次数跟在末尾
private final class CountBar: UIView {
    private let share: CGFloat
    private let label: UILabel
    /// 最大的次数，给它留出位置，各行的横条才按同一个比例
    private let longest: UILabel
    private let bar = UIView()

    init(_ share: CGFloat, text: String, longest: String, color: UIColor) {
        self.share = share
        label = .make(text, .digits(.footnote), .secondaryLabel, lines: 1)
        self.longest = .make(longest, .digits(.footnote), lines: 1)
        super.init(frame: .zero)
        bar.backgroundColor = color
        bar.layer.cornerRadius = 3
        for view in [bar, label] { addSubview(view) }
        self.longest.isHidden = true
        addSubview(self.longest) // 跟着系统字号变
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: CountBar, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: label.intrinsicContentSize.height) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = label.intrinsicContentSize
        let width = max(6, (bounds.width - max(size.width, longest.intrinsicContentSize.width) - 8) * share)
        bar.frame = CGRect(x: 0, y: (bounds.height - 6) / 2, width: width, height: 6)
        label.frame = CGRect(x: width + 8, y: 0, width: size.width, height: bounds.height)
    }
}

extension UIView {
    /// 行末的小箭头，表示点得开
    fileprivate static func chevron() -> UIView {
        let view = UIImageView(image: UIImage(systemName: "chevron.forward", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .small).applying(UIImage.SymbolConfiguration(weight: .semibold))))
        view.tintColor = .tertiaryLabel
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }
}

/// 点得开的一块，按住时内容变淡。不用 `UIControl`，免得从上面开始滑时滚不动列表。
private final class TapView: UIView {
    private let margins: CGSize
    private let action: () -> Void

    /// `margins` 是可点的范围比内容多出来的
    init(_ content: UIView, label: String, margins: CGSize, action: @escaping () -> Void) {
        (self.margins, self.action) = (margins, action)
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(open)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func open() { action() }

    override func accessibilityActivate() -> Bool {
        action()
        return true
    }

    /// 行与行之间的空也算
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -margins.width, dy: -margins.height).contains(point) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { alpha = 0.4 }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { fade() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { fade() }
    private func fade() { UIView.animate(withDuration: 0.3) { self.alpha = 1 } }
}

extension NSAttributedString {
    /// 后面带一个小箭头，表示点得开
    fileprivate static func opening(_ text: String, _ font: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text + " ", attributes: [.font: font])
        let image = UIImage(systemName: "chevron.forward", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small).applying(UIImage.SymbolConfiguration(weight: .semibold)))
        if let image { result.append(NSAttributedString(attachment: NSTextAttachment(image: image.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)))) }
        return result
    }
}

/// 几个「最」，短的一行两个。
final class HighlightsView: UIView {
    struct Item {
        var title: String
        var value: String
        var detail: String?
        /// 车站写在 `value` 或 `detail` 里，用哪种字形
        var names: [LocalizedName] = []
        var action: (() -> Void)?
    }

    private let route: Item?
    private let longest: Item?
    private let items: [Item]
    private let stack = UIStackView()

    /// 内容有多宽，由页面在排版前告诉。`route` 与 `longest` 都放得进半行时并排，否则各占一行
    var width: CGFloat = 0 {
        didSet { if width != oldValue, isPaired != fitsPair { arrange() } }
    }
    private var isPaired = false

    init(route: Item?, longest: Item?, items: [Item]) {
        (self.route, self.longest, self.items) = (route, longest, items)
        super.init(frame: .zero)
        stack.axis = .vertical
        stack.spacing = 20
        fill(with: stack)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: HighlightsView, _) in view.arrange() }
        arrange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func arrange() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        isPaired = fitsPair
        if isPaired, let route, let longest {
            stack.addArrangedSubview(Self.row([route, longest].map { Self.cell($0, .title2, 22, lines: 1) }))
        } else {
            if let route { stack.addArrangedSubview(Self.cell(route, .title3, 20, lines: 0)) }
            if let longest { stack.addArrangedSubview(Self.cell(longest, .title2, 22, lines: 1)) }
        }
        let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2
        for start in stride(from: 0, to: items.count, by: columns) {
            stack.addArrangedSubview(Self.row((start..<start + columns).map { items.indices.contains($0) ? Self.cell(items[$0], .title2, 22, lines: 1) : UIView() }))
        }
    }

    private static let gap: CGFloat = 16

    private static func row(_ cells: [UIView]) -> UIView {
        let row = UIStackView(arrangedSubviews: cells)
        row.distribution = .fillEqually
        row.alignment = .top
        row.spacing = gap
        return row
    }

    private var fitsPair: Bool {
        guard let route, let longest, !traitCollection.preferredContentSizeCategory.isAccessibilityCategory else { return false }
        let half = (width - Self.gap) / 2
        return [route, longest].allSatisfy { item in
            Self.labels(item, .title2, 22, lines: 1).allSatisfy { $0.intrinsicContentSize.width <= half }
        }
    }

    private static func labels(_ item: Item, _ style: UIFont.TextStyle, _ size: CGFloat, lines: Int) -> [UILabel] {
        let font = UIFontMetrics(forTextStyle: style).scaledFont(for: .rounded(size, weight: .semibold))
        var labels = [UILabel.make(item.title, .preferredFont(forTextStyle: .footnote), .secondaryLabel), .make(item.value, font, lines: lines, names: item.names)]
        if let detail = item.detail { labels.append(.make(detail, .preferredFont(forTextStyle: .footnote), .secondaryLabel, names: item.names)) }
        return labels
    }

    private static func cell(_ item: Item, _ style: UIFont.TextStyle, _ size: CGFloat, lines: Int) -> UIView {
        let labels = labels(item, style, size, lines: lines)
        let cell = UIStackView(arrangedSubviews: labels)
        cell.axis = .vertical
        cell.spacing = 3
        let label = [item.title, item.value, item.detail].compactMap(\.self).joined(separator: ", ")
        if let action = item.action {
            labels[0].attributedText = .opening(item.title, labels[0].font)
            return TapView(cell, label: label, margins: CGSize(width: 8, height: 8), action: action)
        }
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = label
        return cell
    }
}
