import Foundation

/// 卡内原文里的一个字段。
public struct RecordField: Hashable, Sendable {
    public var name: String
    public var hex: String
    /// 金额字段的值，单位为分
    public var money: Int?
    /// 次数
    public var count: Int?
}

extension RawRecord {
    /// 没写过的记录，只有开头几个字节。`key` 是文件的键，主目录下的前面有 MF：
    /// 1A 开头 6 个字节；19 是记录号与其后的长度，如 03 4E，别的卡长度不同
    public static func isEmptyFile(_ key: String, _ hex: String) -> Bool {
        guard let bytes = Bytes(hex: hex), bytes.count > 2 else { return false }
        return switch (key.hasPrefix("MF") ? key.dropFirst(2) : key[...]).prefix(3) {
        case "1A", "1AR": bytes.dropFirst(6).allSatisfy { $0 == 0 }
        case "19R": Int(bytes[1]) == bytes.count - 2 && bytes.dropFirst(2).allSatisfy { $0 == 0 }
        default: false
        }
    }

    /// 交易或行程记录自己的时间
    var date: Date? {
        guard let bytes = Bytes(hex: hex) else { return nil }
        return switch sfi {
        case 0x18: ChinaTime.date(bytes.slice(16..<23))
        case 0x1E: ChinaTime.date(bytes.slice(25..<32))
        default: nil
        }
    }

    /// 原文里有没有这个时间，精确到秒。多数是 BCD，年份两位或四位；上海的 07 按位压缩。
    func mentions(_ date: Date) -> Bool { Bytes(hex: hex).map { Self.mentions(.init(date), in: $0, sfi: sfi) } ?? false }

    /// 要找的时间。一笔要对着卡里每条记录找，所以先拆好
    struct Moment {
        let year, month, day, hour, minute, second: Int
        /// 年份取两位的 BCD
        let digits: Bytes

        init(_ date: Date) {
            let parts = ChinaTime.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            (year, month, day, hour, minute, second) = (parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
            digits = [year % 100, month, day, hour, minute, second].map { UInt8(($0 / 10) << 4 | $0 % 10) }
        }
    }

    static func mentions(_ moment: Moment, in bytes: Bytes, sfi: UInt8) -> Bool {
        if sfi == 0x07, bytes.count == 16 {
            return Bytes(bytes[10..<12]).bigEndian == moment.year << 4 | moment.month
                && Bytes(bytes[12..<14]).bigEndian == moment.day << 11 | moment.hour << 6 | moment.minute && Int(bytes[14] >> 2) == moment.second
        }
        let time = moment.digits
        var rest = bytes[...]
        while let start = rest.firstIndex(of: time[0]), start + 6 <= bytes.count {
            if bytes[start..<start + 6].elementsEqual(time) { return true }
            rest = bytes[(start + 1)...]
        }
        return false
    }

    /// 按布局逐字节拆开，不漏字节；不认得的布局返回空。
    /// 1E 与 1A 的字段名依《公共交通 IC 卡技术规范 第 1 部分》征求意见稿；1E 的流水号一栏，各地拿来写行业、线路与站点。
    /// 18 的透支限额只照字段本来的名字标，写的不一定是限额：上海有的记录写交易后的余额。
    /// 07 与 19 各地自定，要知道发卡城市才拆。
    public func fields(in application: Application?, city: String? = nil) -> [RecordField] {
        guard let bytes = Bytes(hex: hex), let layout = Self.layout(sfi, bytes, application, city) else { return [] }
        var start = 0
        var result: [RecordField] = []
        for (name, length, isMoney) in layout + [("其余", bytes.count, false)] where start < bytes.count {
            let slice = Bytes(bytes[start..<min(start + length, bytes.count)])
            // 重庆的 1A 只有进站余额低字节在前：两张实卡都是这样才说得通
            let isLittleEndian = sfi == 0x07 || sfi == 0 || (sfi == 0x1A && name == "进站余额" && bytes[15] == 0x69 && bytes[16] == 0x00)
            result.append(RecordField(name: name, hex: slice.hex, money: isMoney ? (isLittleEndian ? Bytes(slice.reversed()) : slice).signed : nil))
            start += slice.count
        }
        return result
    }

