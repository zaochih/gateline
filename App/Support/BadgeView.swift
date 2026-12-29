import TransitKit
import UIKit

/// 进出站的圆角标签。配色取自重庆轨道交通的导向标志：进站白底黑字，出站黄底黑字。
final class BadgeView: UIView {
    private let label = UILabel()

    init(font: UIFont, inset: CGSize) {
        super.init(frame: .zero)
        label.font = font
        label.textColor = .black
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / max(traitCollection.displayScale, 2)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: inset.height),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset.height),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset.width),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset.width),
        ])
        for view in [self, label] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: BadgeView, _) in view.updateBorder() }
    }

    /// 列表行里用的小号
    static func small() -> BadgeView {
        BadgeView(font: UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .semibold)), inset: CGSize(width: 5, height: 1))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var forFirstBaselineLayout: UIView { label }
    override var forLastBaselineLayout: UIView { label }

    private var border = UIColor.clear

    func show(_ direction: Direction) {
        label.text = direction.name
        switch direction {
        case .entry: (backgroundColor, border) = (.white, .opaqueSeparator)
        case .exit: (backgroundColor, border) = (UIColor(rgb: 0xFFD100), .clear)
        }
        updateBorder()
    }

    private func updateBorder() { layer.borderColor = border.resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height * 0.3, 8)
    }
}
