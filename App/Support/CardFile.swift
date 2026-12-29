import Foundation
import TransitKit

/// 导入、导出用的文件。
enum CardFile {
    struct Contents: Sendable {
        var cards: [SavedCard]
        var skipped = 0
    }

    struct Unsupported: Error {}

    /// 读卡识途的 .sqlite，或本 App 的 .gateline，内容是 JSON（全部卡片或单张）；以前导出的扩展名是 .json。
    static func read(_ url: URL) throws -> Contents {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.starts(with: Data("SQLite format 3".utf8)) {
            do {
                let export = try TripReaderExport(url: url)
                return Contents(cards: export.cards.map { SavedCard(id: "", name: $0.name, snapshot: $0.snapshot, notes: $0.notes) },
                                skipped: export.skipped)
            } catch is TripReaderExport.Failure {
                throw Unsupported()
            }
        }
        guard let cards = (try? decoder.decode([SavedCard].self, from: data)) ?? (try? [decoder.decode(SavedCard.self, from: data)]),
              // 会用作文件名
              !cards.contains(where: { $0.snapshot.identity?.contains("/") ?? false }) else { throw Unsupported() }
        return Contents(cards: cards)
    }

    static func write(_ cards: [SavedCard]) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "过闸 \(Format.day(.now)).gateline")
        try encoder.encode(cards).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        return url
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
