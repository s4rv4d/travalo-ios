import Foundation

// MARK: - Overlay pieces

/// One mergeable piece of the overlay: a section of `Edits`, the id inside it, and (for item and
/// booking overrides) one field. Written as `section|id|field` in stamp maps.
public struct EditKey: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var section: String
    public var id: String
    public var field: String

    public init(_ section: String, _ id: String, _ field: String = "") {
        self.section = section
        self.id = id
        self.field = field
    }

    public var description: String { "\(section)|\(id)|\(field)" }

    public static func < (a: EditKey, b: EditKey) -> Bool { a.description < b.description }
}

/// Three-way merge of the owner's overlay, for sync.
///
/// The overlay is cut into pieces keyed by `EditKey` (an item override field, a booking status or
/// time, an added item or booking, a deletion, a day's order, a journey, a step status). Each piece
/// is compared with the copy both sides last agreed on (`base`):
/// - changed on one side only: that side's value;
/// - changed on both sides to different values: the side whose stamp for that piece is newer
///   (the local side on a tie or when neither has a stamp);
/// - a day's order that both sides changed: the winner's order, followed by the loser's ids it
///   does not mention, so neither side's additions are lost.
/// Additions on either side are always kept, because they are different pieces.
public enum OverlayMerge {
    /// The overlay as pieces, each a canonical JSON fragment (sorted keys).
    public static func pieces(of edits: Edits) -> [EditKey: Data] {
        var out: [EditKey: Data] = [:]
        guard let root = jsonObject(edits) else { return out }
        func put(_ key: EditKey, _ value: Any) { if let data = canonical(value) { out[key] = data } }

        for (id, value) in root["items"] as? [String: Any] ?? [:] {
            for (field, fieldValue) in value as? [String: Any] ?? [:] { put(EditKey("items", id, field), fieldValue) }
        }
        for (id, value) in root["bookings"] as? [String: Any] ?? [:] {
            let edit = value as? [String: Any] ?? [:]
            if let status = edit["status"] { put(EditKey("bookings", id, "status"), status) }
            for (field, time) in edit["times"] as? [String: Any] ?? [:] { put(EditKey("bookings", id, "times." + field), time) }
        }
        for value in root["addedItems"] as? [Any] ?? [] {
            if let id = ((value as? [String: Any])?["item"] as? [String: Any])?["id"] as? String {
                put(EditKey("addedItems", id), value)
            }
        }
        for value in root["addedBookings"] as? [Any] ?? [] {
            if let id = (value as? [String: Any])?["id"] as? String { put(EditKey("addedBookings", id), value) }
        }
        for id in root["deletedItemIds"] as? [String] ?? [] { put(EditKey("deletedItemIds", id), true) }
        for section in ["dayOrder", "journeys", "stepStatuses", "placePins"] {
            for (id, value) in root[section] as? [String: Any] ?? [:] { put(EditKey(section, id), value) }
        }
        return out
    }

    /// The pieces that differ between two overlays (added, removed or changed).
    public static func changedKeys(from old: Edits, to new: Edits) -> Set<EditKey> {
        let a = pieces(of: old), b = pieces(of: new)
        return Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
    }

    /// Records `date` for every piece that changed between `old` and `new`.
    public static func stamp(_ stamps: inout [String: Date], from old: Edits, to new: Edits, at date: Date) {
        for key in changedKeys(from: old, to: new) { stamps[key.description] = date }
    }

    /// Newest stamp per piece of two stamp maps.
    public static func combine(_ a: [String: Date], _ b: [String: Date]) -> [String: Date] {
        a.merging(b) { max($0, $1) }
    }

    /// Merges `local` and `remote`, both descended from `base`. See the type's documentation.
    public static func merge(
        base: Edits, local: Edits, remote: Edits,
        localStamps: [String: Date] = [:], remoteStamps: [String: Date] = [:]
    ) throws -> Edits {
        let b = pieces(of: base), l = pieces(of: local), r = pieces(of: remote)
        var merged: [EditKey: Data] = [:]
        for key in Set(b.keys).union(l.keys).union(r.keys) {
            let bv = b[key], lv = l[key], rv = r[key]
            let value: Data?
            if lv == rv {
                value = lv
            } else if lv == bv {
                value = rv
            } else if rv == bv {
                value = lv
            } else {
                let localTime = localStamps[key.description] ?? .distantPast
                let remoteTime = remoteStamps[key.description] ?? .distantPast
                let remoteWins = remoteTime > localTime
                var winner = remoteWins ? rv : lv
                let loser = remoteWins ? lv : rv
                if key.section == "dayOrder", let w = winner, let o = loser { winner = unionOrder(w, o) }
                value = winner
            }
            if let value { merged[key] = value }
        }
        return try rebuild(merged, orderFrom: [local, remote])
    }

    // MARK: Helpers

