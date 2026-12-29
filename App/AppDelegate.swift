import UIKit

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Settings.register()
        #if ONLINE_DATA
        DataUpdater.shared.launch()
        #endif
        return true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate, UITabBarControllerDelegate {
    var window: UIWindow?
    private var settings: UITab?
    private var store: CardStore?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let store = CardStore.launch()
        self.store = store
        let statistics = StatisticsViewController(store: store)
        let settings = UITab(title: "设置", image: UIImage(systemName: "gearshape"), identifier: "settings") { _ in
            Self.stack(SettingsViewController(store: store))
        }
        self.settings = settings
        let tabs = UITabBarController(tabs: [
            UITab(title: "卡片", image: UIImage(systemName: "creditcard"), identifier: "cards") { _ in
                CardsPaneViewController(store: store)
            },
            UITab(title: "统计", image: UIImage(systemName: "chart.bar"), identifier: "statistics") { _ in
                Self.stack(statistics)
            },
            settings,
        ])
        tabs.delegate = self
        let window = UIWindow(windowScene: scene)
        window.tintColor = .accent
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        self.window = window
        #if ONLINE_DATA
        NotificationCenter.default.addObserver(self, selector: #selector(showBadge), name: DataUpdater.didChange, object: nil)
        showBadge()
        #endif
        open(options.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { open(contexts) }

    /// 别的 App 分享来的文件，系统已在 Inbox 里另存了一份
    private func open(_ contexts: Set<UIOpenURLContext>) {
        let urls = contexts.map(\.url).filter(\.isFileURL)
        guard !urls.isEmpty, let store, var top = window?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        CardImporter.run(urls, into: store, from: top)
    }

    #if ONLINE_DATA
    func sceneDidBecomeActive(_ scene: UIScene) { DataUpdater.shared.checkIfDue() }

    /// 有新数据等着更新时，同系统设置一样在标签上标 1
    @objc private func showBadge() {
        if case .available = DataUpdater.shared.state { settings?.badgeValue = "1" } else { settings?.badgeValue = nil }
    }
    #endif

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
