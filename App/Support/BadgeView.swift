import TransitKit
import UIKit

/// 圆角标签：进出站、上下车，或有标志色的线路。出站照重庆轨道交通的导向标志用黄底黑字；进站只写灰字，免得一行里颜色太多。
final class BadgeView: UIView {
    private let label = UILabel()
    private let inset: CGSize
    private var sides: [NSLayoutConstraint] = []

    init(font: UIFont, inset: CGSize) {
        self.inset = inset
        super.init(frame: .zero)
        label.font = font
        label.textColor = .black
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        layer.cornerCurve = .continuous
        sides = [label.leadingAnchor.constraint(equalTo: leadingAnchor), trailingAnchor.constraint(equalTo: label.trailingAnchor)]
        for side in sides { side.constant = inset.width }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: inset.height),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset.height),
        ] + sides)
        for view in [self, label] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
    }

    /// 详情页顶上用的大号
    static func large() -> BadgeView {
        BadgeView(font: UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold)), inset: CGSize(width: 10, height: 4))
    }

    /// 与正文并排的中号
    static func medium() -> BadgeView {
        BadgeView(font: UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold)), inset: CGSize(width: 7, height: 2))
    }

    /// 列表行里用的小号
    static func small() -> BadgeView {
        BadgeView(font: UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .semibold)), inset: CGSize(width: 5, height: 1))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var forFirstBaselineLayout: UIView { label }
    override var forLastBaselineLayout: UIView { label }

    /// 字加四周留边，自己排版的地方用
    var size: CGSize {
        let text = label.intrinsicContentSize
        return CGSize(width: text.width + sides[0].constant * 2, height: text.height + inset.height * 2)
    }

    func show(_ event: Event) {
        guard let direction = event.direction else { return }
        label.text = event.directionName
        switch direction {
        case .entry, .businessCheck, .monthlyReset: (backgroundColor, label.textColor) = (nil, .secondaryLabel)
        // 取消进站也是出了站
        case .exit, .cancelledEntry:(backgroundColor, label.textColor) = (UIColor(rgb: 0xFFD100), .black)
        }
        // 没有底色时两边不必留空
        for side in sides { side.constant = backgroundColor == nil ? 0 : inset.width }
    }

    /// 线路：标志色作底，一般写白字，底色太浅的才写黑字
    func show(_ line: LocalizedName, color rgb: UInt32) {
        label.textColor = Self.isLight(rgb) ? .black : .white
        label.show(line.text, names: [line])
        backgroundColor = .line(rgb)
        // 进出站一定写全，线路名太长时可以截断
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    /// 底色浅到白字看不清：APCA 的 Lc 不到 37 左右。只按 Lc 比大小，亮度过了 0.36 就该换黑字，
    /// 但重庆环线（白字 43、黑字 65）这样的橙黄底，看着还是白字合适，rmg-palette 配的也是白字
    private static func isLight(_ rgb: UInt32) -> Bool {
        let parts = [16, 8, 0].map { shift -> Double in
            let value = Double(rgb >> UInt32(shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2] > 0.53
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height * 0.3, 8)
    }
}

/// 站名之外的线路，有标志色的画成标签，没有的照常写黑字。两头不同线时中间画箭头，没有线路时不显示
final class LineBadges: UIStackView {
    private let makeBadge: () -> BadgeView
    private let font: UIFont
    private(set) var text = ""

    init(font: UIFont, badge: @escaping () -> BadgeView) {
        (self.font, makeBadge) = (font, badge)
        super.init(frame: .zero)
        spacing = 4
        alignment = .center
        isHidden = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    /// 各部分加起来的大小，自己排版的地方用
    var size: CGSize {
        guard !isHidden else { return .zero }
        let sizes = arrangedSubviews.map { ($0 as? BadgeView)?.size ?? $0.intrinsicContentSize }
        return CGSize(width: sizes.map(\.width).reduce(spacing * CGFloat(sizes.count - 1), +), height: sizes.map(\.height).max() ?? 0)
    }

    func show(_ stops: [Stop]) {
        var lines: [(name: LocalizedName, color: UInt32?)] = []
        for stop in stops {
            guard let name = stop.localizedSecondaryLine, name.text != lines.last?.name.text else { continue }
            lines.append((name, stop.lineColor))
        }
        for view in arrangedSubviews { view.removeFromSuperview() }
        isHidden = lines.isEmpty
        text = lines.map(\.name.text).joined(separator: " → ")
        for (index, line) in lines.enumerated() {
            if index > 0 { addArrangedSubview(UILabel.make("→", font, .secondaryLabel, lines: 1)) }
            if let color = line.color {
                let badge = makeBadge()
                badge.show(line.name, color: color)
                addArrangedSubview(badge)
            } else {
                addArrangedSubview(UILabel.make(line.name.text, font, lines: 1, names: [line.name]))
            }
        }
    }
}
