import Foundation

/// 交通联合卡的另一个应用：电子现金。有的卡没有。
public enum ElectronicCash: Hashable, Sendable {
    /// 余额单位为分，读不出时为空
    case present(balance: Int?)
    case disabled, absent, unreadable

    static let aid = "A000000632010106"
    /// 存在钱包的文件里。不能以十六进制数开头，否则会当成 SFI。
    static let key = "PBOC", balanceKey = "PBOC9F79"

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
            let balance = try await channel.transmit(.electronicCashBalance)
            if balance.isSuccess { wallets[index].files[ElectronicCash.balanceKey] = balance.data.hex }
        } catch {
            if wallets[index].files[ElectronicCash.key] == nil { wallets[index].files[ElectronicCash.key + "!"] = "中断" }
        }
    }
}
