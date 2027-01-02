import TransitKit
import UIKit

/// 把卡片写成 .gateline 再打开分享面板。首页与设置走同一条路。
@MainActor
enum CardExporter {
    /// `completion` 的参数：真的发出去了，而不是取消
    static func share(_ cards: [SavedCard], from presenter: UIViewController, source: (UIPopoverPresentationController) -> Void, completion: ((Bool) -> Void)? = nil) {
        do {
            let sheet = UIActivityViewController(activityItems: [try CardFile.write(cards)], applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, done, _, _ in completion?(done) }
            if let popover = sheet.popoverPresentationController { source(popover) }
            presenter.present(sheet, animated: true)
        } catch {
            presenter.present(error: error.localizedDescription, title: String(localized: "未能导出"))
        }
    }
}
