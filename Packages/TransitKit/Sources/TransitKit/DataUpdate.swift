import CryptoKit
import Foundation

/// 发布在线数据时一并写的清单，由 tools/publish_data.py 生成。
public struct DataManifest: Codable, Hashable, Sendable {
    public var format: Int
    public var version: Int
    /// 与清单同目录的文件名
    public var file: String
    /// 解压后的字节数与校验值
    public var size: Int
    public var sha256: String

    /// yyyy-MM-dd
    public var date: String { Self.date(version) }

    static func date(_ version: Int) -> String {
        let digits = String(version)
        guard digits.count == 10 else { return digits }
        return [digits.prefix(4), digits.dropFirst(4).prefix(2), digits.dropFirst(6).prefix(2)].joined(separator: "-")
    }

    /// 这一版 App 能用
    public var isSupported: Bool { format == StationDatabase.format && !file.contains("/") }
}

extension StationDatabase {
    private static func file(in folder: URL) -> URL { folder.appending(path: "stations.sqlite") }

    /// 启动时：下载过的比内置的新才用，否则（App 更新后，或文件坏了）删掉。
    public static func load(from folder: URL) {
        let url = file(in: folder)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let database = try? StationDatabase(url: url), database.version > bundled.version {
            use(database)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 校验下载的数据，存下并换上。有任何不对就抛错，仍用原来的。
    public static func install(_ data: Data, manifest: DataManifest, in folder: URL) throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard manifest.isSupported, data.count == manifest.size, digest == manifest.sha256 else { throw CocoaError(.fileReadCorruptFile) }
        var folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 可以重新下载，不必备份
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)

        let staging = folder.appending(path: "stations.new")
        try data.write(to: staging, options: .atomic)
        do {
            guard try StationDatabase(url: staging).version == manifest.version else { throw CocoaError(.fileReadCorruptFile) }
            let url = file(in: folder)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: staging, to: url)
            use(try StationDatabase(url: url))
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }
}
