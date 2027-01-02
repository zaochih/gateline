import Foundation
import SQLite3

/// 读卡识途 Android 版导出的数据库。里面存有卡内原文，按原文导入，由自己的站点库重新解析。
public struct TripReaderExport: Sendable {
    public struct Card: Sendable {
        public var snapshot: CardSnapshot
        /// 用户起的名字；读卡识途自动填的英文卡名，以及与卡的本名相同的，都不算
        public var name: String?
        /// 6 位十六进制 RGB，如 `"CC0000"`
        public var color: String?
        /// 记录原文 → 备注
        public var notes: [String: String]
    }

    public enum Failure: Error { case notTripReader }

    public private(set) var cards: [Card] = []
    /// 没有可用原文，或是还不认得其存法的卡
    public private(set) var skipped = 0
    /// 导入的卡共有多少条交易
    public private(set) var transactionCount = 0

    private static let automaticNames: Set = [
        "Chongqing Jiaoyun Tong", "Yiju Changtong Card", "Beijing Hutong Card", "Shanghai Public Transportation Card", "Quancheng Tong",
    ]

    public init(url: URL) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        // immutable：不建日志文件，也不改动原文件
        guard sqlite3_open_v2(url.absoluteString + "?immutable=1", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            throw Failure.notTripReader
        }
        let hasColor = Self.rows(handle, "SELECT cdColor FROM card_table LIMIT 0") != nil
        guard let rows = Self.rows(handle, """
                  SELECT cdRawNo, cdLastUpdate, cdTitle, isTU, isCU, cdBalance, cdTURawInfo, cdCURawInfo, isYCT\(hasColor ? ", cdColor" : "") FROM card_table ORDER BY cdLastUpdate DESC
                  """),
              let transactions = Self.rows(handle, """
                  SELECT cdRawNo, txCUResult, txTUResult, txSFI, txCU, txTU18, txComment, txYCT, txDate FROM tran_table ORDER BY txDate DESC, txID DESC
                  """)
        else { throw Failure.notTripReader }

        let decoder = CardDecoder()
        let grouped = Dictionary(grouping: transactions) { $0[0] }
        for row in rows {
            var journeys: [RawRecord] = [], fares: [RawRecord] = [], cityFares: [RawRecord] = [], lingnanFares: [RawRecord] = []
            var notes: [String: String] = [:]
            for transaction in grouped[row[0]] ?? [] {
                let fare = transaction[1].uppercased(), journey = transaction[2].uppercased()
                let sfi = UInt8(transaction[3]).flatMap { $0 == 0 ? nil : $0 } ?? 0x18
                if Bytes(hex: fare)?.count == 23 {
                    // 双钱包卡的同一笔两边都有
                    if transaction[5] == "1" { fares.append(RawRecord(sfi: sfi, hex: fare)) }
                    if transaction[7] == "1" {
                        // 岭南通的记录不写年份，读卡识途推断的在交易时间里
                        let year = Double(transaction[8]).map { ChinaTime.calendar.component(.year, from: Date(timeIntervalSince1970: $0 / 1000)) }
                        lingnanFares.append(RawRecord(sfi: sfi, hex: fare, year: year))
                    } else if transaction[4] == "1" { cityFares.append(RawRecord(sfi: sfi, hex: fare)) }
                }
                if Bytes(hex: journey)?.count == 48 { journeys.append(RawRecord(sfi: 0x1E, hex: journey)) }
                let note = transaction[6].trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty { for hex in [fare, journey] where !hex.isEmpty { notes[hex] = note } }
            }

            let balance = Int(row[5]).flatMap { $0 == -99_999_999 ? nil : $0 }
            let isLingnan = row[8] == "1"
            var wallets: [RawWallet] = []
            for (isPresent, application, info, records) in [
                (row[3] == "1", Application.tUnion, row[6], journeys + fares), (row[4] == "1" && !isLingnan, .cityUnion, row[7], cityFares),
                (isLingnan, .lingnan, row[7], lingnanFares),
                // 双应用的羊城通以交通联合的卡号为标识，那边没有记录也要留着，否则与直接读的对不上
            ] where isPresent && (isLingnan || !records.isEmpty) {
                let wallet = RawWallet(application: application, balance: balance, files: info.isEmpty ? [:] : ["15": info.uppercased()], records: records)
                if CardInfo(wallet).number != nil { wallets.append(wallet) }
            }
            guard !wallets.isEmpty, let milliseconds = Double(row[1]) else {
                skipped += 1
                continue
            }
            transactionCount += grouped[row[0]]?.count ?? 0
            let title = row[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let color = hasColor ? Int64(row[9]).flatMap { $0 == 0 ? nil : String(format: "%06X", UInt32(truncatingIfNeeded: $0) & 0x00FF_FFFF) } : nil
            let snapshot = CardSnapshot(readAt: Date(timeIntervalSince1970: (milliseconds / 1000).rounded(.down)), wallets: wallets)
            let isAutomatic = title.isEmpty || Self.automaticNames.contains(title) || decoder.wallets(snapshot).contains { $0.name == title }
            cards.append(Card(snapshot: snapshot, name: isAutomatic ? nil : title, color: color, notes: notes))
        }
    }

    private static func rows(_ handle: OpaquePointer?, _ sql: String) -> [[String]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var result: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(statement)).map { column in
                    sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
                })
            case SQLITE_DONE: return result
            default: return nil
            }
        }
    }
}
