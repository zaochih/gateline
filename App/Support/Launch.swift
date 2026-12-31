import Foundation
import TransitKit

extension CardStore {
    static func launch() -> CardStore {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DemoCards") { return DemoCards.store() }
        #endif
        return CardStore(folder: .applicationSupportDirectory.appending(path: "Cards", directoryHint: .isDirectory))
    }
}

extension CloudSync {
    /// 没有配置容器的版本不能碰 CloudKit，一碰就闪退。示例卡不传
    static func launch(_ store: CardStore) -> CloudSync? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DemoCards") { return nil }
        #endif
        guard let container = Bundle.main.object(forInfoDictionaryKey: "CloudContainer") as? String, !container.isEmpty else { return nil }
        // 经 TestFlight 与 App Store 发的包里没有描述文件
        let isDevelopment = ["embedded.mobileprovision", "Contents/embedded.provisionprofile"].contains {
            FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appending(path: $0).path)
        }
        return CloudSync(store: store, container: container, environment: isDevelopment ? .development : .production, file: .applicationSupportDirectory.appending(path: "CloudSync.json"))
    }
}
