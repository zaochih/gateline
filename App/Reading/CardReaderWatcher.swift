import CryptoTokenKit
import TransitKit

private struct SlotConnection: ReaderConnection, @unchecked Sendable {
    let card: TKSmartCard
    func transmit(_ request: Bytes) async throws -> Bytes { Bytes(try await card.transmit(Data(request))) }
}

/// iPad 与 Mac 外接的读卡器，卡一放上去就读。
/// 走系统的 CryptoTokenKit，不挑型号，免驱（CCID）或装了驱动的非接触读卡器都行。
/// Mac 的沙盒要有 com.apple.security.smartcard 权限，iPad 不用。
@MainActor
final class CardReaderWatcher {
    /// 接没接读卡器、是否正在读，变了就通知
    static let didChange = Notification.Name("CardReaderWatcher.didChange")
    static let shared = CardReaderWatcher()

    private(set) var isConnected = false { didSet { if oldValue != isConnected { notify() } } }
    private(set) var isReading = false { didSet { if oldValue != isReading { notify() } } }
    /// 现在能不能接着读，如上一张还没决定存不存时不读
    var isReady: () -> Bool = { false }
    var didRead: (Result<CardSnapshot, any Error>) -> Void = { _ in }

    private var manager: NSKeyValueObservation?
    private var slots: [String: NSKeyValueObservation] = [:]
    /// 读过、还没拿开的
    private var finished: [String: ContinuousClock.Instant] = [:]

    func start() {
        guard manager == nil, !CardScanner.isPhone else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DemoReader") { return isConnected = true }
        #endif
        manager = TKSmartCardSlotManager.default?.observe(\.slotNames, options: .initial) { [weak self] manager, _ in
            let names = manager.slotNames
            Task { @MainActor in self?.update(names) }
        }
    }

    private func notify() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    private func update(_ names: [String]) {
        slots = slots.filter { names.contains($0.key) }
        finished = finished.filter { names.contains($0.key) }
        for name in names where slots[name] == nil {
            guard let slot = TKSmartCardSlotManager.default?.slotNamed(name) else { continue }
            slots[name] = slot.observe(\.state, options: .initial) { [weak self] slot, _ in
                Task { @MainActor in self?.stateChanged(slot) }
            }
        }
        isConnected = !slots.isEmpty
    }

    private func stateChanged(_ slot: TKSmartCardSlot) {
        // 透明传输时有的读卡器会谎报卡已拿开，读的时候不理
        guard !isReading else { return }
        if slot.state == .empty, let time = finished[slot.name], ContinuousClock.now - time > .seconds(1) { finished[slot.name] = nil }
        guard slot.state == .validCard, finished[slot.name] == nil, isReady(), let atr = slot.atr.map({ Bytes($0.bytes) }),
              ExternalReader.isContactless(atr), let card = slot.makeSmartCard() else { return }
        isReading = true
        Task {
            let result: Result<CardSnapshot, any Error>
            do {
                guard try await card.beginSession() else { throw CardReadError.unsupportedCard }
                defer { card.endSession() }
                result = .success(try await ExternalReader.read(SlotConnection(card: card), atr: atr, readsEverything: CardScanner.readsEverything))
            } catch {
                result = .failure(error)
            }
            finished[slot.name] = .now
            isReading = false
            didRead(result)
            // 读的时候就拿开了的，补上那次没理的变化
            try? await Task.sleep(for: .seconds(1.5))
            if slot.state == .empty { finished[slot.name] = nil }
        }
    }
}
