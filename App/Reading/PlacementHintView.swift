import UIKit

/// 系统读卡面板后面的一层，指出卡该贴在哪里。
/// 面板会把后面整个压暗，所以自己先垫黑，只用白色。
final class PlacementHintView: UIView {
    /// iPhone Duo 是否展开
    var isUnfolded: Bool { didSet { setNeedsLayout() } }

    private let rings = (0..<3).map { _ in CAShapeLayer() }
    private let arrow = UIImageView(image: UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .semibold)))
    /// 转方向的是它，箭头在里面来回动
    private let pointer = UIView()
    private let label = UILabel()
    private var isBehindPanel = false
    private var observers: [any NSObjectProtocol] = []

    static func show(in window: UIWindow, isUnfolded: Bool) -> PlacementHintView {
        let hint = PlacementHintView(frame: window.bounds, isUnfolded: isUnfolded)
        hint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hint.alpha = 0
        window.addSubview(hint)
        UIView.animate(withDuration: 0.3) { hint.alpha = 1 }
        return hint
    }

    /// 取消后，读卡会话要两秒多才回调；面板一收起，场景就先恢复活跃了。
    /// 只认面板弹出之后的那次，刚启动时场景也会变活跃
    func dismissWithPanel() {
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (PlacementHintView) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window?.windowScene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(UIScene.willDeactivateNotification) { $0.isBehindPanel = true }
        observe(UIScene.didActivateNotification) { if $0.isBehindPanel { $0.dismiss() } }
    }

    func dismiss() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UIView.animate(withDuration: 0.25, delay: 0, options: .beginFromCurrentState) { self.alpha = 0 } completion: { _ in self.removeFromSuperview() }
    }

    private init(frame: CGRect, isUnfolded: Bool) {
        self.isUnfolded = isUnfolded
        super.init(frame: frame)
        isUserInteractionEnabled = false
        // 系统面板自己会念怎么贴
        accessibilityElementsHidden = true

        backgroundColor = .black
        for ring in rings {
            ring.fillColor = nil
            ring.strokeColor = UIColor.white.cgColor
            ring.lineWidth = 3
            ring.opacity = 0
            layer.addSublayer(ring)
        }

        arrow.tintColor = .white
        arrow.sizeToFit()
        pointer.addSubview(arrow)
        addSubview(pointer)
        label.text = String(localized: "贴这里")
        label.textColor = .white
        label.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { animate() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let screen = window?.windowScene?.screen else { return }
        // 这个坐标系固定在机身上，不随旋转变，换算过来就知道天线现在在哪一边。
        // 天线在顶边中间；iPhone Duo 展开后按摄像头那一角算，苹果没有公布，这是推测
        let body = screen.fixedCoordinateSpace
        let antenna = convert(CGPoint(x: isUnfolded ? 0 : body.bounds.midX, y: 0), from: body)
        func side(_ value: CGFloat, _ length: CGFloat) -> CGFloat { value < length * 0.25 ? -1 : value > length * 0.75 ? 1 : 0 }
        let outward = CGVector(dx: side(antenna.x, bounds.width), dy: side(antenna.y, bounds.height))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ring in rings {
            ring.position = antenna
            ring.path = UIBezierPath(arcCenter: .zero, radius: min(bounds.width, bounds.height) / 2, startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
        }
        CATransaction.commit()

        // 箭头离边缘近，文字在它里侧；左右两边时文字放在箭头下面
        pointer.bounds.size = CGSize(width: 64, height: 64)
        arrow.center = CGPoint(x: 32, y: 32)
        pointer.transform = CGAffineTransform(rotationAngle: atan2(outward.dx, -outward.dy))
        label.sizeToFit()
        let safe = safeAreaInsets
        let isCorner = outward.dx != 0 && outward.dy != 0
        pointer.center = CGPoint(
            x: outward.dx == 0 ? antenna.x : outward.dx < 0 ? max(safe.left, 24) + 84 : bounds.width - max(safe.right, 24) - 84,
            y: outward.dy == 0 ? antenna.y - 24 : outward.dy < 0 ? (isCorner ? 84 : safe.top + 64) : bounds.height - max(safe.bottom, 24) - 60)
        label.center = CGPoint(x: pointer.center.x, y: pointer.center.y + (outward.dy > 0 ? -1 : 1) * (46 + label.bounds.height / 2))
    }

    private func animate() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let duration = 2.4
        for (index, ring) in rings.enumerated() {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.25
            grow.toValue = 1
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0.5, 0]
            fade.keyTimes = [0, 0.25, 1]
            let pulse = CAAnimationGroup()
            pulse.animations = [grow, fade]
            pulse.duration = duration
            pulse.repeatCount = .infinity
            pulse.beginTime = CACurrentMediaTime() + duration / Double(rings.count) * Double(index)
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pulse.isRemovedOnCompletion = false
            ring.add(pulse, forKey: "pulse")
        }
        let bob = CABasicAnimation(keyPath: "transform.translation.y")
        bob.fromValue = 8
        bob.toValue = -8
        bob.duration = 0.6
        bob.autoreverses = true
        bob.repeatCount = .infinity
        bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bob.isRemovedOnCompletion = false
        arrow.layer.add(bob, forKey: "bob")
    }
}
