import Foundation
import TransitKit

/// 车站与线路用哪种语言写。没有译名的写原名；统计按原名归并，换了语言也不变。
enum NameLanguage: String, CaseIterable {
    /// 当地站牌上的：中国卡是中文，日本卡是日文
    case original
    case app
    case simplified
    case traditional
    case english

    static let didChange = Notification.Name("NameLanguageDidChange")

    /// 没选过时：中文界面写原名，看不懂中文的跟着界面
    private static var preset: NameLanguage { Locale.app.language.languageCode == .chinese ? .original : .app }

    static var current: NameLanguage {
        get { UserDefaults.standard.string(forKey: "nameLanguage").flatMap(NameLanguage.init) ?? preset }
        set {
            guard newValue != current else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: "nameLanguage")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// 语言用它自己的文字写
    var title: String {
        switch self {
        case .original: String(localized: "原名")
        case .app: String(localized: "跟随应用语言")
        case .simplified: "简体中文"
        case .traditional: "繁體中文"
        case .english: "English"
        }
    }

    var caption: String? {
        switch self {
        case .original, .app: nil
        case .simplified: String(localized: "简体中文")
        case .traditional: String(localized: "繁体中文")
        case .english: String(localized: "英语")
        }
    }

    /// 「跟随应用语言」换成具体的语言
    private var resolved: NameLanguage {
        guard self == .app else { return self }
        let language = Locale.app.language
        guard language.languageCode == .chinese else { return language.languageCode == .english ? .english : .original }
        return language.script == .hanTraditional ? .traditional : .simplified
    }

    /// 城市名与卡名没有单独的设置，跟着 App 的语言。没有译名的写原名
    static func ofApp(_ name: String) -> String {
        switch NameLanguage.app.resolved {
        case .traditional: StationDatabase.shared.traditionalName(name, city: "") ?? name
        case .english: StationDatabase.shared.englishName(name, city: "") ?? name
        default: name
        }
    }

    /// 省级代码的名称
    static func province(_ code: String) -> String? {
        StationDatabase.shared.provinceName(code).map { name in
            switch NameLanguage.app.resolved {
            case .traditional: name.traditional
            case .english: name.english
            default: name.simplified
            }
        }
    }

    /// 「Fuzhou (Fujian)」写成「Fuzhou」。省份是编译站点库时给拼音相同的城市加的
    static func withoutProvince(_ city: String) -> String { city.replacing(/\s\([^)]*\)$/, with: "") }

    /// `city` 是城市代码或城市名，日本的没有。`context` 见 `StationDatabase.japanName`
    static func name(_ name: String, city: String?, context: String? = nil) -> LocalizedName {
        let language = current.resolved
        let local = LocalizedName(text: name, language: city == nil ? "ja" : "zh-Hans")
        // 没有译名时写的是原名，字形也要用原名的
        func translated(_ text: String?, _ code: String) -> LocalizedName { text.map { LocalizedName(text: $0, language: code) } ?? local }
        if language != .original, city == nil, let japan = StationDatabase.shared.japanName(name, context: context) {
            return switch language {
            case .english: translated(japan.english, "en")
            case .traditional: translated(japan.traditional, "zh-Hant")
            default: translated(japan.simplified, "zh-Hans")
            }
        }
        return switch language {
        case .original, .app, .simplified: local
        case .traditional: translated(StationDatabase.shared.traditionalName(name, city: city), "zh-Hant")
        case .english: translated(StationDatabase.shared.englishName(name, city: city), "en")
        }
    }
}

/// 站名、线路或公司名，连同实际写成的语言。汉字的字形系统默认跟着界面语言走，不看文字本身，所以要标明
struct LocalizedName {
    var text: String
    var language: String
}

extension String {
    /// 给其中的几个名称标上语言。`names` 按出现的先后
    func marking(_ names: [LocalizedName]) -> NSAttributedString {
        let marked = NSMutableAttributedString(string: self)
        var start = startIndex
        for name in names {
            guard !name.text.isEmpty, let range = self[start...].firstRange(of: name.text) else { continue }
            marked.addAttribute(.languageIdentifier, value: name.language, range: NSRange(range, in: self))
            start = range.upperBound
        }
        return marked
    }
}
