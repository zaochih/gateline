// 默认不编进 App，见 project.yml 的 ONLINE_DATA
#if ONLINE_DATA
import Foundation
import TransitKit

/// 站点与优惠数据的在线更新。每天最多自动查一次，请求里不带任何卡片信息。
@MainActor
final class DataUpdater {
    static let shared = DataUpdater()
    /// 状态变了
    static let didChange = Notification.Name("DataUpdaterDidChange")
    /// 换上了新数据，卡片要重新解析
    static let didInstall = Notification.Name("DataUpdaterDidInstall")

    enum State: Equatable {
        case idle, checking, upToDate, available(DataManifest), downloading, failed

        var isBusy: Bool { self == .checking || self == .downloading }
    }

    private(set) var state = State.idle {
        didSet { if state != oldValue { NotificationCenter.default.post(name: Self.didChange, object: self) } }
    }

    private static let base = URL(string: "https://data.gateline.zaochih.com/v1/")!
    private nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "Data", directoryHint: .isDirectory)
    private static let checkedKey = "dataCheckedAt", manifestKey = "dataManifest"
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private var version: Int {
        #if DEBUG
        // `-DemoOldData` 假装现有的数据很旧
        if !hasInstalled, ProcessInfo.processInfo.arguments.contains("-DemoOldData") { return 0 }
        #endif
        return StationDatabase.shared.version
    }
    private var hasInstalled = false

    func launch() {
        StationDatabase.load(from: Self.folder)
        // 上次查到、还没更新的，继续提醒
        if let data = UserDefaults.standard.data(forKey: Self.manifestKey), let manifest = try? JSONDecoder().decode(DataManifest.self, from: data) {
            offer(manifest)
        }
    }

    /// 回到前台时
    func checkIfDue() {
        guard !state.isBusy else { return }
        if Settings.silentUpdate.isOn, case .available = state { return update(isAutomatic: true) }
        let last = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date ?? .distantPast
        guard !(0..<86400).contains(Date().timeIntervalSince(last)) else { return }
        check(isAutomatic: true)
    }

    func check(isAutomatic: Bool = false) {
        guard !state.isBusy else { return }
        let before = state
        state = .checking
        Task {
            do {
                let manifest = try JSONDecoder().decode(DataManifest.self, from: try await fetch("manifest.json", isAutomatic: isAutomatic))
                UserDefaults.standard.set(Date(), forKey: Self.checkedKey)
                offer(manifest)
                if Settings.silentUpdate.isOn, case .available = state { update(isAutomatic: true) }
            } catch {
                // 自动查的失败了不打扰，下次再查
                state = isAutomatic ? before : .failed
            }
        }
    }

    func update(isAutomatic: Bool = false) {
        guard case let .available(manifest) = state else { return }
        state = .downloading
        Task {
            do {
                let data = try await fetch(manifest.file, isAutomatic: isAutomatic)
                try await Task.detached { try StationDatabase.install(data, manifest: manifest, in: Self.folder) }.value
                hasInstalled = true
                UserDefaults.standard.removeObject(forKey: Self.manifestKey)
                state = .upToDate
                NotificationCenter.default.post(name: Self.didInstall, object: self)
            } catch {
                state = isAutomatic ? .available(manifest) : .failed
            }
        }
    }

    private func offer(_ manifest: DataManifest) {
        guard manifest.isSupported, manifest.version > version else {
            UserDefaults.standard.removeObject(forKey: Self.manifestKey)
            state = .upToDate
            return
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(manifest), forKey: Self.manifestKey)
        state = .available(manifest)
    }

    /// 自动的不在低数据模式下进行
    private func fetch(_ name: String, isAutomatic: Bool) async throws -> Data {
        var request = URLRequest(url: Self.base.appending(path: name))
        request.allowsConstrainedNetworkAccess = !isAutomatic
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
#endif
