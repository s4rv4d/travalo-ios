import Foundation
import Network
import Observation
import TripCore

/// Keeps the trip on this phone and the copy in the person's account in step. The local trip is
/// always what the app shows (offline first); sync runs on launch, on foreground, a few seconds
/// after each edit, when the network comes back, and on "Sync now".
///
/// Upload: `PUT /v1/trips/{id}` with `If-Match: <last agreed version>` (`If-None-Match: *` the first
/// time). On `409` the server copy is pulled, merged with this phone's changes since the last sync
/// (`OverlayMerge`, `PackMerge`), saved here, and uploaded again. With nothing to upload, a newer
/// server copy is pulled. Booking documents go up once each after the trip exists, and come down
/// on a phone that lacks them. Changes made offline wait in the overlay until the next sync.
@MainActor
@Observable
final class SyncEngine {
    enum Status: Equatable {
        /// Not signed in, demo trip, or no server.
        case off
        case idle
        case syncing
        case offline
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var lastSyncedAt: Date?
    /// Overlay pieces (plus the pack, as one) changed since the last sync.
    private(set) var pendingChanges = 0
    /// Documents on this phone not yet on the server.
    private(set) var pendingDocuments = 0
    /// Documents being downloaded, by id.
    private(set) var downloading: Set<String> = []
    /// Documents known to be on the server but not yet on this phone, by id.
    private(set) var missingDocuments: Set<String> = []

    @ObservationIgnored private var store: TripStore?
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var settings: ServerSettings?
    @ObservationIgnored private var lastObservedEdits: Edits?
    @ObservationIgnored private var cachedBase: SyncedState?
    @ObservationIgnored private var cachedBaseTripId: String?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var pathSatisfied = true

    static let debounceSeconds: Double = 3

