import UIKit

/// 底部的提示条：操作立刻生效，倒计时内可以撤销。做法同 JiaoshangBus。
final class Toast: UIView {
    private static weak var current: Toast?

    private let countdown = UILabel()
    private let ring = CAShapeLayer()
    private var timer: Task<Void, Never>?

    /// `clearance` 是内容区底部要让开的高度。iPhone Duo 的标签栏竖在一侧，不能拿它的上边来对齐
    static func show(_ text: String, in tabs: UITabBarController, clearance: CGFloat, undo: @escaping () -> Void) {
        current?.dismiss()
        // 旁白念完、找到按钮要更久
        let toast = Toast(text, seconds: UIAccessibility.isVoiceOverRunning ? 15 : 5, undo: undo)
        current = toast
        toast.translatesAutoresizingMaskIntoConstraints = false
        tabs.view.addSubview(toast)
        let isPhone = CardScanner.isPhone
        let content: UILayoutGuide = if #available(iOS 26, *) { tabs.contentLayoutGuide } else { tabs.view.safeAreaLayoutGuide }
        // iOS 26 之前的安全区不含底部的标签栏；iPad 的标签不在底部
        let contentBottom = if #unavailable(iOS 26), isPhone { tabs.tabBar.topAnchor } else { content.bottomAnchor }
        // 横着时不跟着拉满
        let width = toast.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40)
        width.priority = .required - 1
        NSLayoutConstraint.activate([
            width,
            toast.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            // 有侧边栏时，只在它右边居中
            toast.centerXAnchor.constraint(equalTo: (isPhone ? tabs.view.layoutMarginsGuide : content).centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: contentBottom, constant: -8 - clearance),
        ])
        tabs.view.layoutIfNeeded()
        toast.appear()
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private init(_ text: String, seconds: Int, undo: @escaping () -> Void) {
        super.init(frame: .zero)
        let background = UIVisualEffectView()
        if #available(iOS 26, *) {
            background.effect = UIGlassEffect()
            background.cornerConfiguration = .corners(radius: 24)
        } else {
            background.effect = UIBlurEffect(style: .systemThickMaterial)
            background.layer.cornerRadius = 14
            background.layer.cornerCurve = .continuous
            background.clipsToBounds = true
        }

        countdown.font = .digits(.footnote, weight: .medium)
        countdown.adjustsFontForContentSizeCategory = true
        countdown.text = "\(seconds)"
        countdown.isAccessibilityElement = false
        // 圈跟着里面的数字放大
        let size = UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 26)
        let dial = UIView()
        ring.path = UIBezierPath(arcCenter: CGPoint(x: size / 2, y: size / 2), radius: size / 2 - 1,
                                 startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.lineCap = .round
        dial.layer.addSublayer(ring)
        dial.addSubview(countdown)

        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        label.text = text

        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "撤销")
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .init(top: 14, leading: 12, bottom: 14, trailing: 18)
        configuration.titleTextAttributesTransformer = .init { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .headline)
            return attributes
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.dismiss()
            undo()
        })
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [dial, label, button])
        row.alignment = .center
        row.spacing = 12
        addSubview(background)
        background.contentView.addSubview(row)
        for view in [background, row, countdown] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: background.contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: background.contentView.trailingAnchor),
            row.topAnchor.constraint(equalTo: background.contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: background.contentView.bottomAnchor),
            dial.widthAnchor.constraint(equalToConstant: size),
            dial.heightAnchor.constraint(equalToConstant: size),
            countdown.centerXAnchor.constraint(equalTo: dial.centerXAnchor),
            countdown.centerYAnchor.constraint(equalTo: dial.centerYAnchor),
        ])

        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismiss))
        swipe.direction = .down
        addGestureRecognizer(swipe)

        timer = Task { [weak self] in
            for left in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if left > 0 { self?.count(left) }
            }
            self?.dismiss()
        }
        let drain = CABasicAnimation(keyPath: "strokeEnd")
        drain.fromValue = 1
        drain.toValue = 0
        drain.duration = Double(seconds)
        drain.fillMode = .forwards
        drain.isRemovedOnCompletion = false
        ring.add(drain, forKey: "drain")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // layer 的颜色不会自己跟着深浅色变
    override func layoutSubviews() {
        super.layoutSubviews()
        ring.strokeColor = UIColor.label.resolvedColor(with: traitCollection).cgColor
    }

    private func count(_ left: Int) {
        if !UIAccessibility.isReduceMotionEnabled {
            let roll = CATransition()
            roll.type = .push
            roll.subtype = .fromTop
            roll.duration = 0.25
            countdown.layer.add(roll, forKey: "roll")
        }
        countdown.text = "\(left)"
    }

    private func appear() {
        alpha = 0
        transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0, options: .allowUserInteraction) {
            self.alpha = 1
            self.transform = .identity
        }
    }

    @objc private func dismiss() {
        timer?.cancel()
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        } completion: { _ in
            self.removeFromSuperview()
        }
    }
}
