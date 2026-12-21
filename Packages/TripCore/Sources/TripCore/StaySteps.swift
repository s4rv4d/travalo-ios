import Foundation

// A stay is a place, not an appointment. Its check-in and check-out times stay on the booking as
// information, but on the timeline the stay is two untimed steps that take no time on the clock:
// "Go to <stay>" after the last timed item of the arrival day, and "Leave <stay>" at the start of
// the departure day. Neither gets a leave-by, a countdown, a reminder or a conflict.

// MARK: - Reading the role of an item

extension EffectiveTrip {
    /// The stay role of an item: the one it carries, else (for items made before stays became
    /// untimed, such as a pack's "Check in" item) the role its booking time implies: the
    /// check-in moment reads as `goTo`, the check-out moment as `leave`. Nil for everything else,
    /// and for a role string this build does not know.
    public func stayRole(of item: PlanItem) -> StayRole? {
        if let role = item.stayRole { return role.isUnknown ? nil : role }
        switch anchor(of: item) {
        case .stayCheckIn?: return .goTo
        case .stayCheckOut?: return .leave
        default: return nil
        }
    }

    /// True for a stay step: it takes no time and never drives the clock.
    public func isUntimedStayStep(_ item: PlanItem) -> Bool {
        stayRole(of: item) != nil
    }

    /// The place of a stay booking: the place of its "Go to" step, else of any item linked to it.
    public func stayPlace(forBooking bookingId: String) -> Place? {
        let linked = items.keys.sorted().compactMap { items[$0] }.filter { $0.bookingId == bookingId && $0.placeId != nil }
        let preferred = linked.first { stayRole(of: $0) == .goTo } ?? linked.first
        return preferred.flatMap { place(for: $0) }
    }

    /// The items standing for a stay booking, "Go to" first.
    public func staySteps(forBooking bookingId: String) -> [PlanItem] {
        items.keys.sorted().compactMap { items[$0] }
            .filter { $0.bookingId == bookingId && stayRole(of: $0) != nil }
            .sorted { (stayRole(of: $0) == .goTo ? 0 : 1) < (stayRole(of: $1) == .goTo ? 0 : 1) }
    }
}

// MARK: - Building stay steps

public enum StaySteps {
    public static func goToTitle(_ name: String) -> String { "Go to " + name }
    public static func leaveTitle(_ name: String) -> String { "Leave " + name }

    public static func title(for role: StayRole, name: String) -> String {
        role == .leave ? leaveTitle(name) : goToTitle(name)
    }

    /// The id of the place made for a stay that has none. Derived from the booking id, so the
    /// migration can run again without creating a second place.
    public static func placeId(forBooking bookingId: String) -> String { "pl-stay-" + bookingId }

    /// A place for a stay, without coordinates (the app looks them up).
    public static func place(id: String, for stay: StayDetails) -> Place {
        Place(
            id: id, name: stay.name, zone: stay.checkIn.zone,
            address: stay.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : stay.address,
            addressJapanese: stay.addressJapanese)
    }

    /// The two untimed steps for a stay: "Go to" on the check-in day and "Leave" on the check-out
    /// day (none when both fall on the same day, which a valid stay never does).
    public static func items(
        for bookingId: String, stay: StayDetails, placeId: String, goToId: String, leaveId: String
    ) -> [(item: PlanItem, day: CalendarDate)] {
        let untimed = Timing.flexible(minutes: 0, preferredStart: nil)
        var result: [(PlanItem, CalendarDate)] = [(
            PlanItem(id: goToId, kind: .stay, title: goToTitle(stay.name), placeId: placeId, bookingId: bookingId,
                     timing: untimed, stayRole: .goTo),
            stay.checkIn.day)]
        if stay.checkOut.day != stay.checkIn.day {
            result.append((
                PlanItem(id: leaveId, kind: .stay, title: leaveTitle(stay.name), placeId: placeId, bookingId: bookingId,
                         timing: untimed, stayRole: .leave),
                stay.checkOut.day))
        }
        return result
    }

