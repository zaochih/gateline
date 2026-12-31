import CoreNFC
import TransitKit
import UIKit

private struct ISO7816Channel: CardChannel, @unchecked Sendable {
    let tag: any NFCISO7816Tag

    func transmit(_ command: CardCommand) async throws -> CardResponse {
        let (data, sw1, sw2) = try await tag.sendCommand(apdu: NFCISO7816APDU(
            instructionClass: command.cla, instructionCode: command.ins, p1Parameter: command.p1, p2Parameter: command.p2,
            data: Data(command.data), expectedResponseLength: command.le == 0 ? 256 : Int(command.le)))
        return CardResponse(data: Bytes(data), status: UInt16(sw1) << 8 | UInt16(sw2))
    }
}

private struct FeliCaTagChannel: FeliCaChannel, @unchecked Sendable {
    let tag: any NFCFeliCaTag
    var identifier: Bytes { Bytes(tag.currentIDm) }
    var systemCode: Bytes { Bytes(tag.currentSystemCode) }

    func hasServices(_ services: [Bytes]) async throws -> [Bool] {
        try await tag.requestService(nodeCodeList: services.map { Data($0) }).map { $0 != Data([0xFF, 0xFF]) }
    }

    func readBlock(_ number: UInt8, service: Bytes) async throws -> Bytes? {
        do {
            let (status1, status2, blocks) = try await tag.readWithoutEncryption(serviceCodeList: [Data(service)], blockList: [Data([0x80, number])])
            return status1 == 0 && status2 == 0 ? blocks.first.map { Bytes($0) } : nil
        } catch let error as NFCReaderError where error.code == .readerTransceiveErrorTagResponseError {
            return nil
        }
    }
}

@MainActor
final class CardScanner: NSObject {
    static var isAvailable: Bool { NFCTagReaderSession.readingAvailable }
    /// 只有 iPhone 有 NFC，别的设备不出现读卡
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private var session: NFCTagReaderSession?
    private var waiting: CheckedContinuation<NFCTag, any Error>?
    private var isCanceled = false
    private var readsEverything: Bool {
        #if DEBUG
        Settings.readsEverything.isOn
        #else
        false
        #endif
    }

    /// 用户取消时返回 nil。
    func scan(isUnfolded: Bool) async throws -> CardSnapshot? {
        guard session == nil, let session = NFCTagReaderSession(pollingOption: [.iso14443, .iso18092], delegate: self, queue: .main)
        else { throw NFCReaderError(.readerErrorUnsupportedFeature) }
        let spot = isUnfolded ? String(localized: "iPhone 背面摄像头那一角") : String(localized: "iPhone 顶部")
        self.session = session
        isCanceled = false
        // 没感应到卡时系统不会回调，只能计时。要等人读完开「服务模式」那段话
        let reminder = Task { [weak self] in
            try await Task.sleep(for: .seconds(25))
            guard let self, session === self.session, waiting != nil else { return }
            session.alertMessage = String(localized: "尚未感应到交通卡\n请将卡片贴紧 \(spot)")
        }
        defer {
            reminder.cancel()
            self.session = nil
        }
        do {
            let tag = try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                session.alertMessage = String(localized: """
                    将交通卡贴近 \(spot)

                    若要读取另一台 iPhone 上的 Apple Pay 交通卡，请先在“钱包”App 中选择该卡，轻点右上角的“更多”按钮，再轻点“卡片详细信息”，然后打开“服务模式”。
                    """)
                session.begin()
            }
            try await session.connect(to: tag)
            session.alertMessage = readsEverything ? String(localized: "正在读取全部文件，请勿移动") : String(localized: "正在读取，请勿移动")
            let snapshot = try await read(tag)
            session.alertMessage = String(localized: "读取完成")
            session.invalidate()
            return snapshot
        } catch {
            if isCanceled || (error as? NFCReaderError)?.code == .readerSessionInvalidationErrorUserCanceled {
                session.invalidate()
                return nil
            }
            session.invalidate(errorMessage: Self.message(for: error, spot: spot))
            throw error
        }
    }

    private func read(_ tag: NFCTag) async throws -> CardSnapshot {
        switch tag {
        case let .iso7816(card):
            try await CardReader(channel: ChainingChannel(ISO7816Channel(tag: card))).read(uid: Bytes(card.identifier).hex, readsEverything: readsEverything)
        case let .feliCa(card): try await FeliCaReader(channel: FeliCaTagChannel(tag: card)).read()
        default: throw CardReadError.unsupportedCard
        }
    }

    static func message(for error: any Error, spot: String) -> String {
        if error as? CardReadError == .unsupportedCard { return String(localized: "这张卡里没有可识别的交通卡数据") }
        return switch (error as? NFCReaderError)?.code {
        case .readerErrorUnsupportedFeature, .readerErrorRadioDisabled: String(localized: "此设备不能读卡")
        // 没开服务模式的 Apple Pay 交通卡读到一半会断开
        default: String(localized: "读取中断，请重试\n请让卡片紧贴 \(spot)，直到读取完成。Apple Pay 交通卡需要先打开“服务模式”。")
        }
    }
}

// 会话的回调队列是主队列
extension CardScanner: NFCTagReaderSessionDelegate {
    nonisolated func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    nonisolated func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: any Error) {
        MainActor.assumeIsolated {
            guard session === self.session else { return }
            isCanceled = (error as? NFCReaderError)?.code == .readerSessionInvalidationErrorUserCanceled
            waiting?.resume(throwing: error)
            waiting = nil
        }
    }

    nonisolated func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        MainActor.assumeIsolated {
            guard session === self.session else { return }
            guard let tag = tags.first else { return session.restartPolling() }
            waiting?.resume(returning: tag)
            waiting = nil
        }
    }
}
