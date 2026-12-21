import Foundation

/// One-time clean-up of flights that were stored twice, before the server normalised flight
/// numbers ("EK 0418" and "EK418" on the same day). New imports are caught by
/// `DuplicateBookings`; this merges the copies already in a trip.
///
/// Two flight bookings are the same flight when they share a normalised flight number
/// (`DuplicateBookings.normalizedFlightNumber`: airline code plus number without leading zeros)
/// and depart on the same local date, and their airport codes do not contradict each other.
/// Cancelled bookings are left alone.
///
/// The survivor is the first of: a pack booking (it cannot be removed), one without a "needs a
/// check" marker, the one with more filled fields, the one whose number is already in canonical
/// form, then the smaller id. Every device that runs this on the same trip therefore keeps the
/// same booking and produces the same result, so sync merges two clean-ups into one.
///
/// The survivor keeps its own values. Where it has none, it takes the dropped booking's seat,
/// cabin, baggage, terminals, airport codes and cities, estimated times, reference, provider,
/// documents and steps. Only owner bookings (`addedBookings`) are ever dropped or filled.
///
/// Things that stood on the dropped booking move to the survivor:
/// - its plan items: the flight item that duplicates the survivor's is dropped (its notes, its
///   journey, its status and its place in a day's order move to the survivor's item when that
///   has none); any other item is re-pointed with `bookingId`;
/// - documents (`Document.bookingId`);
/// - the landing row's status and journey (`landing:<booking id>`);
/// - the review marker's fields, merged by key.
///
/// Running it again changes nothing.
public enum FlightDeduplication {
    public struct Outcome: Sendable {
        public var pack: Pack
        public var edits: Edits
        /// Dropped booking id to the id of the booking it was merged into.
        public var merged: [String: String]
        public var packChanged: Bool
        public var editsChanged: Bool
    }

    /// "EK418|2026-11-21": the normalised number and the local departure date. Nil for a
    /// booking that is not a flight.
    public static func key(for booking: Booking) -> String? {
        guard case .flight(let flight) = booking.details else { return nil }
        return DuplicateBookings.normalizedFlightNumber(flight.number) + "|" + "\(flight.scheduledDepart.day)"
    }

    /// The merged trip, or nil when there is nothing to merge.
    public static func run(pack: Pack, edits: Edits) -> Outcome? {
        let candidates = candidates(pack: pack, edits: edits)
        var groups: [String: [Candidate]] = [:]
        for candidate in candidates {
            guard candidate.booking.status != .cancelled, let key = key(for: candidate.booking) else { continue }
            groups[key, default: []].append(candidate)
        }
        var plan: [(survivor: Candidate, dropped: Candidate)] = []
        for key in groups.keys.sorted() {
            guard let group = groups[key], group.count > 1 else { continue }
            var survivors: [Candidate] = []
            for candidate in group.sorted(by: Candidate.preferred) {
                if candidate.isOwner, let survivor = survivors.first(where: { compatible($0.booking, candidate.booking) }) {
                    plan.append((survivor, candidate))
                } else {
                    survivors.append(candidate)
                }
            }
        }
        guard !plan.isEmpty else { return nil }

        var newPack = pack
        var newEdits = edits
        var merged: [String: String] = [:]
        for (survivor, dropped) in plan {
            merge(dropped: dropped.booking, into: survivor, pack: &newPack, edits: &newEdits)
            merged[dropped.booking.id] = survivor.booking.id
        }
        return Outcome(pack: newPack, edits: newEdits, merged: merged,
                       packChanged: newPack != pack, editsChanged: newEdits != edits)
    }

    // MARK: Candidates

    struct Candidate {
        var booking: Booking
        var isOwner: Bool

        /// Survivor order: pack bookings, then no pending check, then the richer, then a canonical
        /// number, then the smaller id.
        static func preferred(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.isOwner != b.isOwner { return !a.isOwner }
            let aClean = a.booking.review == nil, bClean = b.booking.review == nil
            if aClean != bClean { return aClean }
            let aScore = richness(of: a.booking), bScore = richness(of: b.booking)
            if aScore != bScore { return aScore > bScore }
            let aCanonical = isCanonical(a.booking), bCanonical = isCanonical(b.booking)
            if aCanonical != bCanonical { return aCanonical }
            return a.booking.id < b.booking.id
        }
    }

    private static func candidates(pack: Pack, edits: Edits) -> [Candidate] {
        var result: [Candidate] = pack.bookings.map { booking in
            Candidate(booking: edits.bookings[booking.id]?.applied(to: booking) ?? booking, isOwner: false)
        }
        result += edits.addedBookings.map { Candidate(booking: $0, isOwner: true) }
        return result
    }

