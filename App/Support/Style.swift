import TransitKit
import UIKit

extension UIColor {
    static let accent = UIColor(named: "AccentColor")!
    /// 白字的按钮底色，深浅色通用
    static let accentFill = UIColor(rgb: 0xAD500D)

    convenience init(rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    convenience init?(hex: String) {
        guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
        self.init(rgb: rgb)
    }

    /// 转为 6 位大写十六进制 RGB
    var hexString: String {
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&red, green: &green, blue: &blue, alpha: nil)
        let clamp = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", clamp(red), clamp(green), clamp(blue))
    }

    /// 按比例混入另一种颜色，得到不透明底色
    func blended(with other: UIColor, fraction: CGFloat) -> UIColor {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 1)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 1)
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * fraction, green: g1 + (g2 - g1) * fraction, blue: b1 + (b2 - b1) * fraction, alpha: 1)
    }

    /// 线路的标志色。深色模式下太暗的掺些白，才看得清
    static func line(_ rgb: UInt32) -> UIColor {
        let color = UIColor(rgb: rgb)
        return UIColor { traits in
            guard traits.userInterfaceStyle == .dark else { return color }
            var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            let brightness = 0.299 * red + 0.587 * green + 0.114 * blue
            let white = max(0, 0.45 - brightness) / (1 - brightness)
            return UIColor(red: red + (1 - red) * white, green: green + (1 - green) * white, blue: blue + (1 - blue) * white, alpha: 1)
        }
    }
}

extension UILabel {
    /// 行数不限的跟着折行，只许一行的放不下就缩小
    static func make(_ text: String, _ font: UIFont, _ color: UIColor = .label, lines: Int = 0, names: [LocalizedName] = []) -> UILabel {
        let label = UILabel()
        label.font = font
        label.textColor = color
        label.show(text, names: names)
        label.numberOfLines = lines
        label.adjustsFontForContentSizeCategory = true
        label.adjustsFontSizeToFitWidth = lines == 1
        label.minimumScaleFactor = 0.6
        return label
    }

    /// 最后两个词不拆开，免得折行后末行只剩一个词。字特别大时两个词未必放得下，不要用
    func keepLastWords() {
        guard let text = attributedText.map(NSMutableAttributedString.init(attributedString:)) else { return }
        let space = (text.string as NSString).range(of: " ", options: .backwards)
        guard space.location != NSNotFound else { return }
        text.replaceCharacters(in: space, with: "\u{A0}")
        attributedText = text
    }

    /// `names` 是文字里出现的站名与线路，各用各的字形
    func show(_ text: String, names: [LocalizedName]) {
        attributedText = nil // 重用时去掉上一次标的
        self.text = text
        if !names.isEmpty { attributedText = text.marking(names) }
    }
}

extension UIView {
    /// 放进列表的一格里。字的上方自带一点空，上下 18 看着与左右 20 一样
    func fill(with content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        ])
    }
}

extension UIFont {
    /// 卡片里最大的那个数
    static var figure: UIFont { UIFontMetrics(forTextStyle: .title1).scaledFont(for: .rounded(28, weight: .semibold)) }
}

extension Locale {
    /// App 界面用的语言，不一定与系统的地区一致
    static let app = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
}

extension String {
    /// TransitKit 与站点库里的固定用语，如「地铁」「交通联合」，译文按类目分在 App/Terms 里。没收录的是卡名，译名在站点库里
    var term: String {
        let missing = "\u{FFFF}"
        for table in ["TermsCards", "TermsChongqing", "TermsTransport", "TermsPayments", "TermsFields"] {
            let text = Bundle.main.localizedString(forKey: self, value: missing, table: table)
            if text != missing { return text }
        }
        return NameLanguage.ofApp(self)
    }
}

