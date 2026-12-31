import Foundation
import Testing
@testable import TransitKit

/// 假读卡器：只认一种 FeliCa 的写法，卡里有余额与一条记录
private final class FakeReader: ReaderConnection, @unchecked Sendable {
    let route: ReaderFeliCaChannel.Route
    let idm = Bytes(hex: "0101060100000001")!
    let blocks: [Bytes: Bytes] = [
        [0x8B, 0x00]: Bytes(hex: "0000000000000000000000DC05000000")!,
        [0x0F, 0x09]: Bytes(hex: "160100023599E30AE408DC0500000000")!,
    ]
    var selected: Bytes?
    var isTransparent = false

    init(_ route: ReaderFeliCaChannel.Route) { self.route = route }

    func transmit(_ request: Bytes) async throws -> Bytes {
        let (refused, done): (Bytes, Bytes) = ([0x6A, 0x81], [0x90, 0x00])
        if request == [0xFF, 0xCA, 0, 0, 0] { return idm + done }
        switch route {
        case .storage:
            if request.starts(with: [0xFF, 0xA4, 0x00, 0x01, 0x02]) {
                selected = Bytes(request[5...])
                return blocks[selected!] == nil ? refused : done
            }
            guard request.starts(with: [0xFF, 0xB0, 0x00]), let block = selected.flatMap({ blocks[$0] }), request[3] == 0 else { return refused }
            return block + done
        case .direct:
            guard request.starts(with: [0xFF, 0, 0, 0]), let answer = felica(Bytes(request[5...])) else { return refused }
            return answer + done
        case .pn53x:
            guard request.starts(with: [0xFF, 0, 0, 0]), request[5...].starts(with: [0xD4, 0x40, 0x01]), let answer = felica(Bytes(request[8...])) else { return refused }
            return [0xD5, 0x41, 0x00] + answer + done
        case .sony:
            guard request.starts(with: [0xFF, 0xFE, 0, 0]), let answer = felica(Bytes(request[5...])) else { return refused }
            return answer + done
        case .transparent:
            if request == [0xFF, 0xC2, 0, 0, 2, 0x81, 0] { isTransparent = true }
            if request == [0xFF, 0xC2, 0, 0, 2, 0x82, 0] { isTransparent = false }
            guard isTransparent, request.starts(with: [0xFF, 0xC2]) else { return refused }
            guard request[3] == 1 else { return [0xC0, 0x03, 0, 0x90, 0] + done }
            guard let answer = felica(Bytes(request[14..<request.count - 1])) else { return [0xC0, 0x03, 0x01, 0x64, 0x01] + done }
            return [0xC0, 0x03, 0, 0x90, 0, 0x92, 0x01, 0, 0x96, 0x02, 0, 0, 0x97, UInt8(answer.count)] + answer + done
        }
    }

    private func felica(_ frame: Bytes) -> Bytes? {
        guard frame.count > 12, Int(frame[0]) == frame.count, frame[2..<10].elementsEqual(idm) else { return nil }
        let body: Bytes
        switch frame[1] {
        case 0x02:
            body = [frame[10]] + (0..<Int(frame[10])).flatMap { blocks[Bytes(frame[11 + $0 * 2..<13 + $0 * 2])] == nil ? [0xFF, 0xFF] as Bytes : [0, 0] }
        case 0x06:
            let block = blocks[Bytes(frame[11..<13])].flatMap { frame[15] == 0 ? $0 : nil }
            body = block.map { [0, 0, 1] + $0 } ?? [0xFF, 0xA6]
        default: return nil
        }
        return [UInt8(body.count + 10), frame[1] + 1] + idm + body
    }
}

@Suite struct 外接读卡器 {
    private let felica = Bytes(hex: "3B8F8001804F0CA000000306110" + "03B0000000042")!

    @Test(arguments: ReaderFeliCaChannel.Route.allCases) fileprivate func 各种写法都读得到(_ route: ReaderFeliCaChannel.Route) async throws {
        let reader = FakeReader(route)
        let wallet = try #require(try await ExternalReader.read(reader, atr: felica).feliCa)
        #expect(wallet.balance == 1500 && wallet.currency == "JPY" && wallet.entries.count == 1)
        #expect(!reader.isTransparent)
    }

