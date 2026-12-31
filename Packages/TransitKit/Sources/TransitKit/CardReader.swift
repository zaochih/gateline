import Foundation

/// 与卡交换一条 APDU。61xx / 6Cxx 由 ChainingChannel 处理。
public protocol CardChannel: Sendable {
    func transmit(_ command: CardCommand) async throws -> CardResponse
}

/// 处理 ISO 7816-4 的两种续传状态：6Cxx 换正确的长度重发，61xx 接着取余下的数据。
public struct ChainingChannel: CardChannel {
    let base: any CardChannel
    public init(_ base: any CardChannel) { self.base = base }

    public func transmit(_ command: CardCommand) async throws -> CardResponse {
        var response = try await base.transmit(command)
        if response.status >> 8 == 0x6C {
            var command = command
            command.le = UInt8(response.status & 0xFF)
            response = try await base.transmit(command)
        }
        var data = response.data
        var frames = 0
        while response.status >> 8 == 0x61 || (frames > 0 && response.status >> 8 == 0x6C), frames < 256 {
            frames += 1
            response = try await base.transmit(CardCommand(cla: 0x00, ins: 0xC0, p1: 0, p2: 0, data: [], le: UInt8(response.status & 0xFF)))
            data += response.data
        }
        return CardResponse(data: data, status: response.status)
    }
}

public struct CardCommand: Hashable, Sendable {
    public var cla: UInt8
    public var ins: UInt8
    public var p1: UInt8
    public var p2: UInt8
    public var data: Bytes
    /// 0 表示 256
    public var le: UInt8

    static func select(_ aid: String) -> Self {
        .init(cla: 0x00, ins: 0xA4, p1: 0x04, p2: 0x00, data: Bytes(hex: aid) ?? [], le: 0)
    }
    /// 主文件 3F00
    static let selectMaster = CardCommand(cla: 0x00, ins: 0xA4, p1: 0x00, p2: 0x00, data: [0x3F, 0x00], le: 0)
    /// 取电子现金的一项数据，如余额 9F79
    static func electronicCash(_ tag: UInt16) -> Self {
        .init(cla: 0x80, ins: 0xCA, p1: UInt8(tag >> 8), p2: UInt8(tag & 0xFF), data: [], le: 0)
    }
    static func readBinary(sfi: UInt8) -> Self {
        .init(cla: 0x00, ins: 0xB0, p1: 0x80 | sfi, p2: 0x00, data: [], le: 0)
    }
    static func readRecord(_ number: UInt8, sfi: UInt8, length: UInt8) -> Self {
        .init(cla: 0x00, ins: 0xB2, p1: number, p2: sfi << 3 | 0x04, data: [], le: length)
    }
    /// 从第一条起全部读出来
    static func readRecords(sfi: UInt8) -> Self {
        .init(cla: 0x00, ins: 0xB2, p1: 1, p2: sfi << 3 | 0x05, data: [], le: 0)
    }
    static func balance(register: UInt8) -> Self {
        .init(cla: 0x80, ins: 0x5C, p1: register, p2: 0x02, data: [], le: 4)
    }
}

public struct CardResponse: Hashable, Sendable {
    public var data: Bytes
    public var status: UInt16

    public init(data: Bytes, status: UInt16) {
        self.data = data
        self.status = status
    }

    var isSuccess: Bool { status == 0x9000 }
}

public enum CardReadError: Error, Equatable {
    case unsupportedCard
}

/// 只读：SELECT、READ BINARY、READ RECORD、查余额，不发任何写卡或认证指令。
public struct CardReader: Sendable {
    let channel: any CardChannel
    public init(channel: any CardChannel) { self.channel = channel }

    /// 一张卡可能有多个钱包，逐个探测。
    /// readsEverything 供调试：把能自由读取的文件全部存下，中途断开算失败。
    /// `historicalBytes` 是 ATS 里的历史字节，写着芯片与制卡的机构。
    public func read(uid: String? = nil, historicalBytes: String? = nil, now: Date = Date(), readsEverything: Bool = false) async throws -> CardSnapshot {
        var wallets: [RawWallet] = []
        // 岭南通要最先选：有的卡（如羊城通的双应用卡）选过交通联合后，再选它就是 6A82
        for application in [Application.lingnan] + Application.allCases.filter({ $0 != .lingnan }) {
            if let wallet = try await read(application, now: now) { wallets.append(wallet) }
        }
        // 显示的次序照旧，交通联合在前
        wallets.sort { Application.allCases.firstIndex(of: $0.application)! < Application.allCases.firstIndex(of: $1.application)! }
        guard !wallets.isEmpty else { throw CardReadError.unsupportedCard }
        if let historicalBytes, !historicalBytes.isEmpty {
            for index in wallets.indices { wallets[index].files[ChipInfo.key] = historicalBytes }
        }
        if readsEverything {
            for index in wallets.indices { try await probe(&wallets[index], isThorough: true) }
            await detectElectronicCash(&wallets)
            return CardSnapshot(readAt: now, wallets: wallets, uid: uid)
        }
        // 放在最后：余额与记录已到手，这里失败也不影响读卡
        for index in wallets.indices where [.cityUnion, .wuhan].contains(wallets[index].application) && CardInfo(wallets[index]).number == nil {
            try? await probe(&wallets[index], isThorough: false)
        }
        for index in wallets.indices where wallets[index].application == .tUnion { try? await readLocalRides(&wallets[index]) }
        await detectElectronicCash(&wallets)
        return CardSnapshot(readAt: now, wallets: wallets, uid: uid)
    }

