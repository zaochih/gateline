import CloudKit
import Foundation
import Testing
@testable import TransitKit

/// 假的 iCloud：只比版本，不看内容
@MainActor
private final class Server {
    var records: [CKRecord.ID: (record: CKRecord, version: Int)] = [:]
    /// 改动的先后，被删的没有记录
    var log: [CKRecord.ID] = []

    func save(_ record: CKRecord) {
        records[record.recordID] = (record.copy() as! CKRecord, log.count + 1)
        log.append(record.recordID)
    }

    func delete(_ id: CKRecord.ID) {
        records[id] = nil
        log.append(id)
    }
}

private final class Queue: SyncQueue {
    var pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange] = []

    private func id(_ change: CKSyncEngine.PendingRecordZoneChange) -> CKRecord.ID? {
        switch change {
        case let .saveRecord(id), let .deleteRecord(id): id
        @unknown default: nil
        }
    }

    func add(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        for change in changes {
            pendingRecordZoneChanges.removeAll { id($0) == id(change) }
            pendingRecordZoneChanges.append(change)
        }
    }

    func remove(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) { pendingRecordZoneChanges.removeAll(where: changes.contains) }
    func add(pendingDatabaseChanges: [CKSyncEngine.PendingDatabaseChange]) {}
}

@MainActor
private final class Device {
    let folder = FileManager.default.temporaryDirectory.appending(path: "CloudSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let store: CardStore
    let queue = Queue()
    let sync: CloudSync
    private let server: Server
    private var position = 0
    private var versions: [CKRecord.ID: Int] = [:]

    init(_ server: Server) {
        self.server = server
        store = CardStore(folder: folder)
        sync = CloudSync(store: store, container: "", environment: .production, file: folder.appending(path: "none/state"))
        sync.attach(queue)
        sync.signedIn()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func fetch() {
        let ids = Set(server.log[position...])
        position = server.log.count
        var (changed, deleted): ([CKRecord], [CKRecord.ID]) = ([], [])
        for id in ids {
            versions[id] = server.records[id]?.version
            if let record = server.records[id]?.record { changed.append(record.copy() as! CKRecord) } else { deleted.append(id) }
        }
        if !ids.isEmpty { sync.fetched(changed, deleted: deleted) }
    }

    /// `between` 在内容定下之后、发到之前
    func send(between: () -> Void = {}) {
        let changes = queue.pendingRecordZoneChanges
        let records = changes.compactMap { change -> CKRecord? in if case let .saveRecord(id) = change { sync.record(for: id) } else { nil } }
        let deletions = changes.compactMap { change -> CKRecord.ID? in if case let .deleteRecord(id) = change { id } else { nil } }
        queue.pendingRecordZoneChanges = []
        between()
        var (saved, failed): ([CKRecord], [(record: CKRecord, error: CKError)]) = ([], [])
        for record in records {
            let current = server.records[record.recordID]
            if current?.version == versions[record.recordID] {
                server.save(record)
                versions[record.recordID] = server.records[record.recordID]?.version
                saved.append(record)
            } else if let current {
                versions[record.recordID] = current.version
                failed.append((record, error(.serverRecordChanged, [CKRecordChangedErrorServerRecordKey: current.record.copy()])))
            } else {
                versions[record.recordID] = nil
                failed.append((record, error(.unknownItem, [:])))
            }
        }
        for id in deletions {
            server.delete(id)
            versions[id] = nil
        }
        sync.sent(saved, deleted: deletions, failed: failed, failedDeletes: [:])
    }

    private func error(_ code: CKError.Code, _ info: [String: Any]) -> CKError {
        CKError(_nsError: NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: info))
    }

    var cards: [SavedCard] { store.cards.sorted { $0.id < $1.id } }
}

@MainActor @Suite struct 云端同步 {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// `number` 为空的认不出卡号，只能凭记录对上
    private func snapshot(_ number: String?, _ records: [String], at offset: Int = 0) -> CardSnapshot {
        CardSnapshot(readAt: start + Double(offset), wallets: [
            RawWallet(application: .tUnion, balance: offset, files: number.map { ["15": "0165" + "00000000000001020310" + $0 + "20240101203412310000"] } ?? [:],
                      records: records.map { RawRecord(sfi: 0x18, hex: $0) }),
        ])
    }

