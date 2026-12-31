import Foundation

/// 外接读卡器（PC/SC）上的一张卡。收发的都是完整的 APDU，响应末尾带两字节状态码。
public protocol ReaderConnection: Sendable {
    func transmit(_ request: Bytes) async throws -> Bytes
}

/// 用外接读卡器读卡。不挑型号：国内的卡照 ISO 7816 收发，各家都一样；
/// FeliCa 没有统一的写法，几种都试，哪种读得出余额就用哪种。
public enum ExternalReader {
    /// `atr` 是读卡器替非接触卡拼出来的，布局见 PC/SC 第 3 部分
    public static func read(_ connection: any ReaderConnection, atr: Bytes, now: Date = Date(), readsEverything: Bool = false) async throws -> CardSnapshot {
        // 取 UID，FeliCa 得到的是 IDm。有的读卡器不支持，国内的卡没有它也能读
        let uid = try? await CardResponse(connection.transmit([0xFF, 0xCA, 0x00, 0x00, 0x00]))
        let identifier = uid.flatMap { $0.isSuccess && !$0.data.isEmpty ? $0.data : nil }
        if isFeliCa(atr) {
            guard let identifier, identifier.count == 8 else { throw CardReadError.unsupportedCard }
            let channel = try await ReaderFeliCaChannel.open(connection, identifier: identifier)
            let result: Result<CardSnapshot, any Error>
            do { result = .success(try await FeliCaReader(channel: channel).read(now: now)) } catch { result = .failure(error) }
            await channel.close()
            return try result.get()
        }
        return try await CardReader(channel: ChainingChannel(ReaderCardChannel(connection: connection)))
            .read(uid: identifier?.hex, historicalBytes: historicalBytes(atr)?.hex, now: now, readsEverything: readsEverything)
    }

    /// 插在接触式读卡器里的（银行卡、证书卡等）不碰
    public static func isContactless(_ atr: Bytes) -> Bool { atr.count > 4 && atr[0] == 0x3B && atr[1] >> 4 == 8 && atr[2] == 0x80 && atr[3] == 0x01 }

    /// 存储卡的 ATR 里有 PC/SC 的 RID，其后是标准（11 是 FeliCa）与卡名（003B 是 FeliCa）；ACR122U 只在卡名处写 F011、F012。
    static func isFeliCa(_ atr: Bytes) -> Bool {
        let rid: Bytes = [0xA0, 0x00, 0x00, 0x03, 0x06]
        guard let start = atr.indices.first(where: { atr[$0...].starts(with: rid) }), let kind = atr.slice(start + 5..<start + 8) else { return false }
        return kind[0] == 0x11 || [[0x00, 0x3B], [0xF0, 0x11], [0xF0, 0x12]].contains(Bytes(kind[1...]))
    }

    /// ISO 14443-4 的卡：3B 8n 80 01，接着 n 个历史字节与校验
    static func historicalBytes(_ atr: Bytes) -> Bytes? {
        guard isContactless(atr) else { return nil }
        return atr.slice(4..<4 + Int(atr[1] & 0x0F))
    }
}

extension CardResponse {
    init(_ raw: Bytes) {
        self.init(data: Bytes(raw.dropLast(2)), status: raw.count < 2 ? 0 : UInt16(raw[raw.count - 2]) << 8 | UInt16(raw[raw.count - 1]))
    }
}

struct ReaderCardChannel: CardChannel {
    let connection: any ReaderConnection

    func transmit(_ command: CardCommand) async throws -> CardResponse {
        let body = command.data.isEmpty ? [] : [UInt8(command.data.count)] + command.data
        return CardResponse(try await connection.transmit([command.cla, command.ins, command.p1, command.p2] + body + [command.le]))
    }
}

/// 几种读卡器读 FeliCa 的写法：
/// - storage：当成存储卡，选服务再读块。Sony PaSoRi 等
/// - direct、pn53x：ACS 的直通指令，前者见 ACR1252U 手册 5.2.6，后者见 ACR122U 手册 7.3
/// - sony：PaSoRi 的直通指令，见 yufunagi/nfctap（MIT 或 Apache-2.0）
/// - transparent：PC/SC 第 3 部分的透明传输，ACR1252U、uTrust 3700 F 等
struct ReaderFeliCaChannel: FeliCaChannel {
    enum Route: CaseIterable { case storage, direct, pn53x, sony, transparent }

