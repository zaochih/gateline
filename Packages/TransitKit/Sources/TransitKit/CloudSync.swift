import CloudKit
import CryptoKit
import Foundation

/// 经 iCloud 在同一个人的设备之间同步卡片。
///
/// 每张卡是私有库里的一条记录，内容放在加密字段里；记录的名字不加密，所以用卡片标识的哈希，不写卡号。
/// 何时收发由 `CKSyncEngine` 决定，这里只管两头的内容：发什么，收到了怎么并进来。
/// 出了意外宁可多留一张卡，不能少一张：没把握的删除一律不做，退出账号也不动本机的卡。
@MainActor
public final class CloudSync {
    public static let didChange = Notification.Name("CloudSyncDidChange")

    public enum Status: Equatable {
        case off
        /// 没有登录 iCloud。登录之前打不开
        case noAccount
        /// 被限制，或暂时连不上
        case unavailable
        case syncing
        /// 上次同步的时间，还没同步过的为空
        case synced(Date?)
        case full, failed
    }

    public struct Unavailable: Error {}

    /// 两个环境的数据互不相通。从 Xcode 装的连开发环境，TestFlight 与 App Store 的连正式环境
    public enum Environment: String, Codable, Sendable { case development, production }

    struct Entry: Codable {
        /// 记录的系统字段，带着版本号。没有它，保存时会被当成冲突
        var fields: Data
        /// 云端内容的摘要，与本机的不同就是还没传
        var digest: String
    }

    struct Saved: Codable {
        /// 以前的版本没有记
        var environment: Environment?
        var state: CKSyncEngine.State.Serialization?
        /// 键是记录名
        var entries: [String: Entry] = [:]
        var syncedAt: Date?

        /// 换了环境，原来记的「已经传过」就不算数了，从头再来：全部重传，云端已有的合并
        func resumed(in environment: Environment) -> Saved {
            var saved = self.environment ?? environment == environment ? self : Saved()
            saved.environment = environment
            return saved
        }
    }

    private let store: CardStore
    private let container: String
    private let environment: Environment
    /// 有这个文件就是开着
    private let file: URL
    private var saved = Saved()
    private var engine: CKSyncEngine?
    private var queue: (any SyncQueue)?
    /// 有收到的没能存下。这次不再记进度，下次启动从上次的地方重收
    private var hasMissed = false

    public private(set) var isOn = false

    public var status: Status {
        if account == .noAccount { return .noAccount }
        if !isOn { return account.map { $0 == .available } ?? true ? .off : .unavailable }
        if busy > 0 { return .syncing }
        if let problem { return problem == .quotaExceeded ? .full : .failed }
        return account == .available || account == nil ? .synced(saved.syncedAt) : .unavailable
    }
    /// 还没查到时为空
    private var account: CKAccountStatus?
    /// 正在进行的收与发
    private var busy = 0
    private var problem: CKError.Code?

    private static let zone = CKRecordZone(zoneName: "Cards")
    private static let type = "Card"
    /// 记录的写法变了、旧版读不了时加一
    private static let version = 1

    public init(store: CardStore, container: String, environment: Environment, file: URL) {
        (self.store, self.container, self.environment, self.file) = (store, container, environment, file)
        NotificationCenter.default.addObserver(self, selector: #selector(accountDidChange), name: .CKAccountChanged, object: nil)
        open()
    }

    private func open() {
        // 锁着屏读不出来，先不同步，回到前台再试
        guard !isOn, let data = try? Data(contentsOf: file) else { return }
        saved = ((try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()).resumed(in: environment)
        // 先记下，免得刚换环境就退出，下次又当成没换
        try? persist()
        start()
    }

    // MARK: 开关

    public func turnOn() async throws {
        guard !isOn else { return }
        await checkAccount()
        guard account == .available else { throw Unavailable() }
        guard !isOn else { return }
        saved = Saved(environment: environment)
        try persist()
        start()
    }

    /// 本机与云端的卡都留着，只是不再来往
    public func turnOff() {
        guard isOn else { return }
        engine = nil
        detach()
        try? FileManager.default.removeItem(at: file)
        announce()
    }

    /// 查一下有没有登录 iCloud
    public func checkAccount() async {
        let status = (try? await CKContainer(identifier: container).accountStatus()) ?? .couldNotDetermine
        guard status != account else { return }
        account = status
        announce()
    }

    /// 系统在别的线程上发
    @objc private nonisolated func accountDidChange() { Task { await checkAccount() } }

    private func announce() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    /// 回到前台时看一眼。平时靠推送
    public func refresh() {
        open()
        guard let engine else { return }
        let before = saved.syncedAt
        Task {
            do {
                try await engine.fetchChanges()
            } catch let error as CKError where engine === self.engine && error.code != .operationCancelled {
                // 没收成，引擎照样报告「收完了」，别把时间记成刚刚
                saved.syncedAt = before
                problem = error.code
                save()
                announce()
            } catch {}
        }
    }

    private func start() {
        let database = CKContainer(identifier: container).privateCloudDatabase
        let engine = CKSyncEngine(.init(database: database, stateSerialization: saved.state, delegate: self))
        self.engine = engine
        attach(engine.state)
        announce()
    }

    private func detach() {
        isOn = false
        queue = nil
        saved = Saved()
        (busy, problem) = (0, nil)
        store.onLocalChange = nil
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func save() {
        if isOn, !hasMissed { try? persist() }
    }

    // MARK: 发

    func attach(_ queue: any SyncQueue) {
        self.queue = queue
        isOn = true
        hasMissed = false
        store.onLocalChange = { [weak self] change in
            switch change {
            case let .saved(card): self?.queue?.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(card.id))])
            case let .deleted(id): self?.queue?.add(pendingRecordZoneChanges: [.deleteRecord(Self.recordID(id))])
            }
        }
        // 从头开始的，等引擎报告登录了账号再全部排上
        if saved.state != nil { catchUp() }
    }

