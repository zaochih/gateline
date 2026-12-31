import TransitKit
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Settings.register()
        return true
    }

    // 菜单里的动作会一路传到这里，传不到 `SceneDelegate`
    private var scene: SceneDelegate? { UIApplication.shared.connectedScenes.lazy.compactMap { $0.delegate as? SceneDelegate }.first }
    @objc private func selectTab(_ command: UICommand) { if let index = command.propertyList as? Int { scene?.selectTab(index) } }
    @objc private func showAbout() { scene?.showAbout() }
    @objc private func importCards() { scene?.importCards() }
    @objc private func exportCards() { scene?.exportCards() }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(importCards), #selector(selectTab), #selector(showAbout): scene?.isBusy == false
        case #selector(exportCards): scene?.isBusy == false && scene?.hasCards == true
        default: super.canPerformAction(action, withSender: sender)
        }
    }

    /// Mac 与 iPad 的菜单栏
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        // 没有自己的文档，打开就是导入
        for menu in [UIMenu.Identifier.format, .document, .openRecent, .open, .toolbar, .sidebar] { builder.remove(menu: menu) }
        // 键是标签的次序
        let tabs = [String(localized: "卡片"), String(localized: "统计")].enumerated().map { index, title in
            UIKeyCommand(title: title, action: #selector(selectTab), input: "\(index + 1)", modifierFlags: .command, propertyList: index)
        }
        builder.insertChild(UIMenu(options: .displayInline, children: tabs), atStartOfMenu: .view)
        builder.insertChild(UIMenu(options: .displayInline, children: [
            UIKeyCommand(title: String(localized: "导入"), action: #selector(importCards), input: "o", modifierFlags: .command),
            UICommand(title: String(localized: "导出全部"), action: #selector(exportCards)),
        ]), atStartOfMenu: .file)
        // 版本、致谢等都在「设置」里，不用系统的「关于」窗口
        builder.replace(menu: .about, with: UIMenu(identifier: .about, options: .displayInline, children: [
            UICommand(title: String(localized: "关于「过闸」"), action: #selector(showAbout)),
        ]))
        builder.replace(menu: .preferences, with: UIMenu(identifier: .preferences, options: .displayInline, children: [
            UIKeyCommand(title: String(localized: "设置"), action: #selector(selectTab), input: ",", modifierFlags: .command, propertyList: 2),
        ]))
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate, UITabBarControllerDelegate {
    var window: UIWindow?
    private var store: CardStore?
    private var sync: CloudSync?
    private var screenshot: FullPageScreenshot?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let store = CardStore.launch()
        self.store = store
        let sync = CloudSync.launch(store)
        self.sync = sync
        let statistics = StatisticsViewController(store: store)
        let settings = UITab(title: String(localized: "设置"), image: UIImage(systemName: "gearshape"), identifier: "settings") { _ in
            Self.stack(SettingsViewController(store: store, sync: sync))
        }
        let tabs = UITabBarController(tabs: [
            UITab(title: String(localized: "卡片"), image: UIImage(systemName: "creditcard"), identifier: "cards") { _ in
                CardsPaneViewController(store: store)
            },
            UITab(title: String(localized: "统计"), image: UIImage(systemName: "chart.bar"), identifier: "statistics") { _ in
                Self.stack(statistics)
            },
            settings,
        ])
        tabs.delegate = self
        // iPad 横放时是侧边栏，竖放时系统收成顶上一排；iPhone 照旧在底部。Mac 的窗口窄，再分一栏就挤，留在顶上
        tabs.mode = ProcessInfo.processInfo.isMacCatalystApp ? .tabBar : .tabSidebar
        tabs.sidebar.preferredLayout = .tile
        // 就三个，不给「编辑」
        for tab in tabs.tabs { tab.preferredPlacement = .fixed }
        let window = UIWindow(windowScene: scene)
        window.tintColor = .accent
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        self.window = window
        screenshot = FullPageScreenshot(window: window)
        scene.screenshotService?.delegate = screenshot
        // 只有 Mac 的窗口能随意缩放
        scene.sizeRestrictions?.minimumSize = CGSize(width: 480, height: 560)
        open(options.urlContexts)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        store?.retry()
        sync?.refresh()
    }

    /// 有弹出的页面时，菜单里的动作先不接
    var isBusy: Bool { window?.rootViewController?.presentedViewController != nil }
    var hasCards: Bool { store?.cards.isEmpty == false }

    func selectTab(_ index: Int) {
        if let tabs = window?.rootViewController as? UITabBarController { tabs.selectedTab = tabs.tabs[index] }
    }

    /// 停在致谢等下一级时，退回「设置」首页
    func showAbout() {
        selectTab(2)
        ((window?.rootViewController as? UITabBarController)?.selectedTab?.viewController as? UINavigationController)?.popToRootViewController(animated: false)
    }

    func importCards() {
        if let store, let root = window?.rootViewController { CardImporter.pick(into: store, from: root) }
    }

    func exportCards() {
        guard let store, let root = window?.rootViewController else { return }
        CardExporter.share(store.cards, from: root) { popover in
            popover.sourceView = root.view
            popover.sourceRect = CGRect(x: root.view.bounds.midX, y: root.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { open(contexts) }

    /// 别的 App 分享来的，或在「文件」与访达里打开的
    private func open(_ contexts: Set<UIOpenURLContext>) {
        let urls = contexts.map(\.url).filter(\.isFileURL)
        guard !urls.isEmpty, let store, var top = window?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        CardImporter.run(urls, into: store, from: top)
    }

    /// 再点已选中的标签，系统只替导航栏页面退回去，「卡片」要自己来
    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tab === tabBarController.selectedTab { (tab.viewController as? CardsPaneViewController)?.goBack() }
        return true
    }

    private static func stack(_ root: UIViewController) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }
}
