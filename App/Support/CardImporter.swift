import TransitKit
import UIKit

/// 导入文件并报告结果。设置里选的文件与别的 App 分享来的走同一条路。
@MainActor
enum CardImporter {
    static func run(_ urls: [URL], into store: CardStore, from presenter: UIViewController) {
        guard !urls.isEmpty else { return }
        let progress = UIAlertController(title: "正在导入…", message: "正在读取文件", preferredStyle: .alert)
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
        url.resolvingSymlinksInPath().path.hasPrefix(URL(filePath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/")
    }

    private static func add(_ urls: [URL], to store: CardStore, progress: (String) -> Void) async -> (title: String, message: String) {
        do {
            let (file, records) = try await Task.detached {
                var file = CardFile.Contents(cards: [])
                for url in urls {
                    let next = try CardFile.read(url)
                    file.cards += next.cards
                    file.skipped += next.skipped
                }
                let decoder = CardDecoder()
                // 双钱包卡的同一笔会记在两个钱包里，只算一次
                let records = file.cards.reduce(0) { total, card in
                    total + Set(decoder.wallets(card.snapshot).flatMap(\.events).map { "\($0.date.timeIntervalSince1970) \($0.amount)" }).count
                }
                return (file, records)
            }.value
            try await store.add(file.cards) { progress("\($0) / \(file.cards.count) 张卡") }
            let skipped = file.skipped == 0 ? "" : "，另有 \(file.skipped) 张暂不支持"
            return ("已导入 \(file.cards.count) 张卡", "\(records) 条记录" + skipped)
        } catch is CardFile.Unsupported {
            return ("不能导入", "请选择过闸的 .gateline 或 .json，或读卡识途导出的 .sqlite")
        } catch {
            return ("没能导入完", error.localizedDescription)
        }
    }
}
