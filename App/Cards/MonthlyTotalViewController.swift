import TransitKit
import UIKit

/// 本月累计与各档折扣。
final class MonthlyTotalViewController: RowsViewController {
    init(_ total: MonthlyTotal) {
        super.init(title: NameLanguage.ofApp(total.discount.name), sections: [
            (nil, [Row(title: String(localized: "本月累计"), content: { TierView(total) })]),
            (nil, [Row(title: String(localized: "优惠政策核对日期"), value: total.discount.checked)]),
        ], leading: 1)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 累计走到了哪一档。各档等宽，只有所在的一档按金额走一部分。
private final class TierView: UIView {
    private let total: MonthlyTotal
    private let stack = UIStackView()

    init(_ total: MonthlyTotal) {
        self.total = total
        super.init(frame: .zero)
        stack.axis = .vertical
        stack.spacing = 20
        fill(with: stack)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TierView, _) in view.arrange() }
        arrange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func arrange() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let figures = UIStackView(arrangedSubviews: [Self.figure(String(localized: "本月累计"), Format.total(total), .leading)])
        // 记录不全就不知道到了哪一档
        if total.isComplete { figures.addArrangedSubview(Self.figure(String(localized: "下次乘车"), Format.discount(total.tier.percent), isLarge ? .leading : .trailing)) }
        figures.axis = isLarge ? .vertical : .horizontal
        figures.distribution = isLarge ? .fill : .equalSpacing
        figures.spacing = 12
        stack.addArrangedSubview(figures)

        let tiers = total.discount.tiers
        let current = tiers.lastIndex { $0.from <= total.amount } ?? 0
        let steps = UIStackView(arrangedSubviews: tiers.indices.map { index in
            let isCurrent = total.isComplete && index == current
            let name = UILabel.make(Format.discount(tiers[index].percent), .digits(.subheadline, weight: isCurrent ? .semibold : .regular),
                                    isCurrent ? .accent : .secondaryLabel, lines: 1)
            let from = UILabel.make("¥\(tiers[index].from / 100)", .digits(.caption1), .secondaryLabel, lines: 1)
            var share: CGFloat = index < current ? 1 : 0
            if index == current {
                share = index + 1 < tiers.count ? CGFloat(total.amount - tiers[index].from) / CGFloat(tiers[index + 1].from - tiers[index].from) : 1
            }
            // 字特别大时一档一行，不画进度
            let step = UIStackView(arrangedSubviews: isLarge ? [from, name] : [name, BarView(share, track: .systemFill, height: 8), from])
            step.axis = isLarge ? .horizontal : .vertical
            step.distribution = isLarge ? .equalSpacing : .fill
            step.spacing = 6
            step.isAccessibilityElement = true
            step.accessibilityLabel = Format.tier(from: tiers[index].from, tiers[index].percent)
            if isCurrent { step.accessibilityTraits = .selected }
            return step
        })
        steps.axis = isLarge ? .vertical : .horizontal
        steps.distribution = isLarge ? .fill : .fillEqually
        steps.spacing = isLarge ? 8 : 4
        stack.addArrangedSubview(steps)
        if let next = Format.nextTier(total) { stack.addArrangedSubview(UILabel.make(next, .digits(.headline, weight: .semibold))) }
    }

    private static func figure(_ title: String, _ value: String, _ side: UIStackView.Alignment) -> UIView {
        let number = UILabel.make(value, .figure, lines: 1)
        let stack = UIStackView(arrangedSubviews: [.make(title, .preferredFont(forTextStyle: .footnote), .secondaryLabel), number])
        stack.axis = .vertical
        stack.alignment = side
        stack.spacing = 3
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = "\(title) \(value)"
        return stack
    }
}