    func bind(store: TripStore, account: Account, settings: ServerSettings) {
        self.store = store
        self.account = account
        self.settings = settings
        lastObservedEdits = store.edits
        refreshCounts()
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(ok) }
        }
        monitor.start(queue: DispatchQueue(label: "travalo.sync.path"))
        self.monitor = monitor
    }

    private func networkChanged(_ satisfied: Bool) {
        let cameBack = satisfied && !pathSatisfied
        pathSatisfied = satisfied
        if !satisfied, isActive { status = .offline }
        if cameBack, isActive { Task { await syncNow() } }
    }

    private var isActive: Bool {
        guard let account, account.isSignedIn, let settings, settings.isConfigured, store?.syncedState != nil else { return false }
        return true
    }

    // MARK: Edits

    /// Call whenever the trip changes. Stamps what changed and schedules an upload.
    func tripChanged() {
        guard let store else { return }
        let now = Date()
        if let old = lastObservedEdits, let state = store.syncedState, var record = currentRecord(for: state) {
            let changed = OverlayMerge.changedKeys(from: old, to: store.edits)
            if !changed.isEmpty {
                for key in changed { record.stamps[key.description] = now }
                syncFiles?.writeRecord(record)
            }
        }
        lastObservedEdits = store.edits
        refreshCounts()
        guard isActive, pendingChanges > 0 else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.debounceSeconds))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    // MARK: Running

    /// Syncs now; returns when this run (and any run asked for meanwhile) has finished.
    func syncNow() async {
        if let running {
            runAgain = true
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.runAgain = false
                await self.perform()
            } while self.runAgain
        }
        running = task
        await task.value
        running = nil
    }

    /// Stops syncing (sign out). What was synced stays recorded for the next sign-in.
    func stop() {
        debounce?.cancel()
        status = .off
    }

    /// Forgets this trip's sync record (the account was deleted).
    func forgetRecord() {
        syncFiles?.removeAll()
        cachedBase = nil
        status = .off
        refreshCounts()
    }

    var isRunning: Bool { running != nil }

    private var syncFiles: SyncFiles? { store?.files.map(SyncFiles.init) }

    /// The record for the signed-in account and this trip (a fresh one when either changed).
    private func currentRecord(for state: SyncedState) -> SyncRecord? {
        guard let store, let meta = store.meta, let userId = account?.userId else { return nil }
        if let record = syncFiles?.readRecord(), record.userId == userId, record.tripId == meta.tripId { return record }
        return SyncRecord(userId: userId, tripId: meta.tripId)
    }

    private func base(for record: SyncRecord) -> SyncedState? {
        guard record.version != nil else { return nil }
        if cachedBaseTripId == record.tripId, let cachedBase { return cachedBase }
        let base = syncFiles?.readBase()
        cachedBase = base
        cachedBaseTripId = record.tripId
        return base
    }

    private func saveBase(_ state: SyncedState, tripId: String) {
        syncFiles?.writeBase(state)
        cachedBase = state
        cachedBaseTripId = tripId
    }

    private func refreshCounts() {
        guard let store, let state = store.syncedState else {
            pendingChanges = 0; pendingDocuments = 0; missingDocuments = []
            return
        }
        let record = syncFiles?.readRecord()
        lastSyncedAt = record?.lastSyncedAt
        let matches = record != nil && record?.userId == account?.userId && record?.tripId == store.meta?.tripId
        if matches, let record, let base = base(for: record) {
            pendingChanges = OverlayMerge.changedKeys(from: base.edits, to: state.edits).count
                + (base.pack == state.pack ? 0 : 1)
        } else {
            pendingChanges = max(1, OverlayMerge.pieces(of: state.edits).count)
        }
        let uploaded = matches ? (record?.uploadedDocs ?? [:]) : [:]
        pendingDocuments = state.pack.documents.filter {
            Self.contentType(for: $0) != nil && uploaded[$0.id] == nil && store.hasDocumentFile($0)
        }.count
        missingDocuments = Set(state.pack.documents.filter { Self.contentType(for: $0) != nil && !store.hasDocumentFile($0) }.map(\.id))
    }

    private func perform() async {
        guard let store, let account, let settings else { return }
        guard account.isSignedIn, let client = account.client(settings), let state = store.syncedState,
              let meta = store.meta, var record = currentRecord(for: state) else {
            status = .off
            return
        }
        status = .syncing
        do {
            record = try await syncTrip(client: client, record: record, tripId: meta.tripId, name: state.pack.trip.title)
            record = try await syncDocuments(client: client, record: record)
            record.lastSyncedAt = Date()
            syncFiles?.writeRecord(record)
            status = .idle
        } catch let error as BackendError {
            switch error {
            case .sessionInvalid, .notSignedIn: status = .off
            case _ where error.isUnreachable: status = .offline
            default: status = .failed(error.description)
            }
        } catch let error as StoreError {
            status = .failed("The copy in your account could not be opened here, so this phone kept its own. " + error.description)
        } catch {
            status = .failed(error.localizedDescription)
        }
        refreshCounts()
    }

    /// Uploads, merges on conflict, or pulls a newer copy. Returns the updated record.
    private func syncTrip(client: BackendClient, record: SyncRecord,
                          tripId: String, name: String) async throws -> SyncRecord {
        var record = record
        guard let store else { return record }
        for _ in 0..<4 {
            guard var local = store.syncedState else { return record }
            local.stamps = record.stamps
            guard let version = record.version else {
                // First upload of this trip to this account.
                do {
                    let newVersion = try await client.putTrip(tripId, name: name, state: local, condition: .create)
                    record.version = newVersion
                    saveBase(local, tripId: tripId)
                    return record
                } catch BackendError.alreadyExists {
                    // Already there (a sign-in on a phone that lost its record): merge with it.
                    guard let remote = try await client.trip(tripId) else { continue }
                    record = try merge(remote: remote, base: nil, record: record)
                    continue
                }
            }
            let base = base(for: record)
            if let base, base.contentData == local.contentData {
                // Nothing to upload: pull a newer server copy, if any.
                do {
                    guard let remote = try await client.trip(tripId, knownVersion: version) else { return record }
                    if remote.version != version {
                        record = try adopt(remote: remote, record: record)
                    }
                    return record
                } catch BackendError.notFound {
                    record.version = nil   // deleted on the server: upload again
                    continue
                }
            }
            do {
                let newVersion = try await client.putTrip(tripId, name: name, state: local, condition: .version(version))
                record.version = newVersion
                saveBase(local, tripId: tripId)
                return record
            } catch BackendError.conflict {
                guard let remote = try await client.trip(tripId) else { continue }
                record = try merge(remote: remote, base: base, record: record)
            } catch BackendError.notFound {
                record.version = nil
            }
        }
        throw BackendError.server(code: "sync_loop", message: "The trip kept changing on the server. Try again.", retryable: true)
    }

    /// Server copy plus this phone's changes since `base`, saved here. The server version becomes
    /// the one to upload over.
    private func merge(remote: BackendClient.RemoteTrip, base: SyncedState?, record: SyncRecord) throws -> SyncRecord {
        guard let store, let local = store.syncedState else { return record }
        var record = record
        let edits = try OverlayMerge.merge(
            base: base?.edits ?? Edits(), local: local.edits, remote: remote.state.edits,
            localStamps: record.stamps, remoteStamps: remote.state.stamps)
        let pack = PackMerge.merge(base: base?.pack, local: local.pack, remote: remote.state.pack)
        record.stamps = OverlayMerge.combine(record.stamps, remote.state.stamps)
        record.version = remote.version
        try store.adoptSynced(pack: pack, edits: edits)
        lastObservedEdits = store.edits
        var agreed = remote.state
        agreed.stamps = record.stamps
        saveBase(agreed, tripId: record.tripId)
        syncFiles?.writeRecord(record)
        return record
    }

    /// Takes a newer server copy when this phone has no changes of its own.
    private func adopt(remote: BackendClient.RemoteTrip, record: SyncRecord) throws -> SyncRecord {
        guard let store else { return record }
        var record = record
        try store.adoptSynced(pack: remote.state.pack, edits: remote.state.edits)
        lastObservedEdits = store.edits
        record.stamps = OverlayMerge.combine(record.stamps, remote.state.stamps)
        record.version = remote.version
        saveBase(remote.state, tripId: record.tripId)
        syncFiles?.writeRecord(record)
        return record
    }

    // MARK: Documents

    static func contentType(for document: Document) -> String? {
        switch (document.file as NSString).pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        default: return nil   // pasted text stays on the phone
        }
    }

    private func syncDocuments(client: BackendClient, record: SyncRecord) async throws -> SyncRecord {
        guard let store, let pack = store.base, record.version != nil else { return record }
        var record = record
        let documents = pack.documents.filter { Self.contentType(for: $0) != nil }
        guard !documents.isEmpty else { return record }
        let remote = Dictionary(try await client.documents(record.tripId).map { ($0.docId, $0) }, uniquingKeysWith: { a, _ in a })
        for document in documents {
            guard let url = store.documentURL(document), let type = Self.contentType(for: document) else { continue }
            if store.hasDocumentFile(document) {
                if let known = remote[document.id] {
                    record.uploadedDocs[document.id] = known.sha256
                    continue
                }
                guard let data = try? Data(contentsOf: url) else { continue }
                let stored = try await client.putDocument(record.tripId, docId: document.id, data: data, contentType: type)
                record.uploadedDocs[document.id] = stored.sha256
                syncFiles?.writeRecord(record)
            } else if remote[document.id] != nil {
                downloading.insert(document.id)
                defer { downloading.remove(document.id) }
                #if DEBUG
                // Test hook: `-TravaloSlowDownloads <seconds>` holds each download, to look at its placeholder.
                if let seconds = Double(UserDefaults.standard.string(forKey: "TravaloSlowDownloads") ?? "") {
                    try? await Task.sleep(for: .seconds(seconds))
                }
                #endif
                let data = try await client.document(record.tripId, docId: document.id)
                try? store.files?.ensureDocsDirectory()
                try data.write(to: url, options: .atomic)
                record.uploadedDocs[document.id] = BackendClient.sha256Hex(data)
            }
        }
        return record
    }

    // MARK: Another phone

    /// The trips in the account (for "Welcome back" on a new phone).
    func remoteTrips() async throws -> [BackendClient.TripSummary] {
        guard let account, let settings, let client = account.client(settings) else { throw BackendError.notSignedIn }
        return try await client.listTrips()
    }

    /// Downloads a trip from the account into this phone, then its documents.
    func restore(_ summary: BackendClient.TripSummary) async throws {
        guard let store, let account, let settings, let client = account.client(settings),
              let userId = account.userId else { throw BackendError.notSignedIn }
        guard let remote = try await client.trip(summary.tripId) else { throw BackendError.badResponse }
        try store.installSynced(remote.state, tripId: remote.tripId)
        lastObservedEdits = store.edits
        let record = SyncRecord(userId: userId, tripId: remote.tripId, version: remote.version,
                                lastSyncedAt: Date(), stamps: remote.state.stamps)
        saveBase(remote.state, tripId: remote.tripId)
        syncFiles?.writeRecord(record)
        refreshCounts()
        Task { await syncNow() }
    }
}