    /// 补上没来得及记进队列的，以及上次没发成的
    private func catchUp() {
        let names = Set(store.cards.map { Self.name($0.id) })
        for card in store.cards where saved.entries[Self.name(card.id)]?.digest != Self.digest(card) {
            queue?.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(card.id))])
        }
        // 有文件读不出来时，少了的不一定是删了
        guard store.failedFiles == 0 else { return }
        for name in saved.entries.keys where !names.contains(name) {
            queue?.add(pendingRecordZoneChanges: [.deleteRecord(CKRecord.ID(recordName: name, zoneID: Self.zone.zoneID))])
        }
    }

    /// 登录了账号：全部传上去，云端已有的会报冲突，再合并
    func signedIn() {
        saved = Saved(environment: environment)
        queue?.add(pendingDatabaseChanges: [.saveZone(Self.zone)])
        queue?.add(pendingRecordZoneChanges: store.cards.map { .saveRecord(Self.recordID($0.id)) })
        save()
    }

    /// 要发的那一条。卡已经不在了就不发
    func record(for id: CKRecord.ID) -> CKRecord? {
        guard let card = store.cards.first(where: { Self.name($0.id) == id.recordName }), let data = Self.encode(card) else {
            queue?.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
        let record = saved.entries[id.recordName].flatMap { Self.record($0.fields) } ?? CKRecord(recordType: Self.type, recordID: id)
        record["version"] = Self.version
        record.encryptedValues["card"] = data
        return record
    }

    func sent(_ records: [CKRecord], deleted: [CKRecord.ID], failed: [(record: CKRecord, error: CKError)], failedDeletes: [CKRecord.ID: CKError]) {
        for record in records {
            if let card = Self.card(record) { remember(record, card) }
        }
        for id in deleted { saved.entries[id.recordName] = nil }
        for (id, error) in failedDeletes where error.code == .unknownItem || error.code == .zoneNotFound { saved.entries[id.recordName] = nil }
        store.batch {
            for (record, error) in failed {
                let id = record.recordID
                switch error.code {
                case .serverRecordChanged:
                    if let server = error.serverRecord { take(server) }
                case .zoneNotFound:
                    saved.entries[id.recordName] = nil
                    queue?.add(pendingDatabaseChanges: [.saveZone(Self.zone)])
                    queue?.add(pendingRecordZoneChanges: [.saveRecord(id)])
                case .unknownItem:
                    // 别的设备刚删，本机又改了：留着
                    saved.entries[id.recordName] = nil
                    queue?.add(pendingRecordZoneChanges: [.saveRecord(id)])
                default:
                    // 网络之类的由引擎重试，其余的（如空间不足）下次启动 `catchUp` 再试
                    problem = error.code
                }
            }
        }
        save()
    }

    // MARK: 收

    func fetched(_ records: [CKRecord], deleted: [CKRecord.ID]) {
        store.batch {
            for record in records { take(record) }
            for id in deleted {
                let entry = saved.entries[id.recordName]
                saved.entries[id.recordName] = nil
                guard let card = store.cards.first(where: { Self.name($0.id) == id.recordName }) else { continue }
                // 本机还有没传上去的改动，留着，当新的再传
                if isPending(.saveRecord(id)) || entry?.digest != Self.digest(card) {
                    queue?.add(pendingRecordZoneChanges: [.saveRecord(id)])
                } else {
                    do {
                        if let merged = try store.receiveDeletion(card.id) { queue?.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(merged.id))]) }
                    } catch {
                        hasMissed = true
                    }
                }
            }
        }
        save()
    }

    private func take(_ record: CKRecord) {
        let id = record.recordID
        guard let remote = Self.card(record) else {
            // 新版 App 写的，看不懂，也不去覆盖
            queue?.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return
        }
        // 本机刚删，还没传上去。因为并进了另一份才删的，那边新添的还要并过去
        guard !isPending(.deleteRecord(id)) || store.twin(of: remote) != nil else { return }
        guard let (card, replaced) = try? store.receive(remote) else { return hasMissed = true }
        remember(record, remote)
        if let replaced, replaced != remote.id { queue?.add(pendingRecordZoneChanges: [.deleteRecord(Self.recordID(replaced))]) }
        if card.id != remote.id { queue?.add(pendingRecordZoneChanges: [.deleteRecord(id)]) }
        if card == remote {
            queue?.remove(pendingRecordZoneChanges: [.saveRecord(id)])
        } else {
            queue?.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(card.id))])
        }
    }

    private func isPending(_ change: CKSyncEngine.PendingRecordZoneChange) -> Bool { queue?.pendingRecordZoneChanges.contains(change) ?? false }

    private func remember(_ record: CKRecord, _ card: SavedCard) {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        saved.entries[record.recordID.recordName] = Entry(fields: coder.encodedData, digest: Self.digest(card))
    }

    // MARK: 记录的写法

    private static func name(_ id: String) -> String { hex(SHA256.hash(data: Data(id.utf8))) }
    static func recordID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: name(id), zoneID: zone.zoneID) }
    private static func digest(_ card: SavedCard) -> String { (try? JSONEncoder.cards.encode(card)).map { hex(SHA256.hash(data: $0)) } ?? "" }
    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// 一条记录最多 1 MB，压过才放得下很多年的
    private static func encode(_ card: SavedCard) -> Data? {
        (try? JSONEncoder.cards.encode(card)).flatMap { try? ($0 as NSData).compressed(using: .zlib) as Data }
    }

    private static func card(_ record: CKRecord) -> SavedCard? {
        guard let version = record["version"] as? Int, version <= Self.version, let data = record.encryptedValues["card"] as? Data,
              let json = try? (data as NSData).decompressed(using: .zlib) as Data, let card = try? JSONDecoder.cards.decode(SavedCard.self, from: json),
              // 标识会用作文件名
              name(card.id) == record.recordID.recordName, !card.id.contains("/") else { return nil }
        return card
    }

    private static func record(_ fields: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: fields) else { return nil }
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}

