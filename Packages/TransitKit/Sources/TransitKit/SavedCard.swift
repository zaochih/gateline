import Foundation

/// 存下的一张卡：卡内原文，加上用户自己写的卡名、主题色、备注与置顶。
public struct SavedCard: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public private(set) var name: String?
    /// 6 位十六进制 RGB，如 `"CC0000"`；为空时用默认色
    public private(set) var color: String?
    public var snapshot: CardSnapshot
    /// 记录原文 → 备注
    public private(set) var notes: [String: String]?
    public private(set) var isPinned: Bool?
    /// 用户上次改卡名、主题色、置顶与各条备注的时间，合并两台设备的改动时用。删掉的备注只在这里留下时间。
    /// 以前存的没有
    private var edits: [String: Date]?

    private static let (nameKey, pinKey, colorKey) = ("name", "pin", "color")
    private static func noteKey(_ record: String) -> String { "note-" + record }

    public init(id: String, name: String? = nil, color: String? = nil, snapshot: CardSnapshot, notes: [String: String]? = nil) {
        (self.id, self.name, self.color, self.snapshot, self.notes) = (id, name, color, snapshot, notes)
        self.snapshot.readAt = Self.wholeSecond(snapshot.readAt)
    }

    /// 文件里的时间只到秒，内存里的也只留到秒，否则存过再读出来就不相等
    private static func wholeSecond(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }

    public func note(_ event: Event) -> String? { event.note(in: notes) }

    // MARK: 用户改的

    /// 空的就是恢复卡的本名
    public mutating func rename(_ name: String, at date: Date = .now) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.isEmpty ? nil : name
        stamp(Self.nameKey, date)
    }

    public mutating func pin(_ isPinned: Bool, at date: Date = .now) {
        self.isPinned = isPinned ? true : nil
        stamp(Self.pinKey, date)
    }

    /// 空的就是恢复默认色
    public mutating func setColor(_ color: String?, at date: Date = .now) {
        let color = color?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.color = color?.isEmpty == false ? color : nil
        stamp(Self.colorKey, date)
    }

    /// 空的就是删除
    public mutating func setNote(_ note: String, for event: Event, at date: Date = .now) {
        notes = event.setting(note: note, in: notes)
        for record in event.raw { stamp(Self.noteKey(record.hex), date) }
    }

    /// 同一秒里又改，或别的设备的钟快了，也要比上次晚
    private mutating func stamp(_ key: String, _ date: Date) {
        edits = (edits ?? [:]).merging([key: Self.wholeSecond(date)]) { old, new in max(new, old + 1) }
    }

    // MARK: 合并

    /// 并入重新读到或导入的一份。用户自己写的以这份为先
    public func adding(_ snapshot: CardSnapshot, name: String? = nil, color: String? = nil, notes: [String: String] = [:]) -> SavedCard {
        var (result, snapshot) = (self, snapshot)
        snapshot.readAt = Self.wholeSecond(snapshot.readAt)
        result.name = self.name ?? name
        result.color = self.color ?? color
        // 导入的可能比手机里的旧
        result.snapshot = snapshot.readAt < self.snapshot.readAt ? self.snapshot.merging(older: snapshot) : snapshot.merging(older: self.snapshot)
        let all = (self.notes ?? [:]).merging(notes) { mine, _ in mine }
        result.notes = all.isEmpty ? nil : all
        return result
    }

    /// 合并两台设备上的同一张卡：记录取并集，卡名、置顶与每条备注各取后改的。
    /// 哪台并入哪台结果都一样，再并一次也不变，这样来回同步才停得下来
    public func merging(_ other: SavedCard) -> SavedCard {
        var result = self
        result.id = snapshot.identity ?? other.snapshot.identity ?? min(id, other.id)
        let (new, old) = isNewer(than: other) ? (snapshot, other.snapshot) : (other.snapshot, snapshot)
        result.snapshot = new.merging(older: old)

        /// 时间相同或都没有时，有内容的优先，再按内容定，两边才选得一样
        func pick<Value>(_ key: String, _ mine: Value?, _ theirs: Value?, _ order: (Value, Value) -> Bool) -> Value? {
            let (mineAt, theirsAt) = (self.edits?[key] ?? .distantPast, other.edits?[key] ?? .distantPast)
            if mineAt != theirsAt { return mineAt > theirsAt ? mine : theirs }
            guard let mine, let theirs else { return mine ?? theirs }
            return order(mine, theirs) ? theirs : mine
        }
        result.name = pick(Self.nameKey, name, other.name, <)
        result.color = pick(Self.colorKey, color, other.color, <)
        result.isPinned = pick(Self.pinKey, isPinned, other.isPinned) { _, _ in false }
        var notes: [String: String] = [:]
        for record in Set((self.notes ?? [:]).keys).union((other.notes ?? [:]).keys) {
            notes[record] = pick(Self.noteKey(record), self.notes?[record], other.notes?[record], <)
        }
        result.notes = notes.isEmpty ? nil : notes
        let edits = (self.edits ?? [:]).merging(other.edits ?? [:]) { max($0, $1) }
        result.edits = edits.isEmpty ? nil : edits
        return result
    }

    /// 同时读的（同一次读卡，各自又并入了别的），记录多的算新，再按内容定
    private func isNewer(than other: SavedCard) -> Bool {
        let (mine, theirs) = (snapshot, other.snapshot)
        if mine.readAt != theirs.readAt { return mine.readAt > theirs.readAt }
        func count(_ card: CardSnapshot) -> Int {
            card.wallets.reduce(card.feliCa.map { $0.entries.count + ($0.gates?.count ?? 0) } ?? 0) { $0 + $1.records.count + $1.files.count }
        }
        if count(mine) != count(theirs) { return count(mine) > count(theirs) }
        func content(_ card: CardSnapshot) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(card)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        return content(mine) > content(theirs)
    }
}
