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
    /// 只有 iPhone 有 NFC，别的设备要外接读卡器，见 `CardReaderWatcher`
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private var session: NFCTagReaderSession?
    private var waiting: CheckedContinuation<NFCTag, any Error>?
    private var isCanceled = false
    /// 旧系统感应到了另一台 iPhone 或 Apple Watch，要取消后另开一次只找 FeliCa 的
    private var hasFoundAppleDevice = false
    static var readsEverything: Bool {
        #if DEBUG
        Settings.readsEverything.isOn
        #else
        false
        #endif
    }

    /// 感应到另一台 iPhone 或 Apple Watch 后取消的，由界面询问要不要接着只找日本卡
    struct FoundAppleDevice: Error {}

    /// iOS 26.4 起一次会话里可以改换找哪种卡。Debug 版带 `-OldNFC` 时当作不能换，用来试旧系统的做法
    private static var canSwitchPolling: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-OldNFC") { return false }
        #endif
        if #available(iOS 26.4, *) { return true }
        return false
    }

    /// 用户取消时返回 nil。
    func scan(isUnfolded: Bool, onlyFeliCa: Bool = false) async throws -> CardSnapshot? {
        guard session == nil, let session = NFCTagReaderSession(pollingOption: onlyFeliCa ? .iso18092 : [.iso14443, .iso18092], delegate: self, queue: .main)
        else { throw NFCReaderError(.readerErrorUnsupportedFeature) }
        let spot = isUnfolded ? String(localized: "iPhone 背面摄像头那一角") : String(localized: "iPhone 顶部")
        self.session = session
        (isCanceled, hasFoundAppleDevice) = (false, false)
        // 没感应到卡时系统不会回调，只能计时。要等人读完开「服务模式」那段话
        let reminder = Task { [weak self] in
            try await Task.sleep(for: .seconds(25))
            guard let self, session === self.session, waiting != nil, !hasFoundAppleDevice else { return }
            session.alertMessage = String(localized: "尚未感应到交通卡\n请将卡片贴紧 \(spot)")
        }
        defer {
            reminder.cancel()
            self.session = nil
        }
        do {
            let tag = try await connectedTag(session) {
                session.alertMessage = String(localized: """
                    将交通卡贴近 \(spot)

                    若要读取另一台 iPhone 上的 Apple Pay 交通卡，请先在“钱包”App 中选择该卡，轻点右上角的“更多”按钮，再轻点“卡片详细信息”，然后打开“服务模式”。
                    """)
                session.begin()
            }
            hasFoundAppleDevice = false
            session.alertMessage = Self.readsEverything ? String(localized: "正在读取全部文件，请勿移动") : String(localized: "正在读取，请勿移动")
            let snapshot = try await read(tag)
            session.alertMessage = String(localized: "读取完成")
            session.invalidate()
            return snapshot
        } catch {
            if isCanceled, hasFoundAppleDevice { throw FoundAppleDevice() }
            if isCanceled || (error as? NFCReaderError)?.code == .readerSessionInvalidationErrorUserCanceled {
                session.invalidate()
                return nil
            }
            session.invalidate(errorMessage: Self.message(for: error, spot: spot))
            throw error
        }
    }

    /// 等到一张连得上的卡。改换找法时可能刚好认到又重新开始，那张就连不上了，再找一次
    private func connectedTag(_ session: NFCTagReaderSession, start: () -> Void) async throws -> NFCTag {
        let tag = try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            start()
        }
        do {
            try await session.connect(to: tag)
            return tag
        } catch where !isCanceled && session === self.session && session.isReady {
            let tag = try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                session.restartPolling()
            }
            try await session.connect(to: tag)
            return tag
        }
    }

    /// Apple 票券的应用 OSE.VAS.01。另一台 iPhone 或 Apple Watch 里的日本卡，两种一起找时等不到回调：
    /// 系统多半先认到那台设备的 ISO 14443，清单里的应用一个也没有就停住，不再找 FeliCa。
    /// 对方会应答这个应用，所以放在清单末尾：交通卡都没有、只选中它时，改为只找 FeliCa。
    /// 它是读票券的机器用来问「是不是 Apple 钱包」的，见 https://github.com/kormax/apple-vas
    /// 安全芯片的管理应用 A000000151000000 试过，没有用。
    private static let appleVAS = "4F53452E5641532E3031"

    /// 只选中 Apple 票券时，改为只找 FeliCa，找不到再两种一起找：对方也可能没有日本卡，或换了别的卡贴上来，不能一直只找 FeliCa。
    /// 不能换的旧系统照旧接着找，同时说明要先取消
    private func looksForFeliCa(behind tag: NFCTag, _ session: NFCTagReaderSession) -> Bool {
        guard case let .iso7816(card) = tag, card.initialSelectedAID.uppercased() == Self.appleVAS else { return false }
        if #available(iOS 26.4, *), Self.canSwitchPolling {
            session.restartPolling(configuration: .init(pollingOption: .iso18092))
        } else if !hasFoundAppleDevice {
            hasFoundAppleDevice = true
            session.alertMessage = String(localized: "检测到目标设备为另一台 Apple 设备\n\n若要读取另一台设备上的日本交通卡，请先轻点下方“取消”。")
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.5))
            guard let self, session === self.session, waiting != nil, session.isReady else { return }
            // 不带参数就是开始时的设置，两种一起找
            session.restartPolling()
        }
        return true
    }

    private func read(_ tag: NFCTag) async throws -> CardSnapshot {
        switch tag {
        case let .iso7816(card):
            try await CardReader(channel: ChainingChannel(ISO7816Channel(tag: card))).read(uid: Bytes(card.identifier).hex, historicalBytes: card.historicalBytes.map { Bytes($0).hex }, readsEverything: Self.readsEverything)
        case let .feliCa(card): try await FeliCaReader(channel: FeliCaTagChannel(tag: card)).read()
        default: throw CardReadError.unsupportedCard
        }
    }

    static func message(for error: any Error, spot: String) -> String {
        if error as? CardReadError == .unsupportedCard { return String(localized: "这张卡里没有可识别的交通卡数据") }
        return switch (error as? NFCReaderError)?.code {
        case .readerErrorUnsupportedFeature, .readerErrorRadioDisabled: String(localized: "此设备无法读卡")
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
            if looksForFeliCa(behind: tag, session) { return }
            waiting?.resume(returning: tag)
            waiting = nil
        }
    }
}
