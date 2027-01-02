import TransitKit
import UIKit

/// 导入文件并报告结果。设置里选的文件与别的 App 分享来的走同一条路。
@MainActor
enum CardImporter {
    static func run(_ urls: [URL], into store: CardStore, from presenter: UIViewController) {
        guard !urls.isEmpty else { return }
        let progress = UIAlertController(title: String(localized: "正在导入……"), message: String(localized: "正在读取文件"), preferredStyle: .alert)
        presenter.present(progress, animated: true) {
            Task {
                defer { urls.filter(isCopy).forEach { try? FileManager.default.removeItem(at: $0) } }
                let result = await add(urls, to: store) { progress.message = $0 }
                progress.dismiss(animated: true) { presenter.present(error: result.message, title: result.title) }
            }
        }
    }

    /// 系统另存在本 App 里的副本才删，别处的原文件不动
    private static func isCopy(_ url: URL) -> Bool {
        #if targetEnvironment(macCatalyst)
        // 没有沙盒的测试版，主目录就是用户自己的文件夹，里面都是原文件
        false
        #else
        url.resolvingSymlinksInPath().path.hasPrefix(URL(filePath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/")
        #endif
    }

    private final class Picker: NSObject, UIDocumentPickerDelegate {
        let didPick: ([URL]) -> Void
        init(didPick: @escaping ([URL]) -> Void) { self.didPick = didPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { didPick(urls) }
    }
    /// 选择器不持有它
    private static var picker: Picker?

    /// 先选文件再导入
    static func pick(into store: CardStore, from presenter: UIViewController) {
        let delegate = Picker { [weak presenter] urls in
            if let presenter { run(urls, into: store, from: presenter) }
        }
        picker = delegate
        let page = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        page.delegate = delegate
        presenter.present(page, animated: true)
    }

    private static func add(_ urls: [URL], to store: CardStore, progress: (String) -> Void) async -> (title: String, message: String) {
        do {
            let (file, records) = try await Task.detached {
                var file = CardFile.Contents(cards: [])
                for url in urls {
                    // 直接打开的是原文件，要先取得许可
                    let isScoped = url.startAccessingSecurityScopedResource()
                    defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                    let next = try CardFile.read(url)
                    file.cards += next.cards
                    file.skipped += next.skipped
                }
                let decoder = CardDecoder()
                let records = file.cards.reduce(0) { total, card in
                    // 双钱包卡的同一笔会记在两个钱包里，只算一次。同一钱包里的都算：日本的乘车只有日期，一天里可以有几笔同价的
                    var seen: Set<String> = []
                    return decoder.wallets(card.snapshot).reduce(total) { total, wallet in
                        let ids = wallet.events.map { "\($0.date.timeIntervalSince1970) \($0.amount)" }
                        defer { seen.formUnion(ids) }
                        return total + ids.count { !seen.contains($0) }
                    }
                }
                return (file, records)
            }.value
            try await store.add(file.cards) { progress(String(localized: "\($0) / \(file.cards.count) 张卡")) }
            return (String(localized: "已导入 \(file.cards.count) 张卡"), file.skipped == 0 ? String(localized: "\(records) 条记录") : String(localized: "\(records) 条记录，另有 \(file.skipped) 张暂不支持"))
        } catch is CardFile.Unsupported {
            return (String(localized: "未能导入"), String(localized: "请选择过闸的 .gateline 或 .json，或读卡识途导出的 .sqlite"))
        } catch {
            return (String(localized: "未能完成导入"), error.localizedDescription)
        }
    }
}
