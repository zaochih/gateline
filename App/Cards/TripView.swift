import TransitKit
import UIKit

/// 一趟车，像车票：左边进站，右边出站，中间是用时。
final class TripView: UIView {
    private let row = UIStackView()
    private let from: UIStackView
    private let to: UIStackView
    private let duration = UILabel.make("", .digits(.footnote), .secondaryLabel, lines: 1)
    private let arrow = ArrowView()
    private var equalWidths: NSLayoutConstraint!
    private var fullHeight: NSLayoutConstraint!

    init(entry: Event, exit: Event) {
        (from, to) = (Self.end(entry), Self.end(exit))
        super.init(frame: .zero)
        duration.text = Format.duration(from: entry.date, to: exit.date)
        duration.setContentCompressionResistancePriority(.required, for: .horizontal)
        let middle = UIStackView(arrangedSubviews: [duration, arrow])
        middle.axis = .vertical
        middle.spacing = 3
        // 两头各自靠顶，用时和箭头合成一块，与整行上下居中
        let center = UIView()
        middle.translatesAutoresizingMaskIntoConstraints = false
        center.addSubview(middle)
        for view in [from, center, to] { row.addArrangedSubview(view) }
        fill(with: row)
        fullHeight = center.heightAnchor.constraint(equalTo: row.heightAnchor)
        equalWidths = from.widthAnchor.constraint(equalTo: to.widthAnchor)
        let width = middle.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        // 多出来的地方归两头，中间只占够用的宽
        middle.setContentHuggingPriority(.required, for: .horizontal)
        let snug = middle.widthAnchor.constraint(equalToConstant: 0)
        snug.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width, snug,
            middle.leadingAnchor.constraint(equalTo: center.leadingAnchor),
            middle.trailingAnchor.constraint(equalTo: center.trailingAnchor),
            middle.centerYAnchor.constraint(equalTo: center.centerYAnchor),
            middle.topAnchor.constraint(greaterThanOrEqualTo: center.topAnchor),
        ])

        isAccessibilityElement = true
        accessibilityLabel = ([entry, exit].map { event in
            [event.stop.title, event.stop.secondaryLine, event.direction?.name, Format.clock(event.date)].compactMap(\.self).joined(separator: " ")
        } + [duration.text ?? ""]).joined(separator: ", ")
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TripView, _) in view.arrange() }
        arrange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 字特别大时左右摆不下，改成上下
    private func arrange() {
        let isStacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        equalWidths.isActive = !isStacked
        fullHeight.isActive = !isStacked
        row.axis = isStacked ? .vertical : .horizontal
        row.alignment = isStacked ? .fill : .top
        row.spacing = isStacked ? 14 : 12
        arrow.isHidden = isStacked
        duration.textAlignment = isStacked ? .natural : .center
        for case let label as UILabel in to.arrangedSubviews { label.textAlignment = isStacked ? .natural : .right }
        Self.alignInk(from)
        if isStacked { Self.alignInk(to) } else { to.arrangedSubviews[0].transform = .identity }
    }

    /// 大号数字左侧自带的空比站名宽，挪一点，笔画才对得齐
    private static func alignInk(_ end: UIStackView) {
        let labels = end.arrangedSubviews.compactMap { $0 as? UILabel }
        func inset(_ label: UILabel) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: label.text ?? "", attributes: [.font: label.font!]))
            return CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).minX
        }
        labels[0].transform = CGAffineTransform(translationX: inset(labels[1]) - inset(labels[0]), y: 0)
    }

    private static func end(_ event: Event) -> UIStackView {
        let time = UILabel.make(Format.clock(event.date), .figure, lines: 1)
        let stack = UIStackView(arrangedSubviews: [time, .make(event.stop.title, .preferredFont(forTextStyle: .headline))])
        if let line = event.stop.secondaryLine { stack.addArrangedSubview(UILabel.make(line, .preferredFont(forTextStyle: .footnote), .secondaryLabel)) }
        // 占满整栏，也不与用时争宽，长站名才算得出折几行
        for label in stack.arrangedSubviews { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 2
        return stack
    }
}

private final class ArrowView: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 10) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let shape = layer as? CAShapeLayer else { return }
        let (end, middle) = (bounds.maxX - 1, bounds.midY)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1, y: middle))
        path.addLine(to: CGPoint(x: end, y: middle))
        path.move(to: CGPoint(x: end - 4, y: middle - 4))
        path.addLine(to: CGPoint(x: end, y: middle))
        path.addLine(to: CGPoint(x: end - 4, y: middle + 4))
        shape.path = path.cgPath
        shape.fillColor = nil
        shape.lineWidth = 2
        shape.lineCap = .round
        shape.lineJoin = .round
        shape.strokeColor = UIColor.accent.resolvedColor(with: traitCollection).cgColor
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ArrowView, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
