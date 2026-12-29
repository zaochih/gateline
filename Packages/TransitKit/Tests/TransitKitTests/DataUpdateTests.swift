import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import TransitKit

/// 会换掉共用的站点库，内容与内置的相同，只改版本号，不影响其他测试。
@Suite(.serialized) struct 在线数据 {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let newer = StationDatabase.bundled.version + 1

    private func data(_ sql: String) throws -> Data {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.copyItem(at: Bundle.module(), to: url)
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        return try Data(contentsOf: url)
    }

    private func manifest(_ data: Data, version: Int) -> DataManifest {
        DataManifest(format: 1, version: version, file: "a.sqlite", size: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private func reset() {
        StationDatabase.use(.bundled)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func 装上后重开仍在用() throws {
        defer { reset() }
        let data = try data("UPDATE meta SET value = '\(newer)' WHERE key = 'version'")
        try StationDatabase.install(data, manifest: manifest(data, version: newer), in: folder)
        #expect(StationDatabase.shared.version == newer)
        #expect(MonthlyDiscount.all.count == 8)
        StationDatabase.use(.bundled)
        StationDatabase.load(from: folder)
        #expect(StationDatabase.shared.version == newer)
    }

    @Test func 不对的不装() throws {
        defer { reset() }
        let good = try data("UPDATE meta SET value = '\(newer)' WHERE key = 'version'")
        var wrong = manifest(good, version: newer)
        wrong.sha256 = String(repeating: "0", count: 64)
        #expect(throws: (any Error).self) { try StationDatabase.install(good, manifest: wrong, in: folder) }
        #expect(throws: (any Error).self) { try StationDatabase.install(good, manifest: manifest(good, version: newer + 1), in: folder) }
        for sql in ["DROP TABLE device", "UPDATE meta SET value = '2' WHERE key = 'format'", "DELETE FROM document"] {
            let bad = try data(sql)
            #expect(throws: (any Error).self) { try StationDatabase.install(bad, manifest: manifest(bad, version: StationDatabase.bundled.version), in: folder) }
        }
        #expect(StationDatabase.shared.version == StationDatabase.bundled.version)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "stations.new").path))
    }

    @Test func 不比内置的新就删掉() throws {
        defer { reset() }
        let same = try data("")
        try StationDatabase.install(same, manifest: manifest(same, version: StationDatabase.bundled.version), in: folder)
        StationDatabase.use(.bundled)
        StationDatabase.load(from: folder)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "stations.sqlite").path))
    }

    @Test func 版本里的日期() {
        #expect(DataManifest.date(2026122901) == "2026-12-29")
    }
}

private extension Bundle {
    static func module() -> URL {
        URL(filePath: #filePath).appending(path: "../../../Sources/TransitKit/Resources/stations.sqlite").standardizedFileURL
    }
}
