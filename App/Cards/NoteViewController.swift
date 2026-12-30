import TransitKit
import UIKit

/// 写、改或清空一条记录的备注。
final class NoteViewController: UIViewController, UITextViewDelegate {
    private let textView = UITextView()
    private let original: String
    private let save: (String) throws -> Void

    static func sheet(_ event: Event, of id: String, in store: CardStore) -> UIViewController {
        let page = NoteViewController(store.card(id)?.note(event) ?? "") { try store.setNote(id, event, $0) }
        let navigation = UINavigationController(rootViewController: page)
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        return navigation
    }

    private init(_ note: String, save: @escaping (String) throws -> Void) {
        original = note
        self.save = save
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "备注")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.finish() })
        navigationItem.rightBarButtonItem?.tintColor = .accentFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        textView.text = original
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        textView.accessibilityLabel = String(localized: "备注")
        textView.delegate = self
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        textView.becomeFirstResponder()
    }

    /// 改过就不能下滑关掉，免得丢字
    func textViewDidChange(_ textView: UITextView) { navigationController?.isModalInPresentation = textView.text != original }

    private func finish() {
        textView.resignFirstResponder() // 拼音还没选字时先落定
        do {
            if textView.text != original { try save(textView.text) }
            dismiss(animated: true)
        } catch {
            present(error: error.localizedDescription, title: String(localized: "没能保存"))
        }
    }
}
