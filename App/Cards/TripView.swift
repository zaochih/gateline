import TransitKit
import UIKit

/// 一趟车：两头是站点，中间一段线，仿「地图」的公共交通路线。
final class TripView: UIView {
    private let first = TripView.dot()
    private let last = TripView.dot()
    private let rail = UIView()

    init(entry: Event, exit: Event) {
        super.init(frame: .zero)
        let duration = UILabel()
        duration.text = Format.duration(from: entry.date, to: exit.date)
        duration.font = .digits(.footnote)
        duration.textColor = .secondaryLabel
        duration.adjustsFontForContentSizeCategory = true

        let (from, to) = (Self.stop(entry), Self.stop(exit))
        let stack = UIStackView(arrangedSubviews: [from, duration, to])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        rail.backgroundColor = .accent
        rail.layer.cornerRadius = 2
        for view in [rail, first, last, stack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let (fromTitle, toTitle) = (from.arrangedSubviews[0], to.arrangedSubviews[0])
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 48),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            first.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 26),
            first.centerYAnchor.constraint(equalTo: fromTitle.centerYAnchor),
            last.centerXAnchor.constraint(equalTo: first.centerXAnchor),
            last.centerYAnchor.constraint(equalTo: toTitle.centerYAnchor),
            rail.centerXAnchor.constraint(equalTo: first.centerXAnchor),
            rail.widthAnchor.constraint(equalToConstant: 4),
            rail.topAnchor.constraint(equalTo: first.centerYAnchor),
            rail.bottomAnchor.constraint(equalTo: last.centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = [entry, exit].map { event in
            [event.stop.title, event.stop.secondaryLine, event.direction?.name, Format.time(event.date)].compactMap(\.self).joined(separator: " ")
        }.joined(separator: ", ") + ", " + (duration.text ?? "")
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TripView, _) in view.updateDots() }
        updateDots()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateDots() {
        for dot in [first, last] { dot.layer.borderColor = UIColor.accent.resolvedColor(with: traitCollection).cgColor }
    }

    private static func dot() -> UIView {
        let dot = UIView()
        dot.backgroundColor = .secondarySystemGroupedBackground
        dot.layer.cornerRadius = 7
        dot.layer.borderWidth = 3
        dot.widthAnchor.constraint(equalToConstant: 14).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 14).isActive = true
        return dot
    }

    private static func stop(_ event: Event) -> UIStackView {
        let title = UILabel()
        title.text = event.stop.title
        title.font = .preferredFont(forTextStyle: .headline)
        title.numberOfLines = 0
        title.adjustsFontForContentSizeCategory = true

        let time = UILabel()
        time.text = Format.time(event.date)
        time.font = .digits(.footnote)
        time.textColor = .secondaryLabel
        time.adjustsFontForContentSizeCategory = true
        let badge = BadgeView.small()
        if let direction = event.direction { badge.show(direction) }
        let line = UILabel()
        line.text = event.stop.secondaryLine
        line.font = .digits(.footnote)
        line.textColor = .secondaryLabel
        line.adjustsFontForContentSizeCategory = true
        let detail = UIStackView(arrangedSubviews: [time, badge, line])
        detail.spacing = 6
        detail.alignment = .firstBaseline

        let stack = UIStackView(arrangedSubviews: [title, detail])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        return stack
    }
}
