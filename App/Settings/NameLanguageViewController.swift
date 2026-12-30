import UIKit

final class NameLanguageViewController: RowsViewController {
    init() {
        super.init(title: String(localized: "站名语言"), sections: [])
        sections = makeSections()
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func makeSections() -> [(title: String?, rows: [Row])] {
        // 前两项是取法，不是某种语言，分开放。语言列表照 Telegram：用它自己的文字写，下面小字是应用语言的叫法
        let rules: [NameLanguage] = [.original, .app]
        return [
            (nil, rules.map(row)),
            (String(localized: "语言"), NameLanguage.allCases.filter { !rules.contains($0) }.map(row)),
        ]
    }

    private func row(_ language: NameLanguage) -> Row {
        Row(title: language.title, caption: language.caption == language.title ? nil : language.caption, isChecked: language == .current, action: { [unowned self] _ in
            NameLanguage.current = language
            sections = makeSections()
            updateChecks()
        })
    }
}