    /// 来回到没有东西可发为止
    private func settle(_ devices: [Device]) {
        for _ in 0..<12 {
            for device in devices {
                device.fetch()
                device.send()
            }
            devices.forEach { $0.fetch() }
            if devices.allSatisfy(\.queue.pendingRecordZoneChanges.isEmpty) { break }
        }
        let left = devices.flatMap(\.queue.pendingRecordZoneChanges)
        #expect(left.isEmpty, "停不下来")
        for device in devices { #expect(device.cards == devices[0].cards) }
    }

    @Test func 锁屏时读不出的卡解锁后再读() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let card = try CardStore(folder: folder).add(CardSnapshot(readAt: Date(timeIntervalSince1970: 0), wallets: []), id: "a")
        let file = folder.appending(path: "a.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let store = CardStore(folder: folder)
        #expect(store.cards.isEmpty && store.failedFiles == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        store.retry()
        #expect(store.cards == [card] && store.failedFiles == 0)
    }

    @Test func 换了环境就从头传() throws {
        let old = CloudSync.Saved(entries: ["a": .init(fields: Data(), digest: "b")], syncedAt: .now)
        // 以前的版本没有记环境，照旧接着传
        let kept = old.resumed(in: .development)
        #expect(kept.entries.count == 1 && kept.environment == .development)
        #expect(kept.resumed(in: .development).entries.count == 1)
        let reset = try JSONDecoder().decode(CloudSync.Saved.self, from: JSONEncoder().encode(kept)).resumed(in: .production)
        #expect(reset.entries.isEmpty && reset.state == nil && reset.syncedAt == nil && reset.environment == .production)
    }

    @Test func 两边各有的卡合到一起() throws {
        let server = Server()
        let (one, other) = (Device(server), Device(server))
        try one.store.add(snapshot("4770098765", ["AA", "00"]))
        try other.store.add(snapshot("4770098765", ["BB", "00"], at: 60))
        try other.store.add(snapshot("4770011111", ["CC"]))
        settle([one, other])
        #expect(one.cards.count == 2)
        #expect(Set(one.cards.flatMap { $0.snapshot.wallets[0].records.map(\.hex) }) == ["AA", "BB", "00", "CC"])
    }

    @Test func 删掉的两边都没有() throws {
        let server = Server()
        let (one, other) = (Device(server), Device(server))
        let id = try one.store.add(snapshot("4770098765", ["AA"])).id
        settle([one, other])
        #expect(other.cards.count == 1)
        try other.store.delete(id)
        settle([one, other])
        #expect(one.cards.isEmpty && server.records.isEmpty)
    }

    @Test func 一边删一边改的留着() throws {
        let server = Server()
        let (one, other) = (Device(server), Device(server))
        let id = try one.store.add(snapshot("4770098765", ["AA"])).id
        settle([one, other])
        try other.store.delete(id)
        try one.store.add(snapshot("4770098765", ["BB", "AA"], at: 60))
        other.send()
        settle([one, other])
        #expect(other.cards.first?.snapshot.wallets[0].records.map(\.hex) == ["BB", "AA"])
    }

    @Test func 发出途中又改的不会丢() throws {
        let server = Server()
        let (one, other) = (Device(server), Device(server))
        let id = try one.store.add(snapshot("4770098765", ["AA"])).id
        one.send { try? one.store.rename(id, to: "通勤") }
        settle([one, other])
        #expect(other.cards.first?.name == "通勤")
    }

    @Test func 只有一边认出卡号的合成一张() throws {
        let server = Server()
        let (one, other) = (Device(server), Device(server))
        try one.store.add(snapshot(nil, ["AA"]))
        try other.store.add(snapshot("4770098765", ["BB", "AA"], at: 60))
        settle([one, other])
        #expect(one.cards.count == 1 && server.records.count == 1)
        #expect(one.cards.first?.id.hasPrefix("tUnion-") == true)
    }

    @Test func 新版写的看不懂就不动() throws {
        let server = Server()
        let (one, other) = (Device(server), Device(server))
        let id = try one.store.add(snapshot("4770098765", ["AA"])).id
        settle([one, other])
        let record = server.records[CloudSync.recordID(id)]!.record.copy() as! CKRecord
        record["version"] = 99
        server.save(record)
        try one.store.rename(id, to: "通勤")
        one.send()
        #expect(server.records[CloudSync.recordID(id)]?.record["version"] as? Int == 99)
        #expect(one.cards.first?.name == "通勤")
    }

    @Test func 记录里看不到卡号() throws {
        let device = Device(Server())
        let card = try device.store.add(snapshot("4770098765", ["AA"]))
        let record = try #require(device.sync.record(for: CloudSync.recordID(card.id)))
        #expect(!record.recordID.recordName.contains("0098765"))
        #expect(record["card"] == nil && record.encryptedValues["card"] as? Data != nil)
    }

    /// 三台设备乱改一通，最后都一样，读过的记录一条不少
    @Test(arguments: 0..<12) func 乱序也能收敛(seed: UInt64) throws {
        var random = Random(state: seed)
        let server = Server()
        let devices = (0..<3).map { _ in Device(server) }
        let numbers = ["4770098765", "4770011111", "4770022222"]
        var written = Set<String>()
        for step in 0..<60 {
            let device = devices.randomElement(using: &random)!
            let index = Int.random(in: 0..<3, using: &random)
            let card = device.cards.randomElement(using: &random)
            switch Int.random(in: 0..<10, using: &random) {
            case 0...3:
                let hex = String(format: "%02X%04X", index, step)
                written.insert(hex)
                // 每张卡都有一条相同的，认不出卡号时凭它对上
                let number = Int.random(in: 0..<6, using: &random) == 0 ? nil : numbers[index]
                try device.store.add(snapshot(number, [hex, String(format: "%02XFFFF", index)], at: Int.random(in: 0..<50, using: &random)))
            case 4: if let card { try device.store.rename(card.id, to: "名\(step)") }
            case 5: if let card { try device.store.setPinned(card.id, step % 2 == 0) }
            case 6...7: device.fetch()
            default: device.send()
            }
        }
        settle(devices)
        #expect(Set(devices[0].cards.flatMap { $0.snapshot.wallets[0].records.map(\.hex) }).isSuperset(of: written))
        #expect(server.records.count == devices[0].cards.count)
    }
}

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