extension CloudSync: CKSyncEngineDelegate {
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // 关掉之后还可能有没报完的
        guard syncEngine === engine else { return }
        switch event {
        case let .stateUpdate(event):
            saved.state = event.stateSerialization
            save()
        case let .accountChange(event):
            switch event.changeType {
            case .signIn: signedIn()
            // 不把这个人的卡传进另一个账号
            case .signOut, .switchAccounts: turnOff()
            @unknown default: turnOff()
            }
        case let .fetchedDatabaseChanges(event):
            // 在系统设置里删了 iCloud 上的数据，或重置了加密数据：不能再传上去
            if event.deletions.contains(where: { $0.zoneID == Self.zone.zoneID }) { turnOff() }
        case let .fetchedRecordZoneChanges(event):
            fetched(event.modifications.map(\.record), deleted: event.deletions.map(\.recordID))
        case let .sentRecordZoneChanges(event):
            if event.failedRecordSaves.contains(where: { $0.error.code == .userDeletedZone }) { return turnOff() }
            sent(event.savedRecords, deleted: event.deletedRecordIDs, failed: event.failedRecordSaves.map { ($0.record, $0.error) }, failedDeletes: event.failedRecordDeletes)
        case let .sentDatabaseChanges(event):
            if event.failedZoneSaves.contains(where: { $0.error.code == .userDeletedZone }) { turnOff() }
        case .willFetchChanges, .willSendChanges:
            if busy == 0 { problem = nil }
            busy += 1
            announce()
        case let .didFetchRecordZoneChanges(event):
            if let error = event.error { problem = error.code }
        case .didFetchChanges, .didSendChanges:
            busy = max(busy - 1, 0)
            if busy == 0, problem == nil {
                saved.syncedAt = .now
                save()
            }
            announce()
        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { await self.record(for: $0) }
    }
}

/// 待发的改动。测试里换成假的
protocol SyncQueue: AnyObject {
    var pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange] { get }
    func add(pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange])
    func remove(pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange])
    func add(pendingDatabaseChanges: [CKSyncEngine.PendingDatabaseChange])
}

extension CKSyncEngine.State: SyncQueue {}
