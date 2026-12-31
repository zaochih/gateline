import Foundation

/// 交通联合的电子钱包：卡里存的数包含透支限额，减去才是能看的余额。
/// 查询余额指令的参数见《公共交通 IC 卡技术规范 第 1 部分》征求意见稿 A.3.11
public enum Purse {
    /// 存在钱包的文件里。不能以十六进制数开头，否则会当成 SFI。
    static let balanceKey = "EP0", overdraftKey = "EP1"

    /// 以前读的没有存，为空
    public static func fields(files: [String: String]) -> [RecordField] {
        [("余额", balanceKey), ("透支限额", overdraftKey)].compactMap { name, key in
            guard let hex = files[key], let data = Bytes(hex: hex), let value = CardReader.balance(data) else { return nil }
            var field = RecordField(name: name, hex: hex)
            field.money = value
            return field
        }
    }
}

/// 交通联合卡的另一个应用：电子现金。有的卡没有。
public enum ElectronicCash: Hashable, Sendable {
    /// 余额单位为分，读不出时为空
    case present(balance: Int?)
    case disabled, absent, unreadable

    static let aid = "A000000632010106"
    /// 存在钱包的文件里。不能以十六进制数开头，否则会当成 SFI。
    static let key = "PBOC", balanceKey = "PBOC9F79", numberKey = "PBOC5A"

    /// 没检测过的旧快照为空
    public init?(files: [String: String]) {
        if files[Self.key] != nil {
            self = .present(balance: files[Self.balanceKey].flatMap(Bytes.init(hex:)).flatMap(Self.balance))
            return
        }
        switch files[Self.key + "!"] {
        case nil: return nil
        case "6A82": self = .absent
        case "6283": self = .disabled
        default: self = .unreadable
        }
    }

    /// 余额以外能自由读取的几项，标签见《公共交通 IC 卡技术规范 第 1 部分》征求意见稿
    static let details: [(tag: UInt16, name: String)] = [
        (0x9F77, "余额上限"), (0x9F78, "单笔限额"), (0x9F6D, "重置阈值"), (0x9F36, "交易计数器"), (0x9F13, "上次联机计数器"), (0xDF61, "增值功能指示器"),
    ]

    /// 读到了的各项。金额是 BCD，单位为分；计数器给出十进制。DF61 能全部解释时由 `features` 逐项列出，不再给代码
    public static func fields(files: [String: String]) -> [RecordField] {
        details.compactMap { tag, name in
            let head = [UInt8(tag >> 8), UInt8(tag & 0xFF)]
            guard let data = files[key + String(format: "%04X", tag)].flatMap(Bytes.init(hex:)), data.count > 3, data.starts(with: head),
                  let value = data.slice(3..<3 + Int(data[2])), !value.isEmpty else { return nil }
            if tag == 0xDF61, value.count == 1, [1, 2].contains(value[0] & 0x3F) { return nil }
            var field = RecordField(name: name, hex: value.hex)
            switch tag {
            case 0x9F77, 0x9F78, 0x9F6D: field.money = value.isBCD ? Int(value.hex) : nil
            case 0x9F36, 0x9F13: field.count = value.bigEndian
            default: break
            }
            return field
        }
    }

    /// 电子现金应用里的卡号，末尾用 F 补齐
    public static func number(files: [String: String]) -> String? {
        files[numberKey].map { String($0.prefix { $0.isNumber }) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 增值功能指示器 DF61 的原文，如 82
    static func featureCode(files: [String: String]) -> String? {
        guard let data = files[key + "DF61"].flatMap(Bytes.init(hex:)), data.count == 4, data.starts(with: [0xDF, 0x61, 1]) else { return nil }
        return Bytes(data[3...]).hex
    }

    /// DF61 各位的含义。低位见《公共交通 IC 卡技术规范 第 1 部分》征求意见稿的「分段扣费应用标识」：
    /// 1 只支持分段扣费，2 同时支持预授权，别的值没有定义，不解释。
    /// 最高两位草案里没有，依另一读卡 App 对 82 的解释，第 7 位另有博客佐证。
    public static func features(files: [String: String]) -> [(name: String, isSupported: Bool)] {
        guard let code = featureCode(files: files).flatMap({ UInt8($0, radix: 16) }) else { return [] }
        return [("扩展记录 R-MAC", code & 0x80 != 0), ("联机 ODA", code & 0x40 != 0)]
            + ([1, 2].contains(code & 0x3F) ? [("分段扣费", true), ("脱机预授权", code & 0x3F == 2)] : [])
    }

    /// 从记录里找卡号：模板 70 下的 5A
    static func number(in record: Bytes) -> String? {
        var rest = record[...]
        while let first = rest.first {
            // 标签低五位全是 1 时占两字节，长度首字节 81 表示后一字节才是长度
            let tag = first & 0x1F == 0x1F ? 2 : 1
            guard rest.count > tag else { return nil }
            let isLong = rest[rest.startIndex + tag] == 0x81
            let head = tag + (isLong ? 2 : 1)
            guard rest.count >= head else { return nil }
            let length = Int(rest[rest.startIndex + head - 1])
            guard length < 0x80 || isLong, rest.count >= head + length || first == 0x70 else { return nil }
            if first == 0x5A { return Bytes(rest.dropFirst(head).prefix(length)).hex }
            rest = rest.dropFirst(first == 0x70 ? head : head + length)
        }
        return nil
    }

    /// 9F79 06 后接 12 位 BCD
    private static func balance(_ data: Bytes) -> Int? {
        guard data.count >= 9, data[0] == 0x9F, data[1] == 0x79, data[2] == 6 else { return nil }
        return Int(Bytes(data[3..<9]).hex)
    }
}

extension CardReader {
    /// 放在最后：别的都已到手，卡或系统不让选时断开也不要紧。
    func detectElectronicCash(_ wallets: inout [RawWallet]) async {
        guard let index = wallets.firstIndex(where: { $0.application == .tUnion }) ?? wallets.indices.first else { return }
        do {
            let selection = try await channel.transmit(.select(ElectronicCash.aid))
            guard selection.isSuccess else {
                wallets[index].files[ElectronicCash.key + "!"] = String(format: "%04X", selection.status)
                return
            }
            wallets[index].files[ElectronicCash.key] = selection.data.isEmpty ? "9000" : selection.data.hex
            for tag in [0x9F79] + ElectronicCash.details.map(\.tag) {
                let value = try await channel.transmit(.electronicCash(tag))
                if value.isSuccess, !value.data.isEmpty { wallets[index].files[ElectronicCash.key + String(format: "%04X", tag)] = value.data.hex }
            }
            // 卡号在记录里。有的卡不发起交易就不让读，读不到也不要紧
            search: for sfi in UInt8(1)...3 {
                for number in UInt8(1)...3 {
                    let record = try await channel.transmit(.readRecord(number, sfi: sfi, length: 0))
                    guard record.isSuccess else { break }
                    guard let found = ElectronicCash.number(in: record.data) else { continue }
                    wallets[index].files[ElectronicCash.numberKey] = found
                    break search
                }
            }
        } catch {
            if wallets[index].files[ElectronicCash.key] == nil { wallets[index].files[ElectronicCash.key + "!"] = "中断" }
        }
    }
}