    @Test func 认卡() {
        #expect(ExternalReader.isFeliCa(felica))
        #expect(ExternalReader.isFeliCa(Bytes(hex: "3B8F8001804F0CA00000030603F011000000008A")!)) // ACR122U 手册
        #expect(!ExternalReader.isFeliCa(Bytes(hex: "3B8F8001804F0CA000000306030001000000006A")!)) // MIFARE Classic
        #expect(ExternalReader.historicalBytes(Bytes(hex: "3B888001" + "4D5400050030869300")!)?.hex == "4D54000500308693")
        // 接触式的卡不碰
        #expect(!ExternalReader.isContactless(Bytes(hex: "3B6500002063CB6600")!))
    }

    @Test func 交通联合() async throws {
        struct Reader: ReaderConnection {
            func transmit(_ request: Bytes) async throws -> Bytes {
                #expect([0xA4, 0xB0, 0xB2, 0x5C, 0xCA].contains(request[1])) // 只读指令
                switch (request[0], request[1]) {
                case (0xFF, 0xCA): return [0x01, 0x02, 0x03, 0x04, 0x90, 0x00]
                case (_, 0xA4): return request.count > 6 && Bytes(request[5..<request.count - 1]).hex.uppercased() == Application.tUnion.aid ? [0x90, 0x00] : [0x6A, 0x82]
                case (_, 0x5C): return [0, 0, 0x13, 0x88, 0x90, 0x00]
                case (_, 0xB0): return Bytes(hex: "0000000000000000010203104730012345678901202401012034123100" + "00" + "9000")!
                default: return [0x6A, 0x83]
                }
            }
        }
        let snapshot = try await ExternalReader.read(Reader(), atr: Bytes(hex: "3B888001" + "4D5400050030869300")!)
        #expect(snapshot.wallets.map(\.application) == [.tUnion])
        #expect(snapshot.uid == "01020304")
        let fields = ChipInfo.fields(files: snapshot.wallets[0].files)
        #expect(fields.map(\.hex) == ["0005", "8693"])
        #expect(fields.compactMap(StationDatabase.shared.manufacturerName).count == 2)
    }

    @Test func 发卡机构与省份() {
        let database = StationDatabase.shared
        #expect(database.issuerName("02205810FFFFFFFF") == "羊城通")
        #expect(database.issuerName("01011000FFFFFFFF") == "北京互通卡")
        #expect(database.issuerName("00000000") == nil)
        #expect(database.provinceName("5800")?.simplified == "广东")
        #expect(database.provinceName("2900")?.traditional == "上海")
    }

    @Test func 电子现金的各项() {
        let files = ["PBOC": "9000", "PBOC9F77": "9F7706000000100000", "PBOC9F36": "9F36020012", "PBOC9F13": "9F13020000", "PBOC9F78": "9F78"]
        let fields = ElectronicCash.fields(files: files)
        #expect(fields.map(\.name) == ["余额上限", "交易计数器", "上次联机计数器"])
        #expect(fields.map(\.money) == [100000, nil, nil])
        #expect(fields.map(\.count) == [nil, 18, 0])
    }

    @Test func 电子现金的功能与卡号() {
        let files = ["PBOC": "9000", "PBOCDF61": "DF610182", "PBOC5A": "3104770012345678901F"]
        #expect(ElectronicCash.featureCode(files: files) == "82")
        #expect(ElectronicCash.features(files: files).map(\.isSupported) == [true, false, true, true])
        #expect(ElectronicCash.features(files: ["PBOCDF61": "DF610101"]).map(\.isSupported) == [false, false, true, false])
        // 低位没有定义的不解释，留着代码
        #expect(ElectronicCash.features(files: ["PBOCDF61": "DF6101C4"]).map(\.name) == ["扩展记录 R-MAC", "联机 ODA"])
        #expect(ElectronicCash.fields(files: ["PBOCDF61": "DF6101C4"]).map(\.hex) == ["C4"])
        #expect(ElectronicCash.fields(files: files).isEmpty)
        #expect(ElectronicCash.features(files: [:]).isEmpty)
        #expect(ElectronicCash.number(files: files) == "3104770012345678901")
        // 5F24 有效期在前，卡号在后
        #expect(ElectronicCash.number(in: Bytes(hex: "70125F24034112315A0A3104770012345678901F")!) == "3104770012345678901F")
        #expect(ElectronicCash.number(in: Bytes(hex: "70065F2403411231")!) == nil)
        #expect(ElectronicCash.number(in: Bytes(hex: "705A")!) == nil)
    }
}