enum Format {
    /// 日元与人民币都写「¥」。两种会同时出现的地方 `isMixed` 给真，日元写成「JP¥」
    static func money(_ value: Int?, currency: String = "CNY", isMixed: Bool = false) -> String {
        guard let value else { return "—" }
        let sign = value < 0 ? "-" : ""
        let number = switch currency {
        case "JPY": (isMixed ? "JP¥" : "¥") + "\(abs(value).formatted(.number))"
        case "HKD": "HK$" + decimal(value)
        default: "¥" + decimal(value)
        }
        return sign + number
    }

    static func isMixed(_ currencies: some Sequence<String>) -> Bool { Set(currencies).isSuperset(of: ["CNY", "JPY"]) }

    /// 各币种的车费，没有的不列
    static func spent(_ spent: [String: Int], isMixed: Bool) -> String {
        let known = spent.filter { $0.value > 0 }
        return known.isEmpty ? money(0, currency: spent.keys.min() ?? "CNY", isMixed: isMixed)
            : known.sorted { $0.key < $1.key }.map { money($0.value, currency: $0.key, isMixed: isMixed) }.joined(separator: "  ")
    }

    static func total(_ total: MonthlyTotal) -> String { total.isComplete ? money(total.amount) : String(localized: "不少于 \(money(total.amount))") }

    /// 离下一档还差多少。记录不全就说不准
    static func nextTier(_ total: MonthlyTotal) -> String? {
        guard total.isComplete, let next = total.next else { return nil }
        let rest = money(next.from - total.amount)
        return next.percent < 100 ? String(localized: "距 \(discountFigure(next.percent)) 折还差 \(rest)") : String(localized: "距恢复原价还差 \(rest)")
    }

    static func discount(_ percent: Int) -> String {
        percent == 100 ? String(localized: "原价") : String(localized: "\(discountFigure(percent)) 折")
    }

    /// 旁白读的一档
    static func tier(from amount: Int, _ percent: Int) -> String {
        percent == 100 ? String(localized: "累计满 ¥\(amount / 100)，按原价") : String(localized: "累计满 ¥\(amount / 100)，打 \(discountFigure(percent)) 折")
    }

    /// 中文写几折，如 8、8.5；其他语言没有「折」，写减去的百分比，如 20%
    private static func discountFigure(_ percent: Int) -> String {
        guard Locale.app.language.languageCode == .chinese else { return "\(100 - percent)%" }
        return percent.isMultiple(of: 10) ? "\(percent / 10)" : "\(percent / 10).\(percent % 10)"
    }

    static func noCharge(isTransfer: Bool) -> String { isTransfer ? String(localized: "换乘优惠") : String(localized: "未扣费") }

    /// 记录里的收支，不带货币符号。日元没有小数，光一个整数看不出是钱，所以带上
    static func change(_ event: Event, currency: String, isMixed: Bool = false, isTransfer: Bool) -> String {
        guard event.isAmountKnown, !event.isIssue else { return "" }
        let number = currency == "JPY" ? money(abs(event.amount), currency: currency, isMixed: isMixed) : decimal(event.amount)
        return event.amount == 0 ? noCharge(isTransfer: isTransfer) : (event.isTopUp ? "+" : "-") + number
    }

    private static func decimal(_ value: Int) -> String {
        "\((abs(value) / 100).formatted(.number)).\(String(format: "%02d", abs(value) % 100))"
    }

    static func signedMoney(_ event: Event, currency: String) -> String {
        (event.amount == 0 ? "" : event.isTopUp ? "+" : "-") + money(abs(event.amount), currency: currency)
    }

    /// 列表里的余额，符号的写法与 `change` 一致。
    static func number(_ value: Int, currency: String) -> String {
        currency == "JPY" ? money(value, currency: currency) : (value < 0 ? "-" : "") + decimal(value)
    }

