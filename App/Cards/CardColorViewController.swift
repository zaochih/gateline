import TransitKit
import UIKit

/// 选定或清除一张卡的主题色。
final class CardColorViewController: UIViewController, UIColorPickerViewControllerDelegate {
    private static let presets: [(hex: String, name: String)] = [
        ("CC0000", String(localized: "红色")),
        ("EA6A1A", String(localized: "橙色")),
        ("E5A00D", String(localized: "黄色")),
        ("2E9E5B", String(localized: "绿色")),
        ("0EA5A4", String(localized: "青色")),
        ("007AFF", String(localized: "蓝色")),
        ("4F46E5", String(localized: "靛蓝色")),
        ("8B5CF6", String(localized: "紫色")),
        ("EC4899", String(localized: "粉色")),
        ("6B7280", String(localized: "灰色")),
    ]

    private let id: String
    private let store: CardStore
    private var selected: String? { store.card(id)?.color }
    private var buttons: [(hex: String, button: UIButton)] = []
    private let resetButton = UIButton(type: .system)

    static func sheet(for id: String, in store: CardStore, source: ((UIPopoverPresentationController) -> Void)? = nil) -> UIViewController {
        let navigation = UINavigationController(rootViewController: CardColorViewController(id: id, store: store))
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.custom { _ in 290 }]
        }
        if let source, let popover = navigation.popoverPresentationController { source(popover) }
        return navigation
    }

    private init(id: String, store: CardStore) {
        self.id = id
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "主题色")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 14
        grid.distribution = .fillEqually
        for rowStart in stride(from: 0, to: Self.presets.count, by: 5) {
            let row = UIStackView()
            row.spacing = 14
            row.distribution = .equalSpacing
            for preset in Self.presets[rowStart..<min(rowStart + 5, Self.presets.count)] {
                let button = makeSwatch(preset.hex, name: preset.name)
                buttons.append((preset.hex, button))
                row.addArrangedSubview(button)
            }
            grid.addArrangedSubview(row)
        }

        var customConfig = UIButton.Configuration.gray()
        if #available(iOS 26, *) { customConfig = .glass() }
        customConfig.title = String(localized: "自定义颜色…")
        customConfig.image = UIImage(systemName: "eyedropper")
        customConfig.imagePadding = 6
        customConfig.cornerStyle = .capsule
        let customButton = UIButton(configuration: customConfig, primaryAction: UIAction { [unowned self] _ in openPicker() })

        var resetConfig = UIButton.Configuration.plain()
        resetConfig.title = String(localized: "恢复默认")
        resetConfig.baseForegroundColor = .secondaryLabel
        resetButton.configuration = resetConfig
        resetButton.addAction(UIAction { [unowned self] _ in save(nil) }, for: .touchUpInside)

        let actions = UIStackView(arrangedSubviews: [customButton, resetButton])
        actions.axis = .vertical
        actions.spacing = 8

        let stack = UIStackView(arrangedSubviews: [grid, actions])
        stack.axis = .vertical
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
        ])
        refreshSelection()
    }

    private func makeSwatch(_ hex: String, name: String) -> UIButton {
        let button = UIButton(type: .system)
        button.backgroundColor = UIColor(hex: hex)
        button.tintColor = .white
        button.accessibilityLabel = name
        button.layer.cornerRadius = 22
        button.layer.borderColor = UIColor.label.withAlphaComponent(0.2).cgColor
        button.layer.borderWidth = 0.5
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        button.addAction(UIAction { [unowned self] _ in save(hex) }, for: .touchUpInside)
        return button
    }

    private func refreshSelection() {
        let current = selected
        for (hex, button) in buttons {
            let isSelected = hex == current
            let image = isSelected ? UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(weight: .bold)) : nil
            button.setImage(image, for: .normal)
            button.accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
        resetButton.isEnabled = current != nil
    }

    private func openPicker() {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = selected.flatMap(UIColor.init(hex:)) ?? .accent
        picker.delegate = self
        present(picker, animated: true)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard !continuously else { return }
        do {
            try store.setColor(id, color.hexString)
            refreshSelection()
        } catch {
            present(error: error.localizedDescription, title: String(localized: "没能保存"))
        }
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        dismiss(animated: true)
    }

    private func save(_ hex: String?) {
        do {
            try store.setColor(id, hex)
            dismiss(animated: true)
        } catch {
            present(error: error.localizedDescription, title: String(localized: "没能保存"))
        }
    }
}
