import TransitKit
import UIKit

extension UIColor {
    static let accent = UIColor(named: "AccentColor")!
    /// 白字的按钮底色，深浅色通用
    static let accentFill = UIColor(rgb: 0xAD500D)

    convenience init(rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension UILabel {
    /// 行数不限的跟着折行，只许一行的放不下就缩小
    static func make(_ text: String, _ font: UIFont, _ color: UIColor = .label, lines: Int = 0) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.numberOfLines = lines
        label.adjustsFontForContentSizeCategory = true
        label.adjustsFontSizeToFitWidth = lines == 1
        label.minimumScaleFactor = 0.6
        return label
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

enum Format {
    static func money(_ value: Int?, currency: String = "CNY") -> String {
        guard let value else { return "—" }
        let sign = value < 0 ? "-" : ""
        let number = switch currency {
        case "JPY": "¥\(abs(value).formatted(.number))"
        case "HKD": "HK$" + decimal(value)
        default: "¥" + decimal(value)
        }
        return sign + number
    }

    static func total(_ total: MonthlyTotal) -> String { (total.isComplete ? "" : "至少 ") + money(total.amount) }

    /// 离下一档还差多少。记录不全就说不准
    static func nextTier(_ total: MonthlyTotal) -> String? {
        guard total.isComplete, let next = total.next else { return nil }
        return "距\(next.percent < 100 ? " " : "恢复")\(discount(next.percent))还差 \(money(next.from - total.amount))"
    }

    static func discount(_ percent: Int) -> String {
        percent == 100 ? "原价" : (percent.isMultiple(of: 10) ? "\(percent / 10)" : "\(percent / 10).\(percent % 10)") + " 折"
    }

    static func noCharge(isTransfer: Bool) -> String { isTransfer ? "换乘优惠" : "未扣费" }

    /// 记录里的收支，不带货币符号。
    static func change(_ event: Event, currency: String, isTransfer: Bool) -> String {
        let number = currency == "JPY" ? abs(event.amount).formatted(.number) : decimal(event.amount)
        return event.amount == 0 ? noCharge(isTransfer: isTransfer) : (event.isTopUp ? "+" : "-") + number
    }

    private static func decimal(_ value: Int) -> String {
        "\((abs(value) / 100).formatted(.number)).\(String(format: "%02d", abs(value) % 100))"
    }

    static func signedMoney(_ event: Event, currency: String) -> String {
        (event.amount == 0 ? "" : event.isTopUp ? "+" : "-") + money(abs(event.amount), currency: currency)
    }

    /// 不带货币符号的余额。
    static func number(_ value: Int, currency: String) -> String {
        (value < 0 ? "-" : "") + (currency == "JPY" ? abs(value).formatted(.number) : decimal(value))
    }

    /// 每四位一组。
    static func number(_ text: String) -> String {
        stride(from: 0, to: text.count, by: 4).map { String(text.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }

    static func day(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }
    static func month(_ date: Date) -> String { formatter("yyyy年M月").string(from: date) }
    /// 列表里的日期与时间，年月已在分组标题上。
    static func recent(_ date: Date) -> String { (relativeDay(date) ?? formatter("d日").string(from: date)) + " " + time(date) }
    private static func relativeDay(_ date: Date) -> String? {
        let calendar = ChinaTime.calendar
        return calendar.isDateInToday(date) ? "今天" : calendar.isDateInYesterday(date) ? "昨天" : nil
    }
    static func time(_ date: Date) -> String { formatter(Settings.showsSeconds.isOn ? "HH:mm:ss" : "HH:mm").string(from: date) }
    /// 按显示的时分相减，免得与两头的时间对不上。
    static func duration(from start: Date, to end: Date) -> String {
        let minutes = Int(end.timeIntervalSince1970 / 60) - Int(start.timeIntervalSince1970 / 60)
        return minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }
    /// 详情页用，今年的不写年份。完整时间在「原始数据」里。
    static func long(_ date: Date) -> String {
        let isThisYear = ChinaTime.calendar.isDate(date, equalTo: .now, toGranularity: .year)
        let day = relativeDay(date) ?? formatter(isThisYear ? "M月d日 EEE" : "yyyy年M月d日 EEE").string(from: date)
        return day + " " + formatter("HH:mm").string(from: date)
    }
    /// 上次读卡的时间，同「邮件」：当天写时刻，往后只写日期。
    static func read(_ date: Date) -> String {
        let calendar = ChinaTime.calendar
        if calendar.isDateInToday(date) { return formatter("HH:mm").string(from: date) }
        let isThisYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return relativeDay(date) ?? formatter(isThisYear ? "M月d日" : "yyyy年M月d日").string(from: date)
    }
    static func clock(_ date: Date) -> String { formatter("HH:mm").string(from: date) }
    /// 2026年1月1日至12月31日，同年的后一个不重复写年份
    static func span(_ start: Date, _ end: Date) -> String {
        let first = formatter("yyyy年M月d日").string(from: start)
        if ChinaTime.calendar.isDate(start, inSameDayAs: end) { return first }
        let isSameYear = ChinaTime.calendar.isDate(start, equalTo: end, toGranularity: .year)
        return first + "至" + formatter(isSameYear ? "M月d日" : "yyyy年M月d日").string(from: end)
    }
    /// 只有日期
    static func short(_ date: Date, showsYear: Bool) -> String { formatter(showsYear ? "yyyy年M月d日" : "M月d日").string(from: date) }
    static func full(_ date: Date) -> String { formatter("yyyy-MM-dd HH:mm:ss").string(from: date) }

    private static var formatters: [String: DateFormatter] = [:]
    private static func formatter(_ format: String) -> DateFormatter {
        if let cached = formatters[format] { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = ChinaTime.zone
        formatter.dateFormat = format
        formatters[format] = formatter
        return formatter
    }
}

extension Event {
    /// 重庆公交再分主城与区县
    var cityName: String? {
        stop.city.map { (StationDatabase.shared.cityName($0) ?? $0) + (chongqingArea?.name ?? "") }
    }
}

extension Stop {
    /// 站名之外要另写的线路；没有站名时线路已是标题。
    var secondaryLine: String? { station.isEmpty || line.isEmpty ? nil : lineName }

    var emoji: String {
        if line.hasSuffix("电梯") || line.hasSuffix("扶梯") { return "🛗" }
        if line.hasSuffix("索道") { return "🚠" }
        return switch kind {
        case "公交", "定制公交", "公共交通": "🚌"
        case "BRT": "🚍"
        case "地铁", "BOM", "地铁服务中心": "🚇"
        case "单轨": "🚝"
        case "轻轨": "🚈"
        case "有轨电车": "🚊"
        case "城际", "铁路", "快轨": "🚆"
        case "磁浮": "🚄"
        case "轮渡": "⛴️"
        case "自行车": "🚲"
        case "充值", "自助充值", "网上充值": "💴"
        case "便利店", "交通卡服务站": "🏪"
        case "购物", "消费": "🛍️"
        case "「卡码一体」余额转移": "💸"
        case "出租车": "🚕"
        case "停车场": "🅿️"
        case "加油站": "⛽️"
        case "高速公路": "🛣️"
        default: "💳"
        }
    }
}

extension Direction {
    var name: String {
        switch self {
        case .entry: "进站"
        case .exit: "出站"
        }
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
        let alert = UIAlertController(title: "删除这张卡和全部记录？", message: "卡内已被覆盖的旧记录无法再读回", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completion(false) })
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [unowned self] _ in completion(delete(id, in: store)) })
        present(alert, animated: true)
    }

    private func delete(_ id: String, in store: CardStore) -> Bool {
        guard let card = store.card(id), let tabs = tabBarController else { return false }
        let name = card.name ?? CardDecoder().wallets(card.snapshot).first?.name ?? "卡片"
        let cards = (tabs.selectedViewController as? CardsPaneViewController)?.list
        do { try store.delete(id) } catch {
            present(error: error.localizedDescription, title: "没能删除")
            return false
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // 这一页可能已经退出，出错时由标签页来提示
        Toast.show("已删除 \(name)", in: tabs, clearance: cards?.buttonClearance ?? 0) { [weak tabs] in
            do { try store.restore(card) } catch { tabs?.present(error: error.localizedDescription, title: "没能撤销") }
        }
        return true
    }

    /// 留空就恢复卡的本名，即 `placeholder`
    func rename(_ id: String, placeholder: String?, in store: CardStore) {
        let alert = UIAlertController(title: "重命名", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = store.card(id)?.name
            field.placeholder = placeholder
            field.clearButtonMode = .always
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "完成", style: .default) { [unowned self, unowned alert] _ in
            do { try store.rename(id, to: alert.textFields?.first?.text ?? "") } catch { present(error: error.localizedDescription, title: "没能保存") }
        })
        present(alert, animated: true)
    }

    func present(error message: String, title: String) {
        let alert = UIAlertController(title: title, message: message.isEmpty ? nil : message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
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