    /// 每四位一组。
    static func number(_ text: String) -> String {
        stride(from: 0, to: text.count, by: 4).map { String(text.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }

    static func day(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }
    static func month(_ date: Date) -> String { formatter(String(localized: "yyyy年M月")).string(from: date) }
    /// 列表里的日期与时间，年月已在分组标题上。
    static func recent(_ event: Event) -> String {
        let isJapan = event.raw.first?.sfi == 0 // 只记到分
        let day = relativeDay(event.date) ?? formatter(String(localized: "M月d日")).string(from: event.date)
        return event.hasTime ? dayTime(day, isJapan ? clock(event.date) : time(event.date)) : day
    }
    /// 日期与时刻之间，中文空一格，英文用逗号
    private static func dayTime(_ day: String, _ time: String) -> String { String(localized: "\(day) \(time)") }
    private static func relativeDay(_ date: Date) -> String? {
        let calendar = ChinaTime.calendar
        return calendar.isDateInToday(date) ? String(localized: "今天") : calendar.isDateInYesterday(date) ? String(localized: "昨天") : nil
    }
    static func time(_ date: Date) -> String { formatter(Settings.showsSeconds.isOn ? "HH:mm:ss" : "HH:mm").string(from: date) }
    /// 按显示的时分相减，免得与两头的时间对不上。
    static func duration(from start: Date, to end: Date) -> String {
        let minutes = Int(end.timeIntervalSince1970 / 60) - Int(start.timeIntervalSince1970 / 60)
        return minutes < 60 ? String(localized: "\(minutes) 分钟") : String(localized: "\(minutes / 60) 小时 \(minutes % 60) 分钟")
    }
    /// 详情页用，今年的不写年份。完整时间在「原始数据」里。
    static func long(_ event: Event) -> String {
        let date = event.date
        let isThisYear = ChinaTime.calendar.isDate(date, equalTo: .now, toGranularity: .year)
        let day = relativeDay(date) ?? formatter(isThisYear ? String(localized: "M月d日 EEE") : String(localized: "yyyy年M月d日 EEE")).string(from: date)
        return event.hasTime ? dayTime(day, clock(date)) : day
    }
    /// 上次读卡的时间，同「邮件」：当天写时刻，往后只写日期。
    static func read(_ date: Date) -> String {
        let calendar = ChinaTime.calendar
        if calendar.isDateInToday(date) { return formatter("HH:mm").string(from: date) }
        let isThisYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return relativeDay(date) ?? formatter(isThisYear ? String(localized: "M月d日") : String(localized: "yyyy年M月d日")).string(from: date)
    }
    /// 柱状图横轴，只写几月
    static func shortMonth(_ date: Date) -> String { formatter(String(localized: "M月")).string(from: date) }
    static func weekday(_ date: Date) -> String { formatter("EEEEE").string(from: date) }
    static func clock(_ date: Date) -> String { formatter("HH:mm").string(from: date) }
    /// 2026年1月1日至12月31日，同年的后一个不重复写年份
    static func span(_ start: Date, _ end: Date) -> String {
        // 年份写在前面还是后面各语言不同，中文以外的交给系统
        if Locale.app.language.languageCode != .chinese { return interval.string(from: start, to: end) }
        let first = formatter(String(localized: "yyyy年M月d日")).string(from: start)
        if ChinaTime.calendar.isDate(start, inSameDayAs: end) { return first }
        let isSameYear = ChinaTime.calendar.isDate(start, equalTo: end, toGranularity: .year)
        let last = formatter(isSameYear ? String(localized: "M月d日") : String(localized: "yyyy年M月d日")).string(from: end)
        return String(localized: "\(first)至\(last)")
    }
    /// 只有日期
    static func short(_ date: Date, showsYear: Bool) -> String { formatter(showsYear ? String(localized: "yyyy年M月d日") : String(localized: "M月d日")).string(from: date) }
    static func full(_ date: Date) -> String { formatter("yyyy-MM-dd HH:mm:ss").string(from: date) }

    private static let interval: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.locale = .app
        formatter.timeZone = ChinaTime.zone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static var formatters: [String: DateFormatter] = [:]
    private static func formatter(_ format: String) -> DateFormatter {
        if let cached = formatters[format] { return cached }
        let formatter = DateFormatter()
        formatter.locale = .app
        formatter.timeZone = ChinaTime.zone
        formatter.dateFormat = format
        formatters[format] = formatter
        return formatter
    }
}

extension Event {
    /// 重庆公交再分主城与区县
    var cityName: String? {
        labeledArea?.name.term ?? stop.city.map { StationDatabase.shared.cityName($0).map(NameLanguage.ofApp) ?? $0 }
    }

    /// 列表里用的，不带区分同名城市的省份：旁边就是线路与站名，不会认错
    var shortCityName: String? { cityName.map(NameLanguage.withoutProvince) }

    /// 标题之外要另写的线路；北京公交没有站名，写第几站
    var secondaryLine: String? {
        if let from = origin?.secondaryLine, let to = stop.secondaryLine, from != to { return "\(from) → \(to)" }
        return stop.secondaryLine ?? origin?.secondaryLine ?? stopNumber.map { String(localized: "第 \($0) 站") }
    }

    /// 日本的卡一条里有进站与出站，两头都写
    var placeName: String {
        guard let origin, origin.title != stop.title else { return stop.name }
        return [origin, stop].map { $0.station.isEmpty ? String(localized: "未知车站") : $0.stationName }.joined(separator: " → ")
    }

    /// `placeName` 与 `secondaryLine` 里的名称，用来选字形
    var placeNames: [LocalizedName] { [origin, stop].compactMap { $0?.localizedName } }
    var lineNames: [LocalizedName] { [origin, stop].compactMap { $0?.localizedSecondaryLine } }

    var directionName: String? {
        switch direction {
        case .entry: isOnBoard ? String(localized: "上车") : String(localized: "进站")
        case .exit: isOnBoard ? String(localized: "下车") : String(localized: "出站")
        case .cancelledEntry: String(localized: "取消进站")
        case .businessCheck: String(localized: "商务核销")
        case .monthlyReset: String(localized: "累计清零")
        case nil: nil
        }
    }
}

extension Stop {
    /// 站名之外要另写的线路；没有站名时线路已是标题。
    var secondaryLine: String? { station.isEmpty || line.isEmpty ? nil : displayLine }

    /// 按所选的站名语言
    private var localizedStation: LocalizedName { NameLanguage.name(station, city: city, context: line) }
    private var localizedLine: LocalizedName { NameLanguage.name(lineName, city: city, context: station) }
    var stationName: String { localizedStation.text }
    var displayLine: String { localizedLine.text }

    /// `name` 与 `secondaryLine` 连同语言，用来选字形。`name` 只有类型时没有
    var localizedName: LocalizedName? { !station.isEmpty ? localizedStation : !line.isEmpty ? localizedLine : nil }
    var localizedSecondaryLine: LocalizedName? { station.isEmpty || line.isEmpty ? nil : localizedLine }

    /// 线路的标志色
    var lineColor: UInt32? { StationDatabase.shared.lineColor(line, city: city) }

    /// 站名与线路是数据；只有类型时是固定用语
    var name: String { !station.isEmpty ? stationName : !line.isEmpty ? displayLine : kind.term }

    /// 图标在 Assets 里的名字。微软原图的「单轨」没有轨道梁，「高速列车」反而有，所以单轨用后者、磁浮用前者
    private var iconName: String {
        if let facility { return facility == "索道" ? "cableway" : "elevator" }
        return switch kind {
        case "公交", "定制公交", "公共交通": "bus"
        case "BRT": "brt"
        case "地铁", "BOM", "地铁服务中心": "metro"
        case "单轨": "monorail"
        case "轻轨": "light-rail"
        case "有轨电车": "tram"
        case "城际", "铁路", "快轨": "train"
        case "磁浮": "maglev"
        case "轮渡": "ferry"
        case "自行车": "bicycle"
        case "充值", "自助充值", "网上充值", "手机充值", "Apple 钱包充值": "top-up"
        case "便利店", "交通卡服务站": "store"
        case "购物", "消费": "shopping"
        case "「卡码一体」余额转移": "transfer"
        case "出租车": "taxi"
        case "停车场": "parking"
        case "加油站": "fuel"
        case "高速公路": "highway"
        default: "card"
        }
    }

    private static let icons = NSCache<NSString, UIImage>()

    /// 矢量图按要用的宽画好再存着，滚动时不必重画。各图上下没有空边，高度不一
    func icon(width: CGFloat) -> UIImage? {
        let key = "\(iconName) \(width)" as NSString
        if let icon = Self.icons.object(forKey: key) { return icon }
        guard let image = UIImage(named: "Transit/\(iconName)") else { return nil }
        let size = CGSize(width: width, height: width * image.size.height / image.size.width)
        let icon = UIGraphicsImageRenderer(size: size).image { context in
            context.cgContext.interpolationQuality = .high
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        Self.icons.setObject(icon, forKey: key)
        return icon
    }
}

extension UIFont {
    static func rounded(_ size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
    }

    static func digits(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        let size = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: .init(preferredContentSizeCategory: .large)).pointSize
        return UIFontMetrics(forTextStyle: style).scaledFont(for: .monospacedDigitSystemFont(ofSize: size, weight: weight))
    }
}

extension UIViewController {
    /// 确认后删除，几秒内还可以撤销
    func confirmDelete(_ id: String, in store: CardStore, completion: @escaping (Bool) -> Void = { _ in }) {
        let alert = UIAlertController(title: String(localized: "删除这张卡和全部记录？"), message: String(localized: "卡内已被覆盖的旧记录无法再读回"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { _ in completion(false) })
        alert.addAction(UIAlertAction(title: String(localized: "删除"), style: .destructive) { [unowned self] _ in completion(delete(id, in: store)) })
        present(alert, animated: true)
    }

    private func delete(_ id: String, in store: CardStore) -> Bool {
        guard let card = store.card(id), let tabs = tabBarController else { return false }
        let name = card.name ?? store.wallets(card).first?.name.term ?? String(localized: "卡片")
        let cards = (tabs.selectedViewController as? CardsPaneViewController)?.list
        do { try store.delete(id) } catch {
            present(error: error.localizedDescription, title: String(localized: "未能删除"))
            return false
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // 这一页可能已经退出，出错时由标签页来提示
        Toast.show(String(localized: "已删除 \(name)"), in: tabs, clearance: cards?.buttonClearance ?? 0) { [weak tabs] in
            do { try store.restore(card) } catch { tabs?.present(error: error.localizedDescription, title: String(localized: "未能撤销")) }
        }
        return true
    }

    /// 留空就恢复卡的本名，即 `placeholder`
    func rename(_ id: String, placeholder: String?, in store: CardStore) {
        let alert = UIAlertController(title: String(localized: "重命名"), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = store.card(id)?.name
            field.placeholder = placeholder
            field.clearButtonMode = .always
        }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "完成"), style: .default) { [unowned self, unowned alert] _ in
            do { try store.rename(id, to: alert.textFields?.first?.text ?? "") } catch { present(error: error.localizedDescription, title: String(localized: "未能保存")) }
        })
        present(alert, animated: true)
    }

    func present(error message: String, title: String) {
        let alert = UIAlertController(title: title, message: message.isEmpty ? nil : message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "好"), style: .default))
        present(alert, animated: true)
    }
}

