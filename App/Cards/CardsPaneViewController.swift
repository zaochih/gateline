import TransitKit
import UIKit

/// 「卡片」标签。平时是一层层打开的页面；iPad、Mac 与横放展开的 iPhone Duo 同「通讯录」，左边一直是列表，右边是打开的卡。
final class CardsPaneViewController: UIViewController {
    let list: CardsViewController
    private let store: CardStore
    private let main: HalfNavigationController
    private let detail = HalfNavigationController()
    private(set) var isWide = false
    /// 右边的卡是用户点开的，不是自动显示的第一张；合上后才留在这张卡
    private var isChosen = false

    init(store: CardStore) {
        self.store = store
        list = CardsViewController(store: store)
        main = HalfNavigationController(rootViewController: list)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        for navigation in [main, detail] {
            navigation.navigationBar.prefersLargeTitles = true
            // 每一栏都只有手机宽
            navigation.traitOverrides.horizontalSizeClass = .compact
            addChild(navigation)
            view.addSubview(navigation.view)
            navigation.didMove(toParent: self)
        }
        detail.view.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(cardsDidChange), name: CardStore.didChange, object: store)
    }

    @objc private func cardsDidChange() {
        view.setNeedsLayout()
        // 停在别的标签时同步来了第一张卡，要换成两栏。趁空闲先排好，切过来才不停一下
        guard view.window == nil else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.view.layoutIfNeeded() }
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isPhone = CardScanner.isPhone
        let wide = (isPhone ? view.fitsColumns && view.bounds.height > 500 : view.bounds.width >= 700) && !store.cards.isEmpty
        if wide != isWide {
            isWide = wide
            arrange()
        }
        guard isWide else { return main.view.frame = view.bounds }
        // iPhone Duo 的分界对着折痕；iPad 与 Mac 的列表窄些，记录占得宽
        let edge = isPhone ? view.bounds.midX : min(max(view.bounds.width * 0.38, 320), 400)
        let (left, right) = view.bounds.divided(atDistance: edge.rounded(), from: .minXEdge)
        (main.view.frame, detail.view.frame) = (left, right)
    }

    /// 转动、开合之后，系统还要过大约 0.65 秒才把安全区定下来（Telegram 也是等这么久），其间没有回调，所以到时再校正一次
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.settle()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self?.settle() }
        }
    }

    private func settle() {
        for navigation in [main, detail] {
            navigation.view.setNeedsLayout()
            navigation.view.layoutIfNeeded()
            navigation.refresh()
        }
        if main.topViewController === list { list.keepAtTop() }
    }

    private func arrange() {
        detail.view.isHidden = !isWide
        if isWide {
            let pages = Array(main.viewControllers.dropFirst())
            main.setViewControllers([list], animated: false)
            isChosen = !pages.isEmpty
            if pages.isEmpty { showFirst() } else { detail.setViewControllers(pages, animated: false) }
        } else {
            let pages = isChosen || detail.viewControllers.count > 1 ? detail.viewControllers : []
            detail.setViewControllers([], animated: false)
            main.setViewControllers([list] + pages, animated: false)
        }
        highlight()
    }

    private func showFirst() {
        isChosen = false
        detail.setViewControllers(list.firstID.map { [CardViewController(id: $0, store: store)] } ?? [], animated: false)
    }

    private func highlight() {
        list.selectedID = isWide ? (detail.viewControllers.first as? CardViewController)?.id : nil
    }

    func open(_ page: CardViewController, animated: Bool = true) {
        guard isWide else { return main.pushViewController(page, animated: animated) }
        isChosen = true
        detail.setViewControllers([page], animated: false)
        highlight()
    }

    /// 打开着的卡被删了
    func cardIsGone() {
        guard isWide else { return _ = main.popToRootViewController(animated: true) }
        showFirst()
        highlight()
    }

    /// 再点一次标签：先退回最外层，已在最外层就回到顶部
    func goBack() {
        if main.viewControllers.count > 1 {
            main.popToRootViewController(animated: true)
        } else if detail.viewControllers.count > 1 {
            detail.popToRootViewController(animated: true)
        } else {
            list.scrollToTop()
        }
    }
}

/// 只占半边。系统有时把整个屏幕的安全区原样交给里面的页面，不看它挨不挨着那条边，所以要自己校正。
private final class HalfNavigationController: UINavigationController, UINavigationControllerDelegate {
    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        correct()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    /// 最上面一页的左右安全区差多少。自己的安全区转动后也可能是旧的，以外层为准
    private var gap: (page: UIViewController, left: CGFloat, right: CGFloat)? {
        guard transitionCoordinator == nil, let whole = parent?.view, let page = topViewController, page.viewIfLoaded?.window != nil else { return nil }
        let (safe, have) = (whole.safeAreaInsets, page.view.safeAreaInsets)
        let left = max(0, safe.left - view.frame.minX) - have.left
        let right = max(0, view.frame.maxX - (whole.bounds.width - safe.right)) - have.right
        return abs(left) > 0.5 || abs(right) > 0.5 ? (page, left, right) : nil
    }

    private func correct() {
        guard let gap else { return }
        gap.page.additionalSafeAreaInsets.left += gap.left
        gap.page.additionalSafeAreaInsets.right += gap.right
    }

    /// 转动途中换了栏的页面，会一直拿着转动前的安全区，怎么校正都不变，重新放一次才更新
    func refresh() {
        guard gap != nil else { return }
        let pages = viewControllers
        pages.forEach { $0.additionalSafeAreaInsets = .zero }
        super.setViewControllers([], animated: false)
        view.layoutIfNeeded()
        super.setViewControllers(pages, animated: false)
        view.setNeedsLayout()
    }

    /// 下一页先用这一页的校正，免得推进来之后再跳一下
    override func pushViewController(_ page: UIViewController, animated: Bool) {
        if let top = topViewController { page.additionalSafeAreaInsets = top.additionalSafeAreaInsets }
        super.pushViewController(page, animated: animated)
    }

    override func setViewControllers(_ pages: [UIViewController], animated: Bool) {
        if let top = topViewController { for page in pages where page !== top { page.additionalSafeAreaInsets = top.additionalSafeAreaInsets } }
        super.setViewControllers(pages, animated: animated)
        view.setNeedsLayout()
    }

    func navigationController(_ navigationController: UINavigationController, didShow page: UIViewController, animated: Bool) { view.setNeedsLayout() }
}

extension UIViewController {
    /// 与卡片列表并排显示。两边同一个底色，看起来才是一整页
    var isBesideList: Bool { (navigationController?.parent as? CardsPaneViewController)?.isWide ?? false }
}