    /// 本地卡常把最近的行程记在自己的文件里：各地的 19，上海的 07。
    private func readLocalRides(_ wallet: inout RawWallet) async throws {
        guard try await channel.transmit(.select(wallet.application.aid)).isSuccess else { return }
        for sfi in [UInt8(0x19)] + (CardInfo(wallet).city == "2900" ? [0x07] : []) {
            for number in UInt8(1)...16 {
                let response = try await channel.transmit(.readRecord(number, sfi: sfi, length: 0))
                guard response.isSuccess else { break }
                // 前两字节是编号与长度，空记录也有
                guard !Bytes(response.data.dropFirst(2)).isBlank else { continue }
                wallet.files[RawWallet.key(sfi) + (number == 1 ? "R" : "R\(number)")] = response.data.hex
            }
        }
    }

    /// 把应用与主文件下能自由读取的文件都存下来。平时只在卡号不在通常位置时用。
    /// 键：FCI、SFI；主文件的加前缀 MF；记录结构的加后缀 R、R2、R3…；不让读的加后缀 !，存状态码。
    private func probe(_ wallet: inout RawWallet, isThorough: Bool) async throws {
        let selection = try await channel.transmit(.select(wallet.application.aid))
        guard selection.isSuccess else { return }
        if !selection.data.isEmpty { wallet.files["FCI"] = selection.data.hex }
        try await probeFiles(&wallet, prefix: "", isThorough: isThorough)
        // 有的卡不让选主文件，会直接断开
        do {
            let master = try await channel.transmit(.selectMaster)
            wallet.files["MF"] = master.isSuccess && !master.data.isEmpty ? master.data.hex : String(format: "%04X", master.status)
            if master.isSuccess { try await probeFiles(&wallet, prefix: "MF", isThorough: isThorough) }
        } catch {
            wallet.files["MF!"] = "中断"
        }
    }

    private func probeFiles(_ wallet: inout RawWallet, prefix: String, isThorough: Bool) async throws {
        for sfi in UInt8(1)...30 {
            let key = prefix + RawWallet.key(sfi)
            guard wallet.files[key] == nil else { continue }
            let response = try await channel.transmit(.readBinary(sfi: sfi))
            if response.isSuccess {
                if !response.data.isEmpty { wallet.files[key] = response.data.hex }
            } else if response.status == 0x6981 || (isThorough && response.status != 0x6A82) { // 不是二进制文件
                // 交易记录已经存过
                if prefix.isEmpty, wallet.records.contains(where: { $0.sfi == sfi }) { continue }
                for number in UInt8(1)...20 {
                    let record = try await channel.transmit(.readRecord(number, sfi: sfi, length: 0))
                    guard record.isSuccess else {
                        if number == 1 { wallet.files[key + "!"] = String(format: "%04X", response.status == 0x6981 ? record.status : response.status) }
                        break
                    }
                    if !record.data.isBlank { wallet.files[key + (number == 1 ? "R" : "R\(number)")] = record.data.hex }
                }
            } else if response.status != 0x6A82 { // 文件存在但读不了
                wallet.files[key + "!"] = String(format: "%04X", response.status)
            }
        }
    }

    private func read(_ application: Application, now: Date) async throws -> RawWallet? {
        var files: [String: String] = [:]
        if application == .lingnan, try await channel.transmit(.select(Application.lingnanInfoAID)).isSuccess {
            files[RawWallet.key(0x15)] = try await binary(0x15)
            files["08R"] = try await record(1, sfi: 0x08)
        }
        guard try await channel.transmit(.select(application.aid)).isSuccess else { return nil }
        // 当月累计有的卡只在钱包应用下读得到
        if application == .lingnan, files["08R"] == nil { files["08R"] = try await record(1, sfi: 0x08) }

        let balance = try await balance(application, &files)
        if application != .lingnan { files[RawWallet.key(application.infoSFI)] = try await binary(application.infoSFI) }
        // 发卡地、卡种与互联互通
        if application == .tUnion { files[RawWallet.key(0x17)] = try await binary(0x17) }
        if application == .wuhan { files[RawWallet.key(0x0A)] = try await binary(0x0A) }

        var records: [RawRecord] = []
        for sfi in application.recordSFIs { records += try await self.records(sfi) }
        guard balance != nil || !records.isEmpty else { return nil }
        if application == .lingnan { records = LingnanYears.assign(to: records, now: now) }
        var wallet = RawWallet(application: application, balance: balance, files: files, records: records)
        // 余额与记录已到手，读不到也不影响
        if application == .tUnion {
            let rides = (try? await latestRides()) ?? [:]
            wallet.files["1AR"] = rides[1]
            // 最近一次分段计费的公交。没坐过的只有开头 6 个字节
            if let bus = rides[2], let bytes = Bytes(hex: bus), !Bytes(bytes.dropFirst(6)).isBlank { wallet.files["1AR2"] = bus }
        }
        for (key, sfi, number) in MonthlyStatistic.files(wallet) { wallet.files[key] = try? await record(number, sfi: sfi) }
        return wallet
    }