/// 横着又够宽时分左右两栏：iPhone 横屏、iPhone Duo 展开
extension UIView {
    var fitsColumns: Bool { bounds.width > bounds.height && bounds.width >= 640 }
    /// 两栏的分界。iPhone Duo 展开时在屏幕正中，对着折痕；别的时候在内容正中，两栏一样宽
    var columnCenter: CGFloat {
        bounds.height > 500 ? bounds.midX : layoutMarginsGuide.layoutFrame.midX
    }
    /// 列表在内侧不留边，中间的空要自己让出来
    static let columnGap: CGFloat = 16
    var columns: (left: CGRect, right: CGRect) {
        var (left, right) = bounds.divided(atDistance: columnCenter - bounds.minX, from: .minXEdge)
        // iOS 26 之前的列表在内侧也留边，两栏叠过去一点抵掉
        let margin: CGFloat = if #available(iOS 26, *) { 0 } else { layoutMargins.left - safeAreaInsets.left }
        let half = Self.columnGap / 2 - margin
        left.size.width -= half
        right.origin.x += half
        right.size.width -= half
        return (left, right)
    }
}

extension UIScrollView {
    /// 内容滚到导航栏和标签栏下面时渐进模糊，不留硬边。iOS 26 之前的栏自带底色，不用管
    func softenEdges() {
        guard #available(iOS 26, *) else { return }
        topEdgeEffect.style = .soft
        bottomEdgeEffect.style = .soft
    }

