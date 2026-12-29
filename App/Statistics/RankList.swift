import UIKit

/// 按比例填色的横条。没有底色时两头都是圆的。
final class BarView: UIView {
    private let share: CGFloat
    private let height: CGFloat
    private let done = UIView()

    init(_ share: CGFloat, color: UIColor = .accent, track: UIColor? = nil, height: CGFloat) {
        (self.share, self.height) = (share, height)
        super.init(frame: .zero)
        backgroundColor = track
        clipsToBounds = true
        layer.cornerRadius = height / 2
        done.backgroundColor = color
        if track == nil { done.layer.cornerRadius = height / 2 }
        addSubview(done)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width * share
        done.frame = CGRect(x: 0, y: 0, width: backgroundColor == nil ? max(height, width) : width, height: bounds.height)
    }
}

/// 排名，名字底下细条的长短按第一名的比例画。
final class RankList: UIView {
    struct Item {
        var name: String
        var caption: String?
        var count: Int
        var color = UIColor.accent
        var action: () -> Void = {}
    }

    init(items: [Item], unit: String, most: Int) {
        super.init(frame: .zero)
        let stack = UIStackView(arrangedSubviews: items.map { item in
            let count = UILabel.make("\(item.count) \(unit)", .digits(.body), .secondaryLabel, lines: 1)
            var labels = [UILabel.make(item.name, .preferredFont(forTextStyle: .body))]
            if let caption = item.caption { labels.append(.make(caption, .preferredFont(forTextStyle: .footnote), .secondaryLabel, lines: 1)) }
            for label in labels.dropFirst() + [count] {
                label.setContentHuggingPriority(.required, for: .horizontal)
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            labels[0].setContentHuggingPriority(.defaultHigh, for: .horizontal)
            count.attributedText = .opening(count.text!, count.font)
            // 空白都归中间这一格
            let line = UIStackView(arrangedSubviews: labels + [UIView(), count])
            line.alignment = .firstBaseline
            line.spacing = 8
            let row = UIStackView(arrangedSubviews: [line, BarView(CGFloat(item.count) / CGFloat(most), color: item.color, height: 4)])
            row.axis = .vertical
            row.spacing = 6
            return TapView(row, label: (labels.compactMap(\.text) + ["\(item.count) \(unit)"]).joined(separator: ", "), margins: CGSize(width: 20, height: 9), action: item.action)
        })
        stack.axis = .vertical
        stack.spacing = 18
        fill(with: stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 点得开的一块，按住时垫一层灰底。不用 `UIControl`，免得从上面开始滑时滚不动列表。
private final class TapView: UIView {
    private let margins: CGSize
    private let action: () -> Void
    private let highlight = UIView()

    /// `margins` 是灰底比内容多出来的
    init(_ content: UIView, label: String, margins: CGSize, action: @escaping () -> Void) {
        (self.margins, self.action) = (margins, action)
        super.init(frame: .zero)
        highlight.backgroundColor = .systemGray5
        highlight.alpha = 0
        addSubview(highlight)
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

    override func layoutSubviews() {
        super.layoutSubviews()
        highlight.frame = bounds.insetBy(dx: -margins.width, dy: -margins.height)
    }

    /// 行与行之间的空也算
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { highlight.frame.contains(point) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { highlight.alpha = 1 }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { fade() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { fade() }
    private func fade() { UIView.animate(withDuration: 0.3) { self.highlight.alpha = 0 } }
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
        var action: (() -> Void)?
    }

    private let route: Item?
    private let longest: Item?
    private let items: [Item]
    private let stack = UIStackView()

    /// `route` 的两个站名放不进半行，单独占一行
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
        if let route { stack.addArrangedSubview(Self.cell(route, .title3, 20, lines: 0)) }
        if let longest { stack.addArrangedSubview(Self.cell(longest, .title2, 22, lines: 1)) }
        let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2
        for start in stride(from: 0, to: items.count, by: columns) {
            let row = UIStackView(arrangedSubviews: (start..<start + columns).map { items.indices.contains($0) ? Self.cell(items[$0], .title2, 22, lines: 1) : UIView() })
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 16
            stack.addArrangedSubview(row)
        }
    }

    private static func cell(_ item: Item, _ style: UIFont.TextStyle, _ size: CGFloat, lines: Int) -> UIView {
        let font = UIFontMetrics(forTextStyle: style).scaledFont(for: .rounded(size, weight: .semibold))
        var labels = [UILabel.make(item.title, .preferredFont(forTextStyle: .footnote), .secondaryLabel), .make(item.value, font, lines: lines)]
        if let detail = item.detail { labels.append(.make(detail, .preferredFont(forTextStyle: .footnote), .secondaryLabel)) }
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
