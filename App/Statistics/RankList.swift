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
            // 空白都归中间这一格
            let line = UIStackView(arrangedSubviews: labels + [UIView(), count])
            line.alignment = .firstBaseline
            line.spacing = 8
            let row = UIStackView(arrangedSubviews: [line, BarView(CGFloat(item.count) / CGFloat(most), color: item.color, height: 4)])
            row.axis = .vertical
            row.spacing = 6
            row.isAccessibilityElement = true
            row.accessibilityLabel = (labels + [count]).compactMap(\.text).joined(separator: ", ")
            return row
        })
        stack.axis = .vertical
        stack.spacing = 18
        fill(with: stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 几个「最」，短的一行两个。
final class HighlightsView: UIView {
    struct Item {
        var title: String
        var value: String
        var detail: String?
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
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = labels.compactMap(\.text).joined(separator: ", ")
        return cell
    }
}
