import Foundation

/// 备注按卡内原文记：重新读卡、合并、更新站点库都不会丢。
extension Event {
    public func note(in notes: [String: String]?) -> String? { raw.lazy.compactMap { notes?[$0.hex] }.first }

    /// 一次乘车可能有两条原文，都记上，日后只剩一条也认得。空的就是删除。
    public func setting(note: String, in notes: [String: String]?) -> [String: String]? {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var notes = notes ?? [:]
        for record in raw { notes[record.hex] = note.isEmpty ? nil : note }
        return notes.isEmpty ? nil : notes
    }
}
