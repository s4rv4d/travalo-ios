import Foundation
import TripCore

extension TripStore {
    /// Writes the result of an import: the new base pack and overlay (and, for a brand-new trip,
    /// the trip meta), then reloads. Documents are already in `Docs/`.
    func commitImport(_ outcome: ImportOutcome, newTripMeta: TripMeta?) throws(ImportFailure) {
        guard let files else { throw ImportFailure(description: "The app's storage folder is not available.") }
        do {
            if let newTripMeta {
                try files.removeEverything()
                try files.writeMeta(newTripMeta)
            }
            try files.writePack(try Self.encoder.encode(outcome.base), version: outcome.base.version)
            try files.writeEdits(try Self.encoder.encode(outcome.edits))
        } catch {
            throw ImportFailure(description: Self.describe(error))
        }
        load()
    }

    var isDemo: Bool { meta?.isDemo ?? false }
}