    let connection: any ReaderConnection
    let route: Route
    let identifier: Bytes
    var systemCode: Bytes = []

    /// 逐种试到读得出余额为止，同时也就知道是日本的卡还是八达通
    static func open(_ connection: any ReaderConnection, identifier: Bytes) async throws -> Self {
        var failure: any Error = CardReadError.unsupportedCard
        for route in Route.allCases {
            var channel = Self(connection: connection, route: route, identifier: identifier)
            do {
                if route == .transparent {
                    guard try await CardResponse(connection.transmit([0xFF, 0xC2, 0x00, 0x00, 0x02, 0x81, 0x00])).isSuccess else { continue }
                    // 换成 FeliCa
                    _ = try await connection.transmit([0xFF, 0xC2, 0x00, 0x02, 0x04, 0x8F, 0x02, 0x03, 0x00])
                }
                for (service, system) in [([0x8B, 0x00], FeliCaReader.japan), ([0x17, 0x01], FeliCaReader.octopus)] as [(Bytes, Bytes)] {
                    guard try await channel.readBlock(0, service: service) != nil else { continue }
                    channel.systemCode = system
                    return channel
                }
            } catch {
                failure = error
            }
            await channel.close()
        }
        throw failure
    }

    /// 透明传输期间读卡器不再找卡，用完要交还
    func close() async {
        if route == .transparent { _ = try? await connection.transmit([0xFF, 0xC2, 0x00, 0x00, 0x02, 0x82, 0x00]) }
    }

    func hasServices(_ services: [Bytes]) async throws -> [Bool] {
        guard route != .storage else {
            var found: [Bool] = []
            for service in services { found.append(try await select(service)) }
            return found
        }
        // Request Service，没有的服务版本是 FFFF
        guard let body = try await exchange(0x02, [UInt8(services.count)] + services.flatMap(\.self)), body.first == UInt8(services.count) else { return services.map { _ in false } }
        return services.indices.map { index in body.slice(1 + index * 2..<3 + index * 2).map { $0 != [0xFF, 0xFF] } ?? false }
    }

    func readBlock(_ number: UInt8, service: Bytes) async throws -> Bytes? {
        if route == .storage {
            guard try await select(service) else { return nil }
            let response = CardResponse(try await connection.transmit([0xFF, 0xB0, 0x00, number, 0x00]))
            return response.isSuccess && response.data.count == 16 ? response.data : nil
        }
        // Read Without Encryption，一次一块。响应是两个状态、块数、内容
        guard let body = try await exchange(0x06, [0x01] + service + [0x01, 0x80, number]), body.starts(with: [0x00, 0x00, 0x01]) else { return nil }
        return body.slice(3..<19)
    }

    private func select(_ service: Bytes) async throws -> Bool {
        CardResponse(try await connection.transmit([0xFF, 0xA4, 0x00, 0x01, 0x02] + service)).isSuccess
    }

    /// 发一条 FeliCa 指令，返回 IDm 之后的内容。各家在前面包的东西不同，所以找响应代码与 IDm，不数位置
    private func exchange(_ code: UInt8, _ parameters: Bytes) async throws -> Bytes? {
        let command = [code] + identifier + parameters
        let frame = [UInt8(command.count + 1)] + command
        let request: Bytes
        switch route {
        case .storage: return nil
        case .direct: request = [0xFF, 0x00, 0x00, 0x00, UInt8(frame.count)] + frame
        case .pn53x: request = [0xFF, 0x00, 0x00, 0x00, UInt8(frame.count + 3), 0xD4, 0x40, 0x01] + frame
        case .sony: request = [0xFF, 0xFE, 0x00, 0x00, UInt8(frame.count)] + frame
        case .transparent:
            // 5F46 是等待时间，100 毫秒，低字节在前
            let objects: Bytes = [0x5F, 0x46, 0x04, 0xA0, 0x86, 0x01, 0x00, 0x95, UInt8(frame.count)] + frame
            request = [0xFF, 0xC2, 0x00, 0x01, UInt8(objects.count)] + objects + [0x00]
        }
        let response = CardResponse(try await connection.transmit(request))
        let marker = [code + 1] + identifier
        guard response.isSuccess, let start = response.data.indices.first(where: { response.data[$0...].starts(with: marker) }) else { return nil }
        return Bytes(response.data[(start + marker.count)...])
    }
}