    /// Where a stay step belongs in its day's order (`order` is the day without the step):
    /// "Leave" first; "Go to" right after the last timed item (or plan whose time is not set
    /// yet) and after any "Leave" step, so a changeover day reads "Leave A, Go to B".
    public static func index(for role: StayRole, in order: [String], trip: EffectiveTrip) -> Int {
        guard role == .goTo else { return 0 }
        var index = 0
        for (position, id) in order.enumerated() {
            guard let item = trip.items[id] else { continue }
            let isLeave = trip.stayRole(of: item) == .leave
            // A plan whose time is not set yet (the train to the stay) also comes before "Go to".
            let isTimed = (item.timing.isFixed || item.awaitsTime) && trip.stayRole(of: item) == nil
                && trip.booking(for: item)?.status != .cancelled
            if isLeave || isTimed { index = position + 1 }
        }
        return index
    }
}

extension Edits {
    /// Moves a stay step to where it belongs in its day (see `StaySteps.index(for:in:trip:)`).
    /// Does nothing for an item that is not a stay step.
    public mutating func placeStayStep(_ itemId: String, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        guard let role = trip.stayRole(of: item), let day = trip.day(containing: itemId) else { return }
        var order = day.itemIds.filter { $0 != itemId }
        order.insert(itemId, at: StaySteps.index(for: role, in: order, trip: trip))
        if order != day.itemIds { try setOrder(order, forDay: day.id, base: base) }
    }
}

// MARK: - Migration of trips imported before stays became untimed

/// One-time change for trips imported by an older build, where each stay was a fixed
/// "Check in" item at the check-in time and a fixed "Check out" item at the check-out time.
///
/// For every owner stay booking:
/// - the stay gets a place (an existing one its items point at, else a new one named after the
///   stay with its address, id `StaySteps.placeId(forBooking:)`, added to `base.places`);
/// - its check-in item becomes the untimed "Go to <stay>" step, moved to just after the last
///   timed item of that day (and after any "Leave" step);
/// - its check-out item becomes the untimed "Leave <stay>" step, moved to the start of its day.
///
/// The booking itself (with its check-in and check-out times) is not changed. Item ids are kept,
/// so nothing that refers to them breaks. Returns true when anything changed; a second run
/// changes nothing.
@discardableResult
public func migrateStaySteps(base: inout Pack, edits: inout Edits) -> Bool {
    var changed = false
    var converted: [(id: String, role: StayRole)] = []
    for booking in edits.addedBookings {
        guard case .stay(let stay) = booking.details else { continue }
        let linked = edits.addedItems.indices.filter { edits.addedItems[$0].item.bookingId == booking.id }
        let legacy = linked.filter {
            let item = edits.addedItems[$0].item
            guard item.stayRole == nil, let start = item.timing.fixedStart else { return false }
            let anchor = booking.anchor(forStart: start)
            return anchor == .stayCheckIn || anchor == .stayCheckOut
        }
        guard !legacy.isEmpty else { continue }

        // The stay's place.
        let existingPlaceId = linked.compactMap { edits.addedItems[$0].item.placeId }
            .first { id in base.places.contains { $0.id == id } }
        let placeId = existingPlaceId ?? StaySteps.placeId(forBooking: booking.id)
        if !base.places.contains(where: { $0.id == placeId }) {
            base.places.append(StaySteps.place(id: placeId, for: stay))
        }

        for index in legacy {
            var item = edits.addedItems[index].item
            let role: StayRole = booking.anchor(forStart: item.timing.fixedStart!) == .stayCheckIn ? .goTo : .leave
            item.title = StaySteps.title(for: role, name: stay.name)
            item.timing = .flexible(minutes: 0, preferredStart: nil)
            item.placeId = item.placeId ?? placeId
            item.stayRole = role
            edits.addedItems[index].item = item
            converted.append((item.id, role))
        }
        changed = true
    }
    // Convert everything first, then place: every "Leave", then every "Go to", so a changeover
    // day reads "Leave A, Go to B" whatever order the bookings were added in.
    for step in converted where step.role == .leave { try? edits.placeStayStep(step.id, base: base) }
    for step in converted where step.role == .goTo { try? edits.placeStayStep(step.id, base: base) }
    return changed
}
