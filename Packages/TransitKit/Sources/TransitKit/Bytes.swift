import Foundation

public typealias Bytes = [UInt8]

extension Array where Element == UInt8 {
    public init?(hex: String) {
        guard hex.utf8.count.isMultiple(of: 2) else { return nil }
        var bytes = Bytes()
        bytes.reserveCapacity(hex.utf8.count / 2)
        var high: UInt8?
        for character in hex.utf8 {
            let nibble: UInt8
            switch character {
            case 0x30...0x39: nibble = character - 0x30
            case 0x41...0x46: nibble = character - 0x41 + 10
            case 0x61...0x66: nibble = character - 0x61 + 10
            default: return nil
            }
            if let first = high {
                bytes.append(first << 4 | nibble)
                high = nil
            } else {
                high = nibble
            }
        }
        self = bytes
    }

    /// 解析一张卡要转几千次，不用 `String(format:)`，它慢几十倍
    public var hex: String {
        String(unsafeUninitializedCapacity: count * 2) { buffer in
            func digit(_ nibble: UInt8) -> UInt8 { nibble < 10 ? 0x30 + nibble : 0x41 + nibble - 10 }
            var index = 0
            for byte in self {
                buffer[index] = digit(byte >> 4)
                buffer[index + 1] = digit(byte & 15)
                index += 2
            }
            return index
        }
    }

    /// 越界返回 nil。
    func slice(_ range: Range<Int>) -> Bytes? {
        range.lowerBound >= 0 && range.upperBound <= count ? Bytes(self[range]) : nil
    }

    /// 开头的记录模板 70：模板头几个字节，里面多长
    var template: (header: Int, length: Int)? {
        guard count >= 2, self[0] == 0x70 else { return nil }
        switch self[1] {
        case 0..<0x80: return (2, Int(self[1]))
        case 0x81 where count >= 3: return (3, Int(self[2]))
        case 0x82 where count >= 4: return (4, Int(self[2]) << 8 | Int(self[3]))
        default: return nil
        }
    }

    /// 去掉外面的模板。长度对不上的不是模板，照原样
    var withoutTemplate: Bytes {
        guard let (header, length) = template, length > 0, header + length == count else { return self }
        return Bytes(dropFirst(header)).withoutTemplate
    }

    var bigEndian: Int { reduce(0) { $0 << 8 | Int($1) } }
    var isBlank: Bool { allSatisfy { $0 == 0 } || allSatisfy { $0 == 0xFF } }
    var isBCD: Bool { allSatisfy { $0 >> 4 < 10 && $0 & 15 < 10 } }
}

/// 卡内时间一律是北京时间。
public enum ChinaTime {
    public static let zone = TimeZone(identifier: "Asia/Shanghai")!
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }()

    /// `yyyyMMdd` 或 `yyyyMMddHHmmss`；不存在的日期返回 nil。
    static func date(_ digits: String) -> Date? {
        let values = Array(digits.utf8)
        guard values.count == 8 || values.count == 14, values.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        func number(_ range: Range<Int>) -> Int { values[range].reduce(0) { $0 * 10 + Int($1 - 0x30) } }
        var parts = DateComponents()
        parts.year = number(0..<4)
        parts.month = number(4..<6)
        parts.day = number(6..<8)
        if values.count == 14 {
            parts.hour = number(8..<10)
            parts.minute = number(10..<12)
            parts.second = number(12..<14)
        }
        guard let year = parts.year, (1900...2200).contains(year), parts.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: parts)
    }

    static func date(_ bytes: Bytes?) -> Date? {
        guard let bytes, bytes.isBCD else { return nil }
        return date(bytes.hex)
    }
}
