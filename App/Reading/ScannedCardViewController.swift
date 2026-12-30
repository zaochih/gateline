import TransitKit
import UIKit

/// 刚读到、还没保存的新卡。从首页拉起，关掉前先问要不要保存。
final class ScannedCardViewController: CardViewController, UIAdaptivePresentationControllerDelegate {
    private let scanned: SavedCard
    private let didSave: (String) -> Void

    /// 装进导航栏，供首页弹出
    static func sheet(_ snapshot: CardSnapshot, store: CardStore, didSave: @escaping (String) -> Void) -> UIViewController {
        let page = ScannedCardViewController(snapshot, store: store, didSave: didSave)
        let navigation = UINavigationController(rootViewController: page)
        navigation.isModalInPresentation = true
        navigation.presentationController?.delegate = page
        return navigation
    }

    private init(_ snapshot: CardSnapshot, store: CardStore, didSave: @escaping (String) -> Void) {
        scanned = SavedCard(id: snapshot.identity ?? UUID().uuidString, snapshot: snapshot)
        self.didSave = didSave
        super.init(id: nil, store: store)
    }

    override var card: SavedCard? { scanned }

    override func updateBar() {
        guard navigationItem.rightBarButtonItem == nil else { return }
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.confirmClose() })
        let save = UIBarButtonItem(title: String(localized: "保存"), primaryAction: UIAction { [weak self] _ in self?.save() })
        if #available(iOS 26, *) {
            save.style = .prominent
            save.tintColor = .accentFill
        } else {
            save.style = .done
        }
        navigationItem.rightBarButtonItem = save
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) { confirmClose() }

    private func save() {
        do {
            let id = try store.add(scanned.snapshot).id
            navigationController?.dismiss(animated: true) { [didSave] in didSave(id) }
        } catch {
            present(error: error.localizedDescription, title: String(localized: "没能保存"))
        }
    }

    private func confirmClose() {
        let alert = UIAlertController(title: String(localized: "保存这张卡？"), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "保存"), style: .default) { [unowned self] _ in save() })
        alert.addAction(UIAlertAction(title: String(localized: "不保存"), style: .destructive) { [unowned self] _ in navigationController?.dismiss(animated: true) })
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        present(alert, animated: true)
    }
}
