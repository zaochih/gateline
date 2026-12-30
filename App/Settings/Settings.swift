import Foundation

enum Settings: String {
    case autoSave, showsSeconds
    /// 调试：读卡时存下全部能读的文件
    case readsEverything

    static func register() {
        UserDefaults.standard.register(defaults: [autoSave.rawValue: false, showsSeconds.rawValue: true])
    }

    var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: rawValue) }
        nonmutating set {
            UserDefaults.standard.set(newValue, forKey: rawValue)
        }
    }
}