    private typealias Part = (name: String, length: Int, isMoney: Bool)

    private static func layout(_ sfi: UInt8, _ bytes: Bytes, _ application: Application?, _ city: String?) -> [Part]? {
        switch (application, sfi) {
        case (nil, 0) where bytes.count == 16:
            // 日本，见 JapanRecord。余额低字节在前
            [("终端类型", 1, false), ("类型", 1, false), ("未知", 2, false), ("日期", 2, false)]
                + ([0xC7, 0xC8].contains(bytes[0]) ? [("时间", 2, false), ("未知", 2, false)] : [("进站站点", 2, false), ("出站站点", 2, false)])
                + [("余额", 2, true), ("序号", 3, false), ("地区", 1, false)]
        case (.tUnion, 0x18) where bytes.count >= 23:
            [("序号", 2, false), ("透支限额", 3, true), ("金额", 4, true), ("类型", 1, false), ("终端号", 6, false), ("时间", 7, false)]
        case (.cityUnion, 0x18), (.shenzhen, 0x18), (.wuhan, 0x18), (.tianfu, 0x18):
            bytes.count < 23 ? nil
                : [("序号", 2, false), ("透支限额", 3, true), ("未知", 1, false), ("金额", 3, true), ("类型", 1, false), ("终端号", 6, false), ("时间", 7, false)]
        case (.tUnion, 0x1E) where bytes.count >= 42 && bytes[0] == 0x06 && bytes[32] == 0x39 && bytes[33] == 0x30:
            // 在厦门刷的公交。上下行依实卡推得，见厦门的数据说明
            [("类型", 1, false), ("终端号", 8, false), ("行业", 1, false), ("线路", 2, false), ("未知", 3, false), ("上下行", 1, false), ("未知", 1, false),
             ("金额", 4, true), ("余额", 4, true), ("时间", 7, false), ("城市", 2, false), ("机构", 8, false)]
        case (.tUnion, 0x1E) where bytes.count >= 42:
            [("类型", 1, false), ("终端号", 8, false), ("行业", 1, false), ("线路与站点", 7, false), ("金额", 4, true), ("余额", 4, true),
             ("时间", 7, false), ("城市", 2, false), ("机构", 8, false)]
        case (.tUnion, 0x1A) where bytes.count >= 85 && bytes[0] == 0x27 && bytes[1] == 0x01:
            [("记录标识", 2, false), ("长度", 1, false), ("有效标识", 1, false), ("交易标识", 1, false), ("锁定标志", 1, false),
             ("流水号", 8, false), ("状态", 1, false), ("进站城市", 2, false), ("出站城市", 2, false), ("进站机构", 8, false), ("出站机构", 8, false),
             ("进站站点", 8, false), ("出站站点", 8, false), ("进站终端", 8, false), ("出站终端", 8, false), ("进站时间", 7, false), ("出站时间", 7, false),
             ("最大金额", 4, true)]
                // 名称对照 TrafArch（MPL-2.0），与福州、重庆、深圳的实卡相符。
                // 福州进站只改进站那几栏，出站那几栏与出站金额还是上一趟的
                + (bytes.count >= 99
                    ? [("进站线路", 1, false), ("出站线路", 1, false), ("进站金额", 4, true), ("进站余额", 4, true), ("出站金额", 4, true)] : [])
        case (.tUnion, 0x1A) where bytes.count >= 100 && bytes[0] == 0x27 && bytes[1] == 0x02:
            // 分段计费的公交。征求意见稿的布局不同，这里依实卡推得，与 TrafArch（MPL-2.0）写明的一致
            [("记录标识", 2, false), ("长度", 1, false), ("有效标识", 1, false), ("交易标识", 1, false), ("锁定标志", 1, false),
             ("流水号", 8, false), ("状态", 1, false),
             ("上车城市", 2, false), ("上车机构", 8, false), ("上车运营商", 2, false), ("上车线路", 2, false), ("上车站点", 1, false), ("上车车辆", 8, false), ("上车终端", 8, false), ("上车时间", 7, false),
             ("标注金额", 4, true), ("上下行", 1, false),
             ("下车城市", 2, false), ("下车机构", 8, false), ("下车运营商", 2, false), ("下车线路", 2, false), ("下车站点", 1, false), ("下车车辆", 8, false), ("下车终端", 8, false), ("下车时间", 7, false),
             ("金额", 4, true), ("乘车里程", 2, false)]
        // 发卡信息。日期之后是自定义数据
        case (.tUnion, 0x15) where bytes.count >= 28:
            [("发卡机构代码", 8, false), ("启用标识", 1, false), ("应用版本", 1, false), ("卡号", 10, false), ("启用日期", 4, false), ("有效期至", 4, false)]
        // 字段位置见 TU-Reader（MIT）
        case (.tUnion, 0x17) where bytes.count >= 11:
            [("国家代码", 4, false), ("省级代码", 2, false), ("城市代码", 2, false), ("互联互通标识", 2, false), ("卡种", 1, false)]
        // 以下各地自定，位置依实卡推得
        case (.tUnion, 0x07) where city == "2900" && bytes.count == 16:
            // 上海，金额与余额低字节在前
            [("类型", 1, false), ("线路与站点", 2, false), ("闸机", 1, false), ("金额", 2, true), ("余额", 4, true), ("时间", 6, false)]
        case (.tUnion, 0x19) where city == "3930" && bytes.count >= 58 && bytes[0] == 0x05 && bytes[1] == 0x3E:
            // 厦门地铁
            [("记录标识", 2, false), ("未知", 3, false), ("进站站点", 4, false), ("进站时间", 7, false), ("未知", 1, false), ("出站站点", 4, false), ("出站时间", 7, false),
             ("未知", 14, false), ("日期", 4, false), ("未知", 2, false), ("日期", 4, false), ("未知", 2, false), ("金额", 4, true)]
        case (.tUnion, 0x19) where city == "3930" && bytes.count >= 31 && bytes[0] == 0x02 && bytes[1] == 0x3E:
            // 厦门 BRT
            [("记录标识", 2, false), ("未知", 2, false), ("进站站点", 4, false), ("进站时间", 6, false), ("出站站点", 4, false), ("出站时间", 6, false),
             ("金额", 2, true), ("累计次数", 2, false), ("累计金额", 3, true)]
        case (.tUnion, 0x19) where city == "3930" && bytes.count >= 26 && bytes[0] == 0x01 && bytes[1] == 0x3E:
            // 厦门公交，上车刷一次，同一笔写两遍
            [("记录标识", 2, false), ("未知", 4, false), ("线路", 2, false), ("时间", 6, false), ("未知", 4, false), ("线路", 2, false), ("时间", 6, false)]
        case (.tUnion, 0x19) where city == "6900" && bytes.count >= 40 && bytes[0] == 0x01 && bytes[1] == 0x4E:
            // 重庆最近一次扣费
            [("记录标识", 2, false), ("未知", 2, false), ("时间", 7, false), ("未知", 2, false), ("扣费前余额", 4, true), ("金额", 4, true),
             ("未知", 5, false), ("终端", 6, false), ("站点", 4, false)]
        case (.tUnion, 0x19) where city == "6900" && bytes.count >= 46 && bytes[0] == 0x02 && bytes[1] == 0x4E:
            // 重庆轨道
            [("记录标识", 2, false), ("未知", 6, false), ("进站终端", 6, false), ("进站站点", 4, false), ("进站时间", 7, false),
             ("未知", 4, false), ("出站终端", 6, false), ("出站站点", 4, false), ("出站时间", 7, false)]
        case (.cityUnion, 0x19) where bytes.count >= 24 && bytes[0] == 0x02 && bytes[1] == 0x2E:
            // 宜居畅通卡
            [("记录标识", 2, false), ("未知", 2, false), ("进站站点", 2, false), ("未知", 2, false), ("进站时间", 6, false),
             ("出站站点", 2, false), ("未知", 2, false), ("出站时间", 6, false)]
        default: nil
        }
    }
}

extension Array where Element == UInt8 {
    /// 四字节的按卡内余额读，可为负；短的都是正数
    fileprivate var signed: Int { count == 4 ? CardReader.balance(self) ?? 0 : bigEndian }
}