    /// 1A 的第 1、2 条，去掉外面的模板。有的卡不让逐条读，改为整份读出来再按记录头拆，读法对照 TrafArch（MPL-2.0）
    private func latestRides() async throws -> [UInt8: String] {
        var rides: [UInt8: String] = [:]
        var isReadable = false
        for number in UInt8(1)...2 {
            // 一条中断，不丢已经读到的
            guard let response = try? await channel.transmit(.readRecord(number, sfi: 0x1A, length: 0)) else { return rides }
            if response.status == 0x6A82 { return rides } // 没有这个文件
            guard response.isSuccess else { continue }
            isReadable = true
            let data = response.data.withoutTemplate
            if !data.isBlank { rides[number] = data.hex }
        }
        guard !isReadable else { return rides }
        let whole = try await channel.transmit(.readRecords(sfi: 0x1A))
        guard whole.isSuccess else { return rides }
        for record in Self.splitRides(whole.data) where (1...2).contains(record[1]) && rides[record[1]] == nil { rides[record[1]] = record.hex }
        return rides
    }

    /// 每条开头是 27、记录号、其后的长度，外面可能各套一层模板。最后一条不全就舍去，认不得的到此为止
    static func splitRides(_ data: Bytes) -> [Bytes] {
        var rest = data
        var result: [Bytes] = []
        while !rest.isEmpty {
            if rest[0] == 0x70 {
                guard let (header, length) = rest.template else { break }
                let inner = Bytes(rest.dropFirst(header).prefix(length))
                result += splitRides(inner)
                rest = Bytes(rest.dropFirst(header + length))
            } else {
                guard rest[0] == 0x27, rest.count >= 3, let record = rest.slice(0..<3 + Int(rest[2])) else { break }
                result.append(record)
                rest = Bytes(rest.dropFirst(record.count))
            }
        }
        return result
    }

    private func record(_ number: UInt8, sfi: UInt8) async throws -> String? {
        let response = try await channel.transmit(.readRecord(number, sfi: sfi, length: 0))
        return response.isSuccess && !response.data.isBlank ? response.data.hex : nil
    }

    private func binary(_ sfi: UInt8) async throws -> String? {
        let response = try await channel.transmit(.readBinary(sfi: sfi))
        return response.isSuccess && !response.data.isEmpty ? response.data.hex : nil
    }

    private func balance(_ application: Application, _ files: inout [String: String]) async throws -> Int? {
        let response = try await channel.transmit(.balance(register: 0))
        guard response.isSuccess, let primary = Self.balance(response.data) else { return nil }
        guard application == .tUnion else { return primary }
        files[Purse.balanceKey] = response.data.hex
        // 交通联合的电子钱包含透支限额，显示余额为两者之差。
        let overdraft = try await channel.transmit(.balance(register: 1))
        if overdraft.isSuccess { files[Purse.overdraftKey] = overdraft.data.hex }
        return primary - (overdraft.isSuccess ? Self.balance(overdraft.data) ?? 0 : 0)
    }

    /// 最高位是标志位，其余 31 位为有符号数。
    static func balance(_ data: Bytes) -> Int? {
        guard data.count >= 4, !data.prefix(4).allSatisfy({ $0 == 0xFF }) else { return nil }
        let value = Bytes(data.prefix(4)).bigEndian & 0x7FFF_FFFF
        return value & 0x4000_0000 == 0 ? value : value - 0x8000_0000
    }

    private func records(_ sfi: UInt8) async throws -> [RawRecord] {
        var records: [RawRecord] = []
        for number in UInt8(1)...30 {
            let response = try await channel.transmit(.readRecord(number, sfi: sfi, length: sfi == 0x1E ? 0 : 0x17))
            guard response.isSuccess else { break }
            if response.data.isBlank { continue }
            records.append(RawRecord(sfi: sfi, hex: response.data.hex))
        }
        return records
    }
}

/// 岭南通记录只有月日。记录从新到旧排列，月日反而变大说明跨了一年。
enum LingnanYears {
    static func assign(to records: [RawRecord], now: Date) -> [RawRecord] {
        let today = ChinaTime.calendar.dateComponents([.year, .month, .day], from: now)
        var year = today.year!
        var newer = today.month! * 100 + today.day!
        return records.map { record in
            guard let bytes = Bytes(hex: record.hex), let raw = bytes.slice(18..<20), raw.isBCD, let day = Int(raw.hex),
                  (101...1231).contains(day) else { return record }
            if day > newer { year -= 1 }
            newer = day
            var dated = record
            dated.year = year
            return dated
        }
    }
}