    private static func isCanonical(_ booking: Booking) -> Bool {
        guard case .flight(let f) = booking.details else { return false }
        return f.number == DuplicateBookings.normalizedFlightNumber(f.number)
    }

    private static func filled(_ text: String?) -> Bool {
        !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private static func richness(of booking: Booking) -> Int {
        guard case .flight(let f) = booking.details else { return 0 }
        var score = booking.documentIds.count + booking.steps.count
        for text in [booking.provider, booking.reference, f.seat, f.cabin, f.baggage,
                     f.from.iata, f.from.city, f.from.terminal, f.to.iata, f.to.city, f.to.terminal]
        where filled(text) { score += 1 }
        if f.estimatedDepart != nil { score += 1 }
        if f.estimatedArrive != nil { score += 1 }
        return score
    }

    /// Same flight unless both name different airports for the same end.
    private static func compatible(_ a: Booking, _ b: Booking) -> Bool {
        guard case .flight(let x) = a.details, case .flight(let y) = b.details else { return false }
        func agree(_ p: String, _ q: String) -> Bool { p.isEmpty || q.isEmpty || p.uppercased() == q.uppercased() }
        return agree(x.from.iata, y.from.iata) && agree(x.to.iata, y.to.iata)
    }

    // MARK: Merging one pair

    private static func merge(dropped: Booking, into survivor: Candidate, pack: inout Pack, edits: inout Edits) {
        let survivorId = survivor.booking.id
        let droppedId = dropped.id

        // 1. Fill the survivor's empty fields (an owner booking only; a pack booking is read-only).
        if survivor.isOwner, let index = edits.addedBookings.firstIndex(where: { $0.id == survivorId }) {
            edits.addedBookings[index] = filling(edits.addedBookings[index], from: dropped)
        }
        edits.addedBookings.removeAll { $0.id == droppedId }

        // 2. Documents.
        for index in pack.documents.indices where pack.documents[index].bookingId == droppedId {
            pack.documents[index].bookingId = survivorId
        }

        // 3. Plan items.
        let survivorItem = flightItemId(of: survivorId, pack: pack, edits: edits)
        var droppedItemIds: Set<String> = []
        for added in edits.addedItems where added.item.bookingId == droppedId {
            droppedItemIds.insert(added.item.id)
        }
        for item in pack.items where item.bookingId == droppedId { droppedItemIds.insert(item.id) }
        let droppedFlightItem = flightItemId(of: droppedId, pack: pack, edits: edits)

        for id in droppedItemIds.sorted() {
            if id == droppedFlightItem, let survivorItem {
                carryOver(from: id, to: survivorItem, pack: pack, edits: &edits)
                removeItem(id, pack: &pack, edits: &edits)
            } else {
                for index in edits.addedItems.indices where edits.addedItems[index].item.id == id {
                    edits.addedItems[index].item.bookingId = survivorId
                }
                for index in pack.items.indices where pack.items[index].id == id {
                    pack.items[index].bookingId = survivorId
                }
            }
        }

        // 4. The landing row, which stands for the booking and has no item of its own.
        let droppedLanding = LandingRow.itemId(forBooking: droppedId)
        let survivorLanding = LandingRow.itemId(forBooking: survivorId)
        moveStatus(from: droppedLanding, to: survivorLanding, edits: &edits)
        moveJourney(from: droppedLanding, to: survivorLanding, edits: &edits)
        for (dayId, order) in edits.dayOrder where order.contains(droppedLanding) {
            edits.dayOrder[dayId] = order.filter { $0 != droppedLanding }
        }
    }

    private static func flightItemId(of bookingId: String, pack: Pack, edits: Edits) -> String? {
        let ids = edits.addedItems.filter { $0.item.bookingId == bookingId && $0.item.kind == .flight }.map(\.item.id)
            + pack.items.filter { $0.bookingId == bookingId && $0.kind == .flight }.map(\.id)
        return ids.min()
    }

    /// Moves what the owner attached to the dropped flight item onto the survivor's item.
    private static func carryOver(from dropped: String, to survivor: String, pack: Pack, edits: inout Edits) {
        // Notes (and a rewritten title of a pack item) written on the dropped item.
        let droppedItem = edits.addedItems.first { $0.item.id == dropped }?.item
            ?? pack.items.first { $0.id == dropped }
        let droppedNotes = filled(edits.items[dropped]?.notes) ? edits.items[dropped]?.notes : droppedItem?.notes
        if filled(droppedNotes), let notes = droppedNotes {
            if let index = edits.addedItems.firstIndex(where: { $0.item.id == survivor }) {
                if !filled(edits.addedItems[index].item.notes) { edits.addedItems[index].item.notes = notes }
            } else if !filled(edits.items[survivor]?.notes) {
                var edit = edits.items[survivor] ?? ItemEdit(snapshot: pack.items.first { $0.id == survivor })
                edit.notes = notes
                edits.items[survivor] = edit
            }
        }
        if let title = edits.items[dropped]?.title, edits.items[survivor]?.title == nil,
           edits.addedItems.firstIndex(where: { $0.item.id == survivor }) == nil {
            var edit = edits.items[survivor] ?? ItemEdit(snapshot: pack.items.first { $0.id == survivor })
            edit.title = title
            edits.items[survivor] = edit
        }
        moveStatus(from: dropped, to: survivor, edits: &edits)
        moveJourney(from: dropped, to: survivor, edits: &edits)
    }

    private static func removeItem(_ id: String, pack: inout Pack, edits: inout Edits) {
        edits.addedItems.removeAll { $0.item.id == id }
        pack.items.removeAll { $0.id == id }
        edits.items[id] = nil
        edits.deletedItemIds.removeAll { $0 == id }
        for (dayId, order) in edits.dayOrder where order.contains(id) {
            edits.dayOrder[dayId] = order.filter { $0 != id }
        }
        edits.journeys[id] = nil
        edits.stepStatuses[id] = nil
    }

    /// The dropped step's status goes to the survivor's step when that has none.
    private static func moveStatus(from dropped: String, to survivor: String, edits: inout Edits) {
        guard let status = edits.stepStatuses[dropped] else { return }
        if edits.stepStatuses[survivor] == nil { edits.stepStatuses[survivor] = status }
        edits.stepStatuses[dropped] = nil
    }

    /// The dropped step's journey goes to the survivor's step when that has none, or when it holds
    /// more of the owner's work (their own legs, progress, then more legs).
    private static func moveJourney(from dropped: String, to survivor: String, edits: inout Edits) {
        guard let journey = edits.journeys[dropped] else { return }
        func weight(_ j: Journey) -> [Int] {
            [j.hasOwnerLegs ? 1 : 0, j.legs.contains { $0.status != .upcoming } ? 1 : 0, j.legs.count]
        }
        if let kept = edits.journeys[survivor] {
            if weight(kept).lexicographicallyPrecedes(weight(journey)) { edits.journeys[survivor] = journey }
        } else {
            edits.journeys[survivor] = journey
        }
        edits.journeys[dropped] = nil
    }

    // MARK: Filling

    private static func filling(_ booking: Booking, from other: Booking) -> Booking {
        var result = booking
        var gained = false
        if !filled(result.provider), filled(other.provider) { result.provider = other.provider; gained = true }
        if !filled(result.reference), filled(other.reference) { result.reference = other.reference; gained = true }
        for id in other.documentIds where !result.documentIds.contains(id) {
            result.documentIds.append(id); gained = true
        }
        if !other.steps.isEmpty { result = result.addingSteps(other.steps) }
        if case .flight(var f) = result.details, case .flight(let o) = other.details {
            func fill(_ target: inout String, _ source: String) {
                if !filled(target), filled(source) { target = source; gained = true }
            }
            func fillOptional(_ target: inout String?, _ source: String?) {
                if !filled(target), filled(source) { target = source; gained = true }
            }
            fill(&f.from.iata, o.from.iata); fill(&f.from.city, o.from.city); fillOptional(&f.from.terminal, o.from.terminal)
            fill(&f.to.iata, o.to.iata); fill(&f.to.city, o.to.city); fillOptional(&f.to.terminal, o.to.terminal)
            fillOptional(&f.seat, o.seat); fillOptional(&f.cabin, o.cabin); fillOptional(&f.baggage, o.baggage)
            if f.estimatedDepart == nil, let v = o.estimatedDepart { f.estimatedDepart = v; gained = true }
            if f.estimatedArrive == nil, let v = o.estimatedArrive { f.estimatedArrive = v; gained = true }
            result.details = .flight(f)
        }
        // A marker travels with the values it is about: merged by key, the survivor's note first.
        if let otherReview = other.review, gained || result.review != nil {
            var review = result.review ?? BookingReview(fields: [], documentId: otherReview.documentId)
            for field in otherReview.fields where review.field(field.key) == nil { review.fields.append(field) }
            if !review.fields.isEmpty { result.review = review }
        }
        return result
    }
}
