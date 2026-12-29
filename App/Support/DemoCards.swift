#if DEBUG
import Foundation
import TransitKit

/// 模拟器没有 NFC。用 `-DemoCards` 启动时载入虚构的卡，每次重新生成。
@MainActor
enum DemoCards {
    static func store() -> CardStore {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DemoCards", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        let store = CardStore(folder: folder)
        for snapshot in [cityCard, tUnion, chongqing] { _ = try? store.add(snapshot) }
        if ProcessInfo.processInfo.arguments.contains("-DemoMany") { for card in many { _ = try? store.add(card) } }
        return store
    }

    /// 看卡多时的列表
    private static let many = [
        ("310492003100", "6900", 230, 0), ("310492003171", "6900", 1170, 1), ("310492014015", "6900", 70, 40), ("310517007016", "1000", 1000, 0),
        ("310517007017", "1000", 0, 200), ("310517007018", "1000", 3500, 3), ("310477001284", "2900", -200, 9), ("310477002515", "2900", 1000, 30),
        ("310506080572", "3930", 366, 290), ("310487049273", "5840", 735, 60), ("310493082001", "4510", 40, 400),
    ].map { prefix, city, balance, days in
        CardSnapshot(readAt: Date(timeIntervalSinceNow: -86400 * Double(days) - 3600), wallets: [
            RawWallet(application: .tUnion, balance: balance, files: [
                "15": "0165" + city + "FFFFFFFF" + "0201" + "0" + prefix + "\(1234567 + days * 37)" + "2024010120341231" + "0000",
            ], records: (0..<(days % 7 + 1)).map { journey("06", "02", "0126", city, 200, 1000, "202611\(10 + $0)103108") }),
        ])
    }

    private static func journey(_ kind: String, _ subtype: String, _ code: String, _ city: String, _ amount: Int, _ balance: Int, _ time: String, acquirer: String = "0000") -> RawRecord {
        let field = code.padding(toLength: 14, withPad: "0", startingAt: 0)
        return RawRecord(sfi: 0x1E, hex: kind + "0000413100000001" + subtype + field + String(format: "%08X%08X", amount, balance) + time + city
            + acquirer + city + "FFFFFFFF" + String(repeating: "0", count: 12))
    }

    private static func fare(_ kind: String, _ terminal: String, _ amount: Int, _ time: String) -> RawRecord {
        RawRecord(sfi: 0x18, hex: "0001000000" + String(format: "%08X", amount) + kind + terminal + time)
    }

    private static let tUnion = CardSnapshot(readAt: Date(), wallets: [
        RawWallet(application: .tUnion, balance: 8640, files: ["15": "01650000" + "00000000" + "0102" + "03104770012345678901" + "2024010120341231" + "0000", "17": "00000156" + "2900" + "2900" + "0001" + "01" + "00",
            "1A": "2701" + "52" + "01" + "00" + "00" + "0000000000000001" + "00" + "2900" + "2900" + String(repeating: "0", count: 96) + "20261227175803" + "20261227183512" + "00000190",
        ], records: [
            journey("04", "01", "00010021", "2900", 0, 8640, "20261227183512"),
            journey("03", "01", "00010011", "2900", 0, 9040, "20261227175803"),
            fare("09", "413100000001", 400, "20261227183512"),
            journey("06", "02", "0981", "2900", 200, 9040, "20261226091544"),
            journey("04", "01", "010011", "1000", 500, 9240, "20261220204210"),
            journey("03", "01", "010001", "1000", 0, 9740, "20261220200105"),
            journey("06", "02", "007A", "1000", 100, 9740, "20261220083011"),
            journey("04", "01", "77770099", "2900", 300, 9840, "20261130083011"),
            journey("06", "02", "0898", "6900", 0, 9840, "20261129163340", acquirer: "1165"),
            journey("04", "01", "0316", "6900", 500, 9840, "20261129160332"),
            journey("03", "01", "0323", "6900", 0, 10340, "20261129154005"),
            journey("06", "02", "0560", "6900", 180, 10340, "20261129152011", acquirer: "1165"),
            journey("06", "02", "0126", "6900", 200, 10520, "20261129101741", acquirer: "1139"),
            fare("02", "413100000009", 10000, "20261128120000"),
        ]),
    ])

    private static let chongqing = CardSnapshot(readAt: Date(timeIntervalSinceNow: 60), wallets: [
        RawWallet(application: .cityUnion, balance: 0, files: [
            "15": "0001400020200101209912310000000000000000000000000000000000000000",
            "MF05": "847540000000FFFF0100400040000002123456782020010100",
        ], records: [
            "002B000000000001FE0600000000000020261226102227",
            "002A0000000000021C0940000003718420261225083434",
            "0029000000000000000940000003895720261225080200",
            "00280000000000010E0940000003895520261224184911",
            "0027000000000000000940000003907320261224181848",
            "0004000000000027100200000000000120261221120000",
            "0026000000000000000940000002211920261221104659",
        ].map { RawRecord(sfi: 0x18, hex: $0) }),
    ])

    private static let cityCard = CardSnapshot(readAt: Date(timeIntervalSinceNow: -86400), wallets: [
        RawWallet(application: .shenzhen, balance: 1760, files: ["15": String(repeating: "0", count: 32) + "C2398534" + "2024010120341231"], records: [
            fare("09", "000026101100", 300, "20261215190000"),
        ]),
        RawWallet(application: .tUnion, balance: 5000, records: []),
    ])
}
#endif
