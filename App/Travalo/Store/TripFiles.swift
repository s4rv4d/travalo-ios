import Foundation

/// Plain JSON files under Application Support, laid out as docs/ARCHITECTURE.md describes:
/// `Packs/<version>/pack.json`, `User/edits.json` with ten rolling copies in `User/History/`.
struct TripFiles: Sendable {
    let root: URL

    static let historyLimit = 10

    init(root: URL) {
        self.root = root
    }

    /// The app's Application Support folder. Throws when the system cannot provide it.
    static func standard() throws -> TripFiles {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return TripFiles(root: base)
    }

    var packsDirectory: URL { root.appendingPathComponent("Packs", isDirectory: true) }
    var userDirectory: URL { root.appendingPathComponent("User", isDirectory: true) }
    var editsFile: URL { userDirectory.appendingPathComponent("edits.json") }
    var docsDirectory: URL { root.appendingPathComponent("Docs", isDirectory: true) }
    var metaFile: URL { userDirectory.appendingPathComponent("meta.json") }
    var historyDirectory: URL { userDirectory.appendingPathComponent("History", isDirectory: true) }

    // MARK: Packs

    /// The pack JSON with the highest version number, or nil when no pack is stored.
    func readActivePack() throws -> Data? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: packsDirectory.path) else { return nil }
        let folders = try fm.contentsOfDirectory(at: packsDirectory, includingPropertiesForKeys: nil)
        let versions = folders.compactMap { url -> (Int, URL)? in
            guard let number = Int(url.lastPathComponent) else { return nil }
            let file = url.appendingPathComponent("pack.json")
            return fm.fileExists(atPath: file.path) ? (number, file) : nil
        }
        guard let newest = versions.max(by: { $0.0 < $1.0 }) else { return nil }
        return try Data(contentsOf: newest.1)
    }

    func writePack(_ data: Data, version: Int) throws {
        let folder = packsDirectory.appendingPathComponent(String(version), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("pack.json"), options: .atomic)
    }

    // MARK: Edits

    func readEdits() throws -> Data? {
        guard FileManager.default.fileExists(atPath: editsFile.path) else { return nil }
        return try Data(contentsOf: editsFile)
    }

    /// Atomic write. The file being replaced is first copied into `History/`, keeping the newest ten.
    func writeEdits(_ data: Data) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: editsFile.path) {
            try fm.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let copy = historyDirectory.appendingPathComponent("edits-\(stamp).json")
            if fm.fileExists(atPath: copy.path) { try fm.removeItem(at: copy) }
            try fm.copyItem(at: editsFile, to: copy)
            try pruneHistory()
        }
        try data.write(to: editsFile, options: .atomic)
    }

    private func pruneHistory() throws {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: historyDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for stale in files.dropLast(Self.historyLimit) {
            try fm.removeItem(at: stale)
        }
    }

    // MARK: Meta and documents

    func readMeta() -> TripMeta? {
        guard let data = try? Data(contentsOf: metaFile) else { return nil }
        return try? JSONDecoder().decode(TripMeta.self, from: data)
    }

    func writeMeta(_ meta: TripMeta) throws {
        try FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(meta).write(to: metaFile, options: .atomic)
    }

    func ensureDocsDirectory() throws {
        try FileManager.default.createDirectory(at: docsDirectory, withIntermediateDirectories: true)
    }

    func removeDocs() {
        try? FileManager.default.removeItem(at: docsDirectory)
    }

    // MARK: Reset

    func removeEverything() throws {
        let fm = FileManager.default
        for url in [packsDirectory, userDirectory] where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }
}

/// Facts about the trip that are not part of the pack: the random id the backend files data under,
/// the home time zone, and whether this is the bundled demo.
struct TripMeta: Codable, Sendable, Equatable {
    var tripId: String
    var homeZone: String
    var isDemo: Bool

    /// 32 lowercase hex characters.
    static func newTripId() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}
