import Foundation
import TripCore

/// The trip as it is stored on the server: one JSON object with everything needed to rebuild the
/// trip on another phone (the base pack, the edits overlay with its journeys, the home zone) and
/// the time each overlay piece was last changed (for conflicts).
///
/// Never in it: the private vault and private notes (door codes). They live in this phone's
/// Keychain only.
struct SyncedState: Codable, Sendable, Equatable {
    var schema: Int = 1
    var pack: Pack
    var edits: Edits
    var homeZone: String
    /// `EditKey.description` to the time that piece last changed on any phone.
    var stamps: [String: Date] = [:]

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Pack and overlay only, as canonical JSON: two states with the same content give the same bytes.
    var contentData: Data {
        struct Content: Encodable { var pack: Pack; var edits: Edits }
        return (try? Self.encoder.encode(Content(pack: pack, edits: edits))) ?? Data()
    }
}

/// What this phone remembers about syncing its trip (`User/sync.json`). Removed with the trip.
struct SyncRecord: Codable, Sendable, Equatable {
    /// The account the trip is synced to. Another account starts over.
    var userId: String
    var tripId: String
    /// The server version both sides last agreed on; nil before the first upload.
    var version: Int?
    var lastSyncedAt: Date?
    /// Change times of this phone's overlay pieces (merged with the server's on every sync).
    var stamps: [String: Date] = [:]
    /// Documents already on the server: document id to SHA-256.
    var uploadedDocs: [String: String] = [:]
}

/// The sync files next to the trip, in `User/` (so resetting the trip removes them).
struct SyncFiles {
    let files: TripFiles

    var recordFile: URL { files.userDirectory.appendingPathComponent("sync.json") }
    /// The state both sides last agreed on: the common ancestor for the next merge.
    var baseFile: URL { files.userDirectory.appendingPathComponent("sync-base.json") }

    func readRecord() -> SyncRecord? {
        guard let data = try? Data(contentsOf: recordFile) else { return nil }
        return try? SyncedState.decoder.decode(SyncRecord.self, from: data)
    }

    func writeRecord(_ record: SyncRecord) {
        try? FileManager.default.createDirectory(at: files.userDirectory, withIntermediateDirectories: true)
        try? SyncedState.encoder.encode(record).write(to: recordFile, options: .atomic)
    }

    func readBase() -> SyncedState? {
        guard let data = try? Data(contentsOf: baseFile) else { return nil }
        return try? SyncedState.decoder.decode(SyncedState.self, from: data)
    }

    func writeBase(_ state: SyncedState) {
        try? FileManager.default.createDirectory(at: files.userDirectory, withIntermediateDirectories: true)
        try? SyncedState.encoder.encode(state).write(to: baseFile, options: .atomic)
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: recordFile)
        try? FileManager.default.removeItem(at: baseFile)
    }
}
