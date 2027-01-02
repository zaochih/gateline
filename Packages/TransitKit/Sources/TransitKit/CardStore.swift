import Foundation

/// 每张卡一个 JSON 文件。只存卡内原文，站点库更新后旧记录随之更新。
@MainActor
public final class CardStore {
    public static let didChange = Notification.Name("CardStoreDidChange")

    // MARK: 云端同步，见 `CloudSync`

    enum Change {
        case saved(SavedCard), deleted(String)
    }
    /// 本机的改动，该传上去的。从云端收到的不会再从这里出来
    var onLocalChange: ((Change) -> Void)?

    /// 收到别的设备上的一张卡，与本机的合并。`replaced` 是并进去之后不再用的标识
    func receive(_ remote: SavedCard) throws -> (card: SavedCard, replaced: String?) {
        isReceiving = true
        defer { isReceiving = false }
        guard let old = card(remote.id) ?? twin(of: remote) else {
            try save(remote)
            return (remote, nil)
        }
        let merged = old.merging(remote)
        if merged != old { try save(merged) }
        guard old.id != merged.id else { return (merged, nil) }
        try delete(old.id)
        return (merged, old.id)
    }

    /// 同一张卡的另一份。两边可能只有一边认出了卡号
    func twin(of card: SavedCard) -> SavedCard? {
        cards.first { $0.id != card.id && ($0.id == card.snapshot.identity || $0.snapshot.isSameCard(as: card.snapshot) || card.snapshot.isSameCard(as: $0.snapshot)) }
    }

    /// 别的设备上删了。本机还有没传上去的改动时不要调用，留着再传。
    /// 也可能是并进了认出卡号的那一份，那边还没看到的记录先并过去，返回并好的
    func receiveDeletion(_ id: String) throws -> SavedCard? {
        isReceiving = true
        defer { isReceiving = false }
        guard let old = card(id) else { return nil }
        var merged: SavedCard?
        if let twin = twin(of: old) {
            let card = twin.merging(old)
            if card.id == twin.id, card != twin {
                try save(card)
                merged = card
            }
        }
        try delete(id)
        return merged
    }
    private var isReceiving = false

    /// 一次收到好几张，列表只刷新一次
    func batch(_ body: () -> Void) {
        isBatching = true
        body()
        isBatching = false
        notify()
    }

    public private(set) var cards: [SavedCard] = []
    public private(set) var failedFiles = 0
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    /// 锁着屏被推送叫醒时，文件读不出来。解锁后回到前台再读一次
    public func retry() {
        guard failedFiles > 0 else { return }
        let old = cards
        load()
        if cards != old { notify() }
    }

    private func load() {
        cards = []
        failedFiles = 0
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let card = try? JSONDecoder.cards.decode(SavedCard.self, from: data) {
                cards.append(card)
            } else {
                failedFiles += 1
            }
        }
        sort()
    }

    private var decoded: [String: (snapshot: CardSnapshot, database: StationDatabase, wallets: [Wallet])] = [:]

    /// 解析几百条记录要一会儿，首页与卡片页用同一份。卡或站点数据变了才重解
    public func wallets(_ card: SavedCard) -> [Wallet] {
        if let known = decodedWallets(card) { return known }
        let wallets = CardDecoder().wallets(card.snapshot)
        decoded[card.id] = (card.snapshot, .shared, wallets)
        return wallets
    }

    /// 解过的才有，不现解
    public func decodedWallets(_ card: SavedCard) -> [Wallet]? {
        guard let known = decoded[card.id], known.database === StationDatabase.shared, known.snapshot == card.snapshot else { return nil }
        return known.wallets
    }

    public func card(_ id: String) -> SavedCard? { cards.first { $0.id == id } }

    /// 已存的同一张卡
    public func match(_ snapshot: CardSnapshot) -> SavedCard? {
        let id = snapshot.identity
        return id.flatMap(card) ?? cards.first { (id != nil && $0.snapshot.identity == id) || snapshot.isSameCard(as: $0.snapshot) }
    }

    @discardableResult
    public func add(_ snapshot: CardSnapshot, id fallback: String? = nil, name: String? = nil, color: String? = nil, notes: [String: String] = [:]) throws -> SavedCard {
        let id = snapshot.identity ?? fallback ?? UUID().uuidString
        let old = match(snapshot) ?? card(id)
        var saved = old?.adding(snapshot, name: name, color: color, notes: notes) ?? SavedCard(id: id, name: name, color: color, snapshot: snapshot, notes: notes.isEmpty ? nil : notes)
        saved.id = id
        try save(saved)
        // 以前没认出或认错卡号的那份已经并入
        if let old, old.id != id { try delete(old.id) }
        return saved
    }

    /// 重复导入不会产生重复的卡或记录。
    /// 逐张存，每存一张让出主线程，好让进度更新；列表只在最后刷新一次。
    public func add(_ imported: [SavedCard], progress: (Int) -> Void) async throws {
        isBatching = true
        defer {
            isBatching = false
            notify()
        }
        for (index, card) in imported.enumerated() {
            // 认不出卡号的卡存的是 UUID，沿用它才不会重复
            try add(card.snapshot, id: UUID(uuidString: card.id)?.uuidString, name: card.name, color: card.color, notes: card.notes ?? [:])
            progress(index + 1)
            await Task.yield()
        }
    }
    private var isBatching = false

    private func notify() {
        if !isBatching { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    public func rename(_ id: String, to name: String) throws {
        guard var card = card(id) else { return }
        card.rename(name)
        try save(card)
    }

    /// 空的就是删除
    public func setNote(_ id: String, _ event: Event, _ note: String) throws {
        guard var card = card(id) else { return }
        card.setNote(note, for: event)
        try save(card)
    }

    public func setPinned(_ id: String, _ isPinned: Bool) throws {
        guard var card = card(id) else { return }
        card.pin(isPinned)
        try save(card)
    }

    public func setColor(_ id: String, _ color: String?) throws {
        guard var card = card(id) else { return }
        card.setColor(color)
        try save(card)
    }

    public func delete(_ id: String) throws {
        try FileManager.default.removeItem(at: file(id))
        cards.removeAll { $0.id == id }
        decoded[id] = nil
        if !isReceiving { onLocalChange?(.deleted(id)) }
        notify()
    }

    /// 撤销删除，原样放回。撤销前又读了同一张卡的，合并。
    public func restore(_ card: SavedCard) throws {
        if match(card.snapshot) == nil, self.card(card.id) == nil { return try save(card) }
        let merged = try add(card.snapshot, id: card.id, name: card.name, color: card.color, notes: card.notes ?? [:])
        if card.isPinned == true { try setPinned(merged.id, true) }
    }

    public func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    private func save(_ card: SavedCard) throws {
        try JSONEncoder.cards.encode(card).write(to: file(card.id), options: [.atomic, .completeFileProtectionUnlessOpen])
        cards.removeAll { $0.id == card.id }
        cards.append(card)
        sort()
        if !isReceiving { onLocalChange?(.saved(card)) }
        notify()
    }

    private func sort() { cards.sort { $0.snapshot.readAt > $1.snapshot.readAt } }
}

/// 存卡与导出用同一种写法。时间只写到秒
extension JSONEncoder {
    public static var cards: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    public static var cards: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
