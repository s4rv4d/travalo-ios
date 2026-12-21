import Foundation
import TripCore

/// What sync reads from and writes into the store.
extension TripStore {
    /// The trip as it syncs: nil for the demo trip or when there is no trip.
    var syncedState: SyncedState? {
        guard let base, let meta, !meta.isDemo, case .ready = phase else { return nil }
        return SyncedState(pack: base, edits: edits, homeZone: meta.homeZone)
    }

    /// Replaces this trip's pack and overlay with a merged or downloaded copy (same trip id).
    /// A copy that would not open is refused, so a bad upload elsewhere never breaks this phone.
    func adoptSynced(pack: Pack, edits: Edits) throws {
        guard let files else { throw StoreError.invalidPack("The app's storage folder is not available.") }
        try Self.checkSynced(pack)
        try writeSynced(pack: pack, edits: edits, files: files)
        load()
    }

    static func checkSynced(_ pack: Pack) throws {
        let issues = validate(pack)
        if issues.containsErrors {
            throw StoreError.invalidPack(issues.first { $0.severity == .error }?.message ?? "unknown problem")
        }
    }

    /// Installs a trip downloaded from the account on a phone that has none (or replaces it).
    func installSynced(_ state: SyncedState, tripId: String) throws {
        guard let files else { throw StoreError.invalidPack("The app's storage folder is not available.") }
        try Self.checkSynced(state.pack)
        try files.removeEverything()
        try files.writeMeta(TripMeta(tripId: tripId, homeZone: state.homeZone, isDemo: false))
        try writeSynced(pack: state.pack, edits: state.edits, files: files)
        load()
    }

    private func writeSynced(pack: Pack, edits: Edits, files: TripFiles) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: files.packsDirectory.path) { try fm.removeItem(at: files.packsDirectory) }
        try files.writePack(try Self.encoder.encode(pack), version: pack.version)
        try files.writeEdits(try Self.encoder.encode(edits))
    }

    /// The local file of a document, whether or not it is on this phone yet.
    func documentURL(_ document: Document) -> URL? {
        files?.docsDirectory.appendingPathComponent(document.file)
    }

    func hasDocumentFile(_ document: Document) -> Bool {
        guard let url = documentURL(document) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
}
