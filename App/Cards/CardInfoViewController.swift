import TransitKit
import UIKit

final class CardInfoViewController: RowsViewController, UITextFieldDelegate {
    private let rename: ((String) throws -> Void)?
    private let nameField = UITextField()
    /// 卡的本名，没改过名时显示它
    private let originalName: String
    private var savedName: String

    /// 还没保存的卡不能改名，`rename` 为空
    init(wallet: Wallet, name: String?, readAt: Date?, files: [String: String], uid: String?, rename: ((String) throws -> Void)?) {
        self.rename = rename
        originalName = wallet.name.term
        savedName = name ?? wallet.name.term
        let info = wallet.info
        let city = info?.city.map { code in StationDatabase.shared.cityName(code).map { "\(NameLanguage.ofApp($0)) (\(code))" } ?? code }
        let identity: [(String, String?)] = [
            (String(localized: "名称"), rename == nil ? name ?? wallet.name.term : nil),
            (String(localized: "类型"), wallet.application?.name.term),
            (String(localized: "发卡地"), city),
            (String(localized: "发卡机构"), info?.issuerCode.map { code in StationDatabase.shared.issuerName(code).map { "\(NameLanguage.ofApp($0)) (\(code))" } ?? code }),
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
            ("启用标识".term, info?.activationFlag),
            (String(localized: "启用日期"), wallet.issued.map(Format.day)),
            (String(localized: "有效期至"), wallet.expires.map(Format.day)),
            (String(localized: "全国互联互通"), info?.isInteroperable.map { $0 ? String(localized: "启用") : String(localized: "未启用") }),
            (String(localized: "读取时间"), readAt.map(Format.full)),
        ]
        let chip = (uid.map { [(String(localized: "芯片号"), $0)] } ?? []) + ChipInfo.fields(files: files).map { field in
            (field.name.term, StationDatabase.shared.manufacturerName(field).map { "\($0) (\(field.hex))" } ?? field.hex)
        }
        func rows(_ fields: [RecordField]) -> [(String, String)] {
            fields.map { field in (field.name.term, field.money.map { Format.money($0, currency: wallet.currency) } ?? field.count.map(String.init) ?? field.hex) }
        }
        let purse = rows(Purse.fields(files: files))
        let cash = rows(ElectronicCash.fields(files: files))
            + ElectronicCash.features(files: files).map { ($0.name.term, $0.isSupported ? String(localized: "支持") : String(localized: "不支持")) }
            + (ElectronicCash.number(files: files).map { [("卡号".term, $0)] } ?? [])
        super.init(title: String(localized: "卡片信息"), sections: [identity, state].map { rows in (nil, rows.compactMap { title, value in value.map { Row(title: title, value: $0) } }) }, leading: 1)
        navigationItem.largeTitleDisplayMode = .never
        if rename != nil {
            nameField.text = savedName
            nameField.placeholder = wallet.name.term
            nameField.delegate = self
            sections.insert((nil, [Row(title: String(localized: "名称"), content: { [nameField] in Self.nameRow(nameField) })]), at: 0)
            leading = 2
        }
        for (title, rows) in [(nil, chip), (String(localized: "电子钱包"), purse), (String(localized: "电子现金"), cash)] where !rows.isEmpty {
            sections.append((title, rows.map { Row(title: $0, value: $1) }))
        }
        if !files.isEmpty {
            sections.append((nil, [Row(title: String(localized: "卡内文件"), push: { CardFilesViewController(wallet: wallet, files: files) })]))
        }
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
            present(error: error.localizedDescription, title: String(localized: "未能保存"))
        }
    }
}

/// 卡里各个文件的原文，认得的逐字段拆开
final class CardFilesViewController: RowsViewController {
    init(wallet: Wallet, files: [String: String]) {
        // 先按文件号，再按第几条；整个比较的话 1A 会排在 15 前面
        let sorted = files.sorted { $0.key.prefix(2) == $1.key.prefix(2) ? $0.key.localizedStandardCompare($1.key) == .orderedAscending : $0.key < $1.key }
        // 拆得开字段的提到前面
        func isReadable(_ file: (key: String, value: String)) -> Bool {
            guard !file.key.contains("!"), let sfi = UInt8(file.key.prefix(2), radix: 16) else { return false }
            return !RawRecord(sfi: sfi, hex: file.value).fields(in: wallet.application, city: wallet.info?.city).isEmpty
        }
        let files = sorted.filter(isReadable) + sorted.filter { !isReadable($0) }
        var sections: [(title: String?, rows: [Row])] = []
        for (key, hex) in files {
            if RawRecord.isEmptyFile(key, hex) { continue }
            // 键的写法见 CardReader.probe：文件号，后面跟着第几条记录
            guard let sfi = UInt8(key.prefix(2), radix: 16), !key.contains("!") else {
                sections.append((nil, [Row(title: key, value: hex, isCode: true)]))
                continue
            }
            let number = key.dropFirst(3)
            sections.append(("SFI " + key.prefix(2) + (number.isEmpty ? "" : " #\(number)"), RawEventViewController.rows(RawRecord(sfi: sfi, hex: hex), wallet)))
        }
        super.init(title: String(localized: "卡内文件"), sections: sections)
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "拷贝"), primaryAction: UIAction { _ in
            UIPasteboard.general.string = files.map { "\($0.key) \($0.value)" }.joined(separator: "\n")
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
