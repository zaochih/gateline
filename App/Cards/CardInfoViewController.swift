import TransitKit
import UIKit

final class CardInfoViewController: RowsViewController, UITextFieldDelegate {
    private let rename: ((String) throws -> Void)?
    private let nameField = UITextField()
    /// 卡的本名，没改过名时显示它
    private let originalName: String
    private var savedName: String

    /// 还没保存的卡不能改名，`rename` 为空
    init(wallet: Wallet, name: String?, readAt: Date?, files: [String: String], rename: ((String) throws -> Void)?) {
        self.rename = rename
        originalName = wallet.name.term
        savedName = name ?? wallet.name.term
        let info = wallet.info
        let city = info?.city.map { code in StationDatabase.shared.cityName(code).map { "\(NameLanguage.ofApp($0)) (\(code))" } ?? code }
        let identity: [(String, String?)] = [
            (String(localized: "名称"), rename == nil ? name ?? wallet.name.term : nil),
            (String(localized: "类型"), wallet.application?.name.term),
            (String(localized: "发卡地"), city),
            (String(localized: "卡种"), info?.kindCode.map { code in info?.kindName.map { "\($0.term) (\(code))" } ?? code }),
            (String(localized: "卡号"), wallet.number),
        ]
        let state: [(String, String?)] = [
            (String(localized: "余额"), Format.money(wallet.balance, currency: wallet.currency)),
            (String(localized: "电子现金"), ElectronicCash(files: files).flatMap { cash -> String? in
                switch cash {
                case let .present(balance): balance.map { Format.money($0, currency: wallet.currency) } ?? String(localized: "有")
                case .disabled: String(localized: "已停用")
                case .absent: nil
                case .unreadable: String(localized: "未能读取")
                }
            }),
            (String(localized: "启用日期"), wallet.issued.map(Format.day)),
            (String(localized: "有效期至"), wallet.expires.map(Format.day)),
            (String(localized: "全国互联互通"), info?.isInteroperable.map { $0 ? String(localized: "启用") : String(localized: "未启用") }),
            (String(localized: "读取时间"), readAt.map(Format.full)),
        ]
        super.init(title: String(localized: "卡片信息"), sections: [identity, state].map { rows in (nil, rows.compactMap { title, value in value.map { Row(title: title, value: $0) } }) }, leading: 1)
        navigationItem.largeTitleDisplayMode = .never
        if rename != nil {
            nameField.text = savedName
            nameField.placeholder = wallet.name.term
            nameField.delegate = self
            sections.insert((nil, [Row(title: String(localized: "名称"), content: { [nameField] in Self.nameRow(nameField) })]), at: 0)
            leading = 2
        }
        #if DEBUG
        if Settings.readsEverything.isOn, !files.isEmpty {
            sections.append((nil, [Row(title: String(localized: "卡内文件"), value: "\(files.count)", push: { CardFilesViewController(files: files) })]))
        }
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        for list in [page, side, tableView] { list.keyboardDismissMode = .interactive }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        view.endEditing(true)
    }

    /// 单独一组、整行都是输入框，一看就能改
    private static func nameRow(_ field: UITextField) -> UIView {
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.clearButtonMode = .always
        field.returnKeyType = .done
        field.accessibilityLabel = String(localized: "名称")
        field.translatesAutoresizingMaskIntoConstraints = false
        let row = UIView()
        row.preservesSuperviewLayoutMargins = true
        row.addSubview(field)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: row.topAnchor),
            field.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            field.leadingAnchor.constraint(equalTo: row.layoutMarginsGuide.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: row.layoutMarginsGuide.trailingAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
        ])
        return row
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    /// 清空就恢复卡的本名
    func textFieldDidEndEditing(_ textField: UITextField) {
        let text = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = text.isEmpty ? originalName : text
        textField.text = name
        guard name != savedName else { return }
        do {
            try rename?(name == originalName ? "" : name)
            savedName = name
        } catch {
            present(error: error.localizedDescription, title: String(localized: "没能保存"))
        }
    }
}

#if DEBUG
/// 调试：卡内文件原文
final class CardFilesViewController: RowsViewController {
    init(files: [String: String]) {
        let files = files.sorted { $0.key < $1.key }
        super.init(title: String(localized: "卡内文件"), sections: [(nil, files.map { Row(title: $0.key, value: $0.value, isCode: true) })])
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "拷贝"), primaryAction: UIAction { _ in
            UIPasteboard.general.string = files.map { "\($0.key) \($0.value)" }.joined(separator: "\n")
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
#endif