    /// 内容放得下就上下居中、固定不动，放不下照旧从顶上排起、可以滚动。传空则不居中
    func centerContent(_ height: CGFloat?) {
        let space = bounds.height - safeAreaInsets.top - safeAreaInsets.bottom
        let isFixed = height.map { $0 <= space } ?? false
        // 列表自己会在末尾多留空，不能靠内容高度判断，直接关掉滚动
        if isScrollEnabled == isFixed { isScrollEnabled = !isFixed }
        if #available(iOS 26, *) {
            for effect in [topEdgeEffect, bottomEdgeEffect] where effect.isHidden != isFixed { effect.isHidden = isFixed }
        }
        // 关掉滚动后系统就不再让出安全区，差的自己补上
        let system = adjustedContentInset.top - contentInset.top
        let top = isFixed ? safeAreaInsets.top + ((space - (height ?? 0)) / 2).rounded() - system : 0
        let isMoved = abs(contentInset.top - top) > 0.5
        if isMoved { contentInset.top = top }
        if isMoved || (isFixed && abs(contentOffset.y + adjustedContentInset.top) > 0.5) { contentOffset.y = -adjustedContentInset.top }
    }
}

/// 给还没滚到的行先估一个接近的高度。
///
/// 系统估得矮很多（约 40 点，实际约 60），滚到了才量出实际的。内容边滚边变长，用力一滚会撞上原先估的底，停在半截。
@MainActor
final class RowHeights {
    private weak var list: UICollectionView?
    private let height: (IndexPath) -> CGFloat?
    private var run = 0

