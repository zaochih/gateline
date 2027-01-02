import UIKit

/// 页面顶部内容背后的淡色，让上面的玻璃按钮有东西可透。
final class WashView: UIView {
    private static let overscroll: CGFloat = 600
    override class var layerClass: AnyClass { CAGradientLayer.self }

    /// 卡片自定义的主题色；为空时用 App 默认的橙黄
    var customColor: UIColor? { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: WashView, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 随内容滚动，下拉时上方也有颜色。
    func place(in scrollView: UIScrollView, extent: CGFloat) {
        if superview !== scrollView { scrollView.insertSubview(self, at: 0) }
        let top = scrollView.adjustedContentInset.top
        frame = CGRect(x: 0, y: -top - Self.overscroll, width: scrollView.bounds.width, height: Self.overscroll + top + extent)
    }

    /// 分两栏时铺满整个页面的顶部，不随哪一栏滚动。
    func pin(in view: UIView, extent: CGFloat) {
        if superview !== view { view.insertSubview(self, at: 0) }
        let top = view.safeAreaInsets.top
        frame = CGRect(x: 0, y: view.bounds.minY - Self.overscroll, width: view.bounds.width, height: Self.overscroll + top + extent)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let gradient = layer as? CAGradientLayer, bounds.height > 0 else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        // 浅色下默认主题色本身会偏肉粉，用专门调过的橙黄
        let color = customColor?.resolvedColor(with: traitCollection) ?? (isDark ? UIColor.accent.resolvedColor(with: traitCollection) : UIColor(rgb: 0xF5A940))
        let alpha: CGFloat = isDark ? 0.34 : (customColor == nil ? 0.42 : 0.36)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor]
        gradient.locations = [0, NSNumber(value: Self.overscroll / bounds.height), 1]
        CATransaction.commit()
    }
}
