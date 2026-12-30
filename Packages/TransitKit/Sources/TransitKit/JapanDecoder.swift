import Foundation

/// 日本交通系 IC 卡的历史记录，每条 16 字节，一趟车只记一条，出站时写。
/// 字段位置见 CoreExtendedNFC（MIT）；站名见 Data/japan-stations.csv。
/// 0 终端类型，1 处理类型，4–5 日期，6–7 进站，8–9 出站，10–11 余额（低字节在前），12–14 序号，15 高四位是两站各自的地区。
struct JapanRecord {
    static let topUps: Set<UInt8> = [0x02, 0x07, 0x14, 0x15, 0x17, 0x1F, 0x48, 0x49]
    private static let bus: UInt8 = 0x05
    /// 售票机、精算机等，只写一个车站
    private static let machines: Set<UInt8> = [0x03, 0x07, 0x08, 0x12, 0x13, 0x14, 0x15]

    let bytes: Bytes

    init?(_ bytes: Bytes) {
        guard bytes.count == 16 else { return nil }
        self.bytes = bytes
    }

    private var process: UInt8 { bytes[1] & 0x7F }
    var isTopUp: Bool { Self.topUps.contains(process) }
    /// 新发卡，余额就是存进去的
    var isIssue: Bool { process == 0x07 }
    /// 购物，车站的位置写的是时间
    var isPurchase: Bool { [0xC7, 0xC8].contains(bytes[0]) || [0x46, 0x4A, 0x4B].contains(process) }
    var hasTime: Bool { [0xC7, 0xC8].contains(bytes[0]) }
    private var isBus: Bool { bytes[0] == Self.bus || [0x0D, 0x0F, 0x23].contains(process) }
    private var isRide: Bool { !isTopUp && !isPurchase && !isBus && !Self.machines.contains(bytes[0]) }
    private var sequence: Int { Bytes(bytes[12..<15]).bigEndian }

    /// 紧接在 `older` 之后，中间没有漏掉的。坐一趟车进出各占一个序号，别的只占一个
    func follows(_ older: JapanRecord) -> Bool {
        let step = sequence - older.sequence
        return step == 1 || (step == 2 && isRide)
    }

    func place(in database: StationDatabase) -> (origin: Stop?, stop: Stop, operatorName: String?, isKnown: Bool) {
        let kind = isTopUp ? "充值" : isPurchase ? "购物" : isBus ? "公交" : isRide ? "铁路" : "消费"
        let blank = Stop(kind: kind, line: "", station: "")
        if isPurchase { return (nil, blank, nil, true) }
        if isBus {
            let name = database.japanBus(Bytes(bytes[6..<8]).hex)
            return (nil, Stop(kind: kind, line: name ?? "", station: ""), name, name != nil)
        }
        func station(_ offset: Int, region: Int) -> StationDatabase.JapanStation? {
            guard bytes[offset] != 0 || bytes[offset + 1] != 0 else { return nil }
            return database.japanStation(String(format: "%02X%02X%02X", bytes[15] >> region & 3, bytes[offset], bytes[offset + 1]))
        }
        func stop(_ found: StationDatabase.JapanStation?) -> Stop {
            found.map { Stop(kind: isRide ? $0.kind : kind, line: $0.line, station: $0.station) } ?? blank
        }
        let from = station(6, region: 6)
        guard isRide else { return (nil, stop(from), from?.operatorName, from != nil) }
        let to = station(8, region: 4)
        return (stop(from), stop(to), to?.operatorName ?? from?.operatorName, from != nil && to != nil)
    }
}

extension CardDecoder {
    /// 车费不写在卡里，由相邻两条的余额相减；中间漏了记录或更早的已被覆盖，就不知道。
    static func japanEvents(_ entries: [FeliCaWallet.Entry], _ database: StationDatabase) -> [Event] {
        let records = entries.map { $0.raw.flatMap(Bytes.init(hex:)).flatMap(JapanRecord.init) }
        return entries.indices.compactMap { index in
            let (entry, record) = (entries[index], records[index])
            guard let date = entry.date else { return nil }
            let place = record?.place(in: database)
            // 界面都按中国时间显示，挪一小时，显示的就是当地的日期与钟点
            var event = Event(date: date + 3600, amount: 0, balance: entry.balance, isTopUp: entry.isTopUp, direction: nil,
                              stop: place?.stop ?? Stop(kind: entry.isTopUp ? "充值" : "消费", line: "", station: ""), isKnown: place?.isKnown ?? true,
                              terminal: "", raw: entry.raw.map { [RawRecord(sfi: 0, hex: $0)] } ?? [])
            (event.origin, event.operatorName) = (place?.origin, place?.operatorName)
            event.hasTime = record?.hasTime ?? false
            event.isAmountKnown = false
            let older = index + 1 < entries.count ? records[index + 1] : nil
            if let record, let balance = entry.balance {
                let before = record.isIssue ? 0 : older.flatMap { record.follows($0) ? entries[index + 1].balance : nil }
                if let before {
                    event.amount = abs(balance - before)
                    event.isAmountKnown = true
                    // 退货等
                    if balance > before { event.isTopUp = true }
                }
            }
            return event
        }
    }
}
