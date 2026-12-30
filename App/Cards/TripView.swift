import TransitKit
import UIKit

/// 一趟车：上面进站或上车，下面出站或下车，中间是用时。时间在左，站名占右边一整行，再长也少折行
final class TripView: UIView {
    /// 时间与站名的间距
    fileprivate static let gap: CGFloat = 14

    private let row = UIStackView()
    private let from: TripEnd
    private let to: TripEnd
    private let duration = UILabel.make("", .digits(.footnote), .secondaryLabel, lines: 1)
    private let arrow = ArrowView()
    /// 箭头不在行里，放在两个时间的正中间
    private let space = UILayoutGuide()
    private var aligned: [NSLayoutConstraint] = []

    init(entry: Event, exit: Event) {
        // 一条线坐到底的，线路只在中间写一次
        let isDirect = entry.secondaryLine == exit.secondaryLine
        (from, to) = (TripEnd(entry, showsLine: !isDirect), TripEnd(exit, showsLine: !isDirect))
        super.init(frame: .zero)
        duration.text = Format.duration(from: entry.date, to: exit.date)
        if isDirect, let color = exit.stop.lineColor { arrow.color = .line(color) }
        let details = UIStackView(arrangedSubviews: [isDirect ? TripEnd.line(of: exit) : nil, duration].compactMap(\.self))
        details.spacing = 8
        details.alignment = .center
        // 包一层，才能不从最左边写起
        let middle = UIView()
        details.translatesAutoresizingMaskIntoConstraints = false
        middle.addSubview(details)
        let edge = details.leadingAnchor.constraint(equalTo: middle.leadingAnchor)
        edge.priority = .defaultHigh // 与站名对齐时让位
        NSLayoutConstraint.activate([
            edge,
            details.topAnchor.constraint(equalTo: middle.topAnchor),
            details.bottomAnchor.constraint(equalTo: middle.bottomAnchor),
            details.trailingAnchor.constraint(lessThanOrEqualTo: middle.trailingAnchor),
        ])
        for view in [from, middle, to] { row.addArrangedSubview(view) }
        row.axis = .vertical
        fill(with: row)
        addLayoutGuide(space)
        arrow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(arrow)
        aligned = [
            // 两个时间一样宽，站名才对得齐
            from.time.widthAnchor.constraint(equalTo: to.time.widthAnchor),
            details.leadingAnchor.constraint(equalTo: from.name.leadingAnchor),
            space.topAnchor.constraint(equalTo: from.time.bottomAnchor),
            space.bottomAnchor.constraint(equalTo: to.time.topAnchor),
            arrow.centerYAnchor.constraint(equalTo: space.centerYAnchor),
            arrow.leadingAnchor.constraint(equalTo: from.time.leadingAnchor),
            arrow.trailingAnchor.constraint(equalTo: from.time.trailingAnchor),
        ]

        isAccessibilityElement = true
        accessibilityLabel = ([entry, exit].map { event in
            [event.stop.name, event.secondaryLine, event.directionName, Format.clock(event.date)].compactMap(\.self).joined(separator: " ")
        } + [duration.text ?? ""]).joined(separator: ", ")
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TripView, _) in view.arrange() }
        arrange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 字特别大时一行摆不下，时间放到站名上面
    private func arrange() {
        let isStacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        NSLayoutConstraint.deactivate(aligned)
        row.spacing = isStacked ? 14 : 8
        arrow.isHidden = isStacked
        for end in [from, to] { end.arrange(isStacked: isStacked) }
        if !isStacked { NSLayoutConstraint.activate(aligned) }
    }
}

/// 一趟车的一头：时间、站名与线路
private final class TripEnd: UIStackView {
    let time: UILabel
    let name = UILabel()
    private let event: Event

    init(_ event: Event, showsLine: Bool) {
        self.event = event
        time = .make(Format.clock(event.date), .figure, lines: 1)
        super.init(frame: .zero)
        name.font = .preferredFont(forTextStyle: .headline)
        name.numberOfLines = 0
        name.adjustsFontForContentSizeCategory = true
        let texts = UIStackView(arrangedSubviews: [name])
        if showsLine, let line = Self.line(of: event) { texts.addArrangedSubview(line) }
        texts.axis = .vertical
        texts.alignment = .leading
        texts.spacing = 4
        for view in [time, texts] { addArrangedSubview(view) }
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    /// 线路。没有的写第几站
    static func line(of event: Event) -> UIView? {
        let badges = LineBadges(font: .preferredFont(forTextStyle: .footnote), badge: BadgeView.small)
        badges.show([event.stop])
        guard badges.isHidden else { return badges }
        return event.secondaryLine.map { UILabel.make($0, .preferredFont(forTextStyle: .footnote), .secondaryLabel, names: event.lineNames) }
    }

    func arrange(isStacked: Bool) {
        axis = isStacked ? .vertical : .horizontal
        alignment = isStacked ? .leading : .firstBaseline
        spacing = isStacked ? 2 : TripView.gap
        // 与站名并排时用一样大的字，上下沿才都对得齐
        time.font = isStacked ? .figure : .digits(.headline, weight: .semibold)
        // 取消进站就在进站那一站，不必再写一遍站名
        if event.direction == .cancelledEntry { name.text = event.directionName } else { name.show(event.stop.name, names: event.placeNames) }
        if !isStacked { name.keepLastWords() }
    }
}

/// 从上一站指向下一站
private final class ArrowView: UIView {
    var color = UIColor.accent

    override class var layerClass: AnyClass { CAShapeLayer.self }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 22) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let shape = layer as? CAShapeLayer else { return }
        let (end, middle) = (bounds.maxY - 1, bounds.midX)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: middle, y: 1))
        path.addLine(to: CGPoint(x: middle, y: end))
        path.move(to: CGPoint(x: middle - 4, y: end - 4))
        path.addLine(to: CGPoint(x: middle, y: end))
        path.addLine(to: CGPoint(x: middle + 4, y: end - 4))
        shape.path = path.cgPath
        shape.fillColor = nil
        shape.lineWidth = 2
        shape.lineCap = .round
        shape.lineJoin = .round
        shape.strokeColor = color.resolvedColor(with: traitCollection).cgColor
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ArrowView, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
