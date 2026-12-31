import Foundation

/// 芯片与卡片是谁做的，写在 ATS 的历史字节里：4D54 开头的，第 3–4 字节是芯片，第 7–8 字节是卡片。
/// 布局与备案号的名称取自 TrafArch（MPL-2.0），见 Data/manufacturers.csv。
public enum ChipInfo {
    /// 存在钱包的文件里
    static let key = "ATS"

    public static func fields(files: [String: String]) -> [RecordField] {
        guard let bytes = files[key].flatMap(Bytes.init(hex:)), bytes.starts(with: [0x4D, 0x54]),
              let chip = bytes.slice(2..<4), let card = bytes.slice(6..<8) else { return [] }
        return [("芯片提供机构", chip), ("IC 卡提供机构", card)].map { name, code in RecordField(name: name, hex: code.hex) }
    }
}