    private static func unionOrder(_ winner: Data, _ loser: Data) -> Data {
        guard let w = try? JSONSerialization.jsonObject(with: winner) as? [String],
              let o = try? JSONSerialization.jsonObject(with: loser) as? [String] else { return winner }
        var seen = Set(w)
        var result = w
        for id in o where seen.insert(id).inserted { result.append(id) }
        return canonical(result) ?? winner
    }

    /// Builds an overlay from pieces. Lists (added items and bookings, deletions) keep the order
    /// they have in the first overlay that holds them.
    private static func rebuild(_ pieces: [EditKey: Data], orderFrom sources: [Edits]) throws -> Edits {
        func value(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        var items: [String: [String: Any]] = [:]
        var bookings: [String: [String: Any]] = [:]
        var dicts: [String: [String: Any]] = ["dayOrder": [:], "journeys": [:], "stepStatuses": [:], "placePins": [:]]
        var lists: [String: [String: Any]] = ["addedItems": [:], "addedBookings": [:]]
        var deleted: Set<String> = []

        for (key, data) in pieces {
            guard let v = value(data) else { continue }
            switch key.section {
            case "items":
                items[key.id, default: [:]][key.field] = v
            case "bookings":
                if key.field == "status" {
                    bookings[key.id, default: [:]]["status"] = v
                } else if key.field.hasPrefix("times.") {
                    var times = bookings[key.id]?["times"] as? [String: Any] ?? [:]
                    times[String(key.field.dropFirst("times.".count))] = v
                    bookings[key.id, default: [:]]["times"] = times
                }
            case "addedItems", "addedBookings":
                lists[key.section]?[key.id] = v
            case "deletedItemIds":
                deleted.insert(key.id)
            default:
                dicts[key.section]?[key.id] = v
            }
        }

        func ordered(_ ids: Set<String>, _ order: (Edits) -> [String]) -> [String] {
            var result: [String] = []
            var seen: Set<String> = []
            for source in sources {
                for id in order(source) where ids.contains(id) && seen.insert(id).inserted { result.append(id) }
            }
            return result + ids.subtracting(seen).sorted()
        }
        let addedItemIds = ordered(Set(lists["addedItems"]!.keys)) { $0.addedItems.map(\.item.id) }
        let addedBookingIds = ordered(Set(lists["addedBookings"]!.keys)) { $0.addedBookings.map(\.id) }
        let deletedIds = ordered(deleted) { $0.deletedItemIds }

        var root: [String: Any] = [
            "schema": Edits.currentSchema,
            "items": items,
            "bookings": bookings,
            "addedItems": addedItemIds.compactMap { lists["addedItems"]![$0] },
            "addedBookings": addedBookingIds.compactMap { lists["addedBookings"]![$0] },
            "deletedItemIds": deletedIds,
        ]
        for (section, dict) in dicts { root[section] = dict }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        return try JSONDecoder().decode(Edits.self, from: data)
    }

    private static func jsonObject<T: Encodable>(_ value: T) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func canonical(_ value: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }
}

// MARK: - Pack merge

/// Three-way merge of the base pack, for sync. A trip made by onboarding owns its pack (imports add
/// days, places and documents to it; place lookups add coordinates), so both phones may change it.
/// Every list is merged entry by entry (by id): an entry changed on one side takes that side's
/// value; changed on both sides, the local one; added on either side, kept; removed on one side and
/// unchanged on the other, removed. Days stay in date order.
public enum PackMerge {
    public static func merge(base: Pack?, local: Pack, remote: Pack) -> Pack {
        if local == remote { return local }
        if let base, local == base { return remote }
        if let base, remote == base { return local }
        var result = remote
        result.trip.title = (base.map { local.trip.title != $0.trip.title } ?? true) ? local.trip.title : remote.trip.title
        result.version = max(local.version, remote.version)
        result.builtAt = max(local.builtAt, remote.builtAt)
        result.trip.days = mergeList(base?.trip.days, local.trip.days, remote.trip.days).sorted { $0.date < $1.date }
        result.items = mergeList(base?.items, local.items, remote.items)
        result.bookings = mergeList(base?.bookings, local.bookings, remote.bookings)
        result.places = mergeList(base?.places, local.places, remote.places)
        result.legs = mergeList(base?.legs, local.legs, remote.legs)
        result.documents = mergeList(base?.documents, local.documents, remote.documents)
        return result
    }

    static func mergeList<T: Identifiable & Equatable>(_ base: [T]?, _ local: [T], _ remote: [T]) -> [T] where T.ID == String {
        let b = Dictionary((base ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let l = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var order: [String] = []
        var seen: Set<String> = []
        for id in remote.map(\.id) + local.map(\.id) where seen.insert(id).inserted { order.append(id) }
        var result: [T] = []
        for id in order {
            let bv = b[id], lv = l[id], rv = r[id]
            let chosen: T?
            if lv == rv { chosen = lv }
            else if lv == bv { chosen = rv }
            else if rv == bv { chosen = lv }
            else { chosen = lv ?? rv }
            if let chosen { result.append(chosen) }
        }
        return result
    }
}
