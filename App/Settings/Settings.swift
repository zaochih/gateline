import Foundation

enum Settings: String {
    case autoSave, showsSeconds
    /// 有新数据时直接下载换上，不提醒
    case silentUpdate
    /// 调试：读卡时存下全部能读的文件
    case readsEverything

    static func register() {
        UserDefaults.standard.register(defaults: [autoSave.rawValue: false, showsSeconds.rawValue: true])
    }

    var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: rawValue) }
        nonmutating set {
            UserDefaults.standard.set(newValue, forKey: rawValue)
            #if ONLINE_DATA
            // 正有更新等着，打开就直接换上
            if self == .silentUpdate, newValue { Task { @MainActor in DataUpdater.shared.checkIfDue() } }
            #endif
        }
    }
}