    init(_ list: UICollectionView, height: @escaping (IndexPath) -> CGFloat?) { (self.list, self.height) = (list, height) }

    /// 换了内容或宽度之后调用。趁空闲一组一组来，不耽误打开
    func update() {
        run += 1
        schedule(0, run)
    }

    private func schedule(_ section: Int, _ run: Int) {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.run == run, let list = self.list, section < list.numberOfSections else { return }
                self.fill(section, in: list)
                self.schedule(section + 1, run)
            }
        }
    }

    private func fill(_ section: Int, in list: UICollectionView) {
        let layout = list.collectionViewLayout
        for item in 0..<list.numberOfItems(inSection: section) {
            let path = IndexPath(item: item, section: section)
            // 折了行的只会更高，所以已经够高的是量过的，不动
            guard let height = height(path), let old = layout.layoutAttributesForItem(at: path), old.size.height < height - 0.5,
                  list.cellForItem(at: path) == nil, let new = old.copy() as? UICollectionViewLayoutAttributes else { continue }
            new.size.height = height
            if layout.shouldInvalidateLayout(forPreferredLayoutAttributes: new, withOriginalAttributes: old) {
                layout.invalidateLayout(with: layout.invalidationContext(forPreferredLayoutAttributes: new, withOriginalAttributes: old))
            }
        }
    }
}

/// 上下两张卡片之间的空，各页一致
enum CardSpacing {
    static let plain: CGFloat = 18
    /// 下一张有小标题时，卡片到小标题的空；标题自己带着高度
    static let beforeTitle: CGFloat = 4
}
