import Foundation
import TransitKit

struct SavedCard: Codable, Hashable, Identifiable {
    var id: String
    var name: String?
    var snapshot: CardSnapshot
    /// 记录原文 → 备注
    var notes: [String: String]?
    var isPinned: Bool?

    func note(_ event: Event) -> String? { event.note(in: notes) }
}

/// 每张卡一个 JSON 文件。只存卡内原文，站点库更新后旧记录随之更新。
@MainActor
final class CardStore {
    static let didChange = Notification.Name("CardStoreDidChange")

    private(set) var cards: [SavedCard] = []
    private(set) var failedFiles = 0
    private let folder: URL

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let card = try? CardFile.decoder.decode(SavedCard.self, from: data) {
                cards.append(card)
            } else {
                failedFiles += 1
            }
        }
        sort()
    }

    static func launch() -> CardStore {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DemoCards") { return DemoCards.store() }
        #endif
        return CardStore(folder: .applicationSupportDirectory.appending(path: "Cards", directoryHint: .isDirectory))
    }

    func card(_ id: String) -> SavedCard? { cards.first { $0.id == id } }

    /// 已存的同一张卡
    func match(_ snapshot: CardSnapshot) -> SavedCard? {
        let id = snapshot.identity
        return id.flatMap(card) ?? cards.first { (id != nil && $0.snapshot.identity == id) || snapshot.isSameCard(as: $0.snapshot) }
    }

    @discardableResult
    func add(_ snapshot: CardSnapshot, id fallback: String? = nil, name: String? = nil, notes: [String: String] = [:]) throws -> SavedCard {
        let id = snapshot.identity ?? fallback ?? UUID().uuidString
        var saved = SavedCard(id: id, name: name, snapshot: snapshot, notes: notes.isEmpty ? nil : notes)
        let old = match(snapshot) ?? card(id)
        if let old {
            saved.name = old.name ?? name
            saved.isPinned = old.isPinned
            // 导入的可能比手机里的旧
            saved.snapshot = snapshot.readAt < old.snapshot.readAt ? old.snapshot.merging(older: snapshot) : snapshot.merging(older: old.snapshot)
            if let kept = old.notes { saved.notes = kept.merging(notes) { mine, _ in mine } }
        }
        try save(saved)
        // 以前没认出或认错卡号的那份已经并入
        if let old, old.id != id { try delete(old.id) }
        return saved
    }

    /// 重复导入不会产生重复的卡或记录。
    /// 逐张存，每存一张让出主线程，好让进度更新；列表只在最后刷新一次。
    func add(_ imported: [SavedCard], progress: (Int) -> Void) async throws {
        isBatching = true
        defer {
            isBatching = false
            notify()
        }
        for (index, card) in imported.enumerated() {
            // 认不出卡号的卡存的是 UUID，沿用它才不会重复
            try add(card.snapshot, id: UUID(uuidString: card.id)?.uuidString, name: card.name, notes: card.notes ?? [:])
            progress(index + 1)
            await Task.yield()
        }
    }
    private var isBatching = false

    private func notify() {
        if !isBatching { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    func rename(_ id: String, to name: String) throws {
        guard var card = card(id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        card.name = trimmed.isEmpty ? nil : trimmed
        try save(card)
    }

    /// 空的就是删除
    func setNote(_ id: String, _ event: Event, _ note: String) throws {
        guard var card = card(id) else { return }
        card.notes = event.setting(note: note, in: card.notes)
        try save(card)
    }

    func setPinned(_ id: String, _ isPinned: Bool) throws {
        guard var card = card(id) else { return }
        card.isPinned = isPinned ? true : nil
        try save(card)
    }

    func delete(_ id: String) throws {
        try FileManager.default.removeItem(at: file(id))
        cards.removeAll { $0.id == id }
        notify()
    }

    /// 撤销删除，原样放回。撤销前又读了同一张卡的，合并。
    func restore(_ card: SavedCard) throws {
        if match(card.snapshot) == nil, self.card(card.id) == nil { return try save(card) }
        let merged = try add(card.snapshot, id: card.id, name: card.name, notes: card.notes ?? [:])
        if card.isPinned == true { try setPinned(merged.id, true) }
    }

    func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    private func save(_ card: SavedCard) throws {
        try CardFile.encoder.encode(card).write(to: file(card.id), options: [.atomic, .completeFileProtectionUnlessOpen])
        cards.removeAll { $0.id == card.id }
        cards.append(card)
        sort()
        notify()
    }

    private func sort() { cards.sort { $0.snapshot.readAt > $1.snapshot.readAt } }
}
