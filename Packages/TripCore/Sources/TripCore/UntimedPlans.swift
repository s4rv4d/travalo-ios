import Foundation

// Plans with a day but no time yet ("4 Dec: train Kyoto to Tokyo", booked later). Such an item
// carries `timeNotSet` and a flexible timing that takes no time (`PlanItem.awaitsTime`). The
// scheduler lists it untimed at its place in the day's order; it gets no countdown, leave-by or
// reminder. Setting its time (and zone) turns it into an ordinary fixed step and, when it stands
// for a transport or activity booking, gives the booking that time too.

public enum UntimedPlans {
    /// The timing of a plan whose time is not set: no length, no preferred start.
    public static let timing = Timing.flexible(minutes: 0, preferredStart: nil)

    /// Where a plan whose time is not set belongs in its day's order (`order` is the day without
    /// it): right after the last timed item, after any "Leave" step and after other plans whose
    /// time is not set, so it follows the morning's check-out and comes before "Go to" the next
    /// stay.
    public static func index(in order: [String], trip: EffectiveTrip) -> Int {
        var index = 0
        for (position, id) in order.enumerated() {
            guard let item = trip.items[id] else { continue }
            let role = trip.stayRole(of: item)
            let counts = role == .leave
                || (role == nil && (item.timing.isFixed || item.awaitsTime)
                    && trip.booking(for: item)?.status != .cancelled)
            if counts { index = position + 1 }
        }
        return index
    }

    /// Where an item that now starts at `start` belongs in its day's order (`order` is the day
    /// without it): after any "Leave" step and every timed item that starts no later, before the
    /// first one that starts after it.
    public static func index(forStart start: LocalTime, in order: [String], trip: EffectiveTrip) -> Int {
        var index = 0
        for (position, id) in order.enumerated() {
            guard let item = trip.items[id] else { continue }
            let role = trip.stayRole(of: item)
            if role == .leave { index = position + 1; continue }
            guard role == nil, let other = item.timing.fixedStart,
                  trip.booking(for: item)?.status != .cancelled else { continue }
            if other.instant <= start.instant { index = position + 1 } else { break }
        }
        return index
    }
}

extension EffectiveTrip {
    /// The items of the trip whose time is not set yet, in day order.
    public var itemsAwaitingTime: [PlanItem] {
        days.flatMap { items(on: $0) }.filter(\.awaitsTime)
    }
}

extension Edits {
    /// Moves a plan whose time is not set to where it belongs in its day (see
    /// `UntimedPlans.index(in:trip:)`). Does nothing for any other item.
    public mutating func placeUntimedPlan(_ itemId: String, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        guard item.awaitsTime, let day = trip.day(containing: itemId) else { return }
        var order = day.itemIds.filter { $0 != itemId }
        order.insert(itemId, at: UntimedPlans.index(in: order, trip: trip))
        if order != day.itemIds { try setOrder(order, forDay: day.id, base: base) }
    }

    /// Gives a plan whose time is not set its time: `start` is the wall time and zone the owner
    /// chose. The item becomes fixed at `start` (ending at its booking's arrival or end, when that
    /// is later); a transport booking it stands for gets `start` as its departure, an activity
    /// booking as its meeting time, so the item is then tied to the booking like any booked step.
    /// The item moves into clock order within its day, and the day's "Go to" stay steps are
    /// placed again. Also works on an item that is already flexible without the flag (it is
    /// simply pinned). Refused with `.bookingFixed` for an item already fixed by a booking.
    public mutating func setTime(ofUntimedPlan itemId: String, start: LocalTime, base: Pack) throws(EditError) {
        var trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        guard !trip.isBookingFixed(item) else { throw .bookingFixed(itemId: itemId) }

        var end: LocalTime?
        if let booking = trip.booking(for: item) {
            switch booking.details {
            case .transport(let transport):
                try setBookingTime(start, for: .depart, ofBooking: booking.id, base: base)
                end = transport.arrive
            case .activity(let activity):
                try setBookingTime(start, for: .meetAt, ofBooking: booking.id, base: base)
                end = activity.endsAt
            default:
                break
            }
        }
        let timing = Timing.fixed(start: start, end: end.flatMap { $0.instant > start.instant ? $0 : nil })
        if let index = addedItems.firstIndex(where: { $0.item.id == itemId }) {
            addedItems[index].item.timing = timing
            addedItems[index].item.timeNotSet = nil
        } else {
            try setTiming(timing, ofItem: itemId, base: base)
        }

        // Clock order within the day, then the day's "Go to" steps where they belong.
        trip = apply(self, to: base)
        guard let day = trip.day(containing: itemId) else { return }
        var order = day.itemIds.filter { $0 != itemId }
        order.insert(itemId, at: UntimedPlans.index(forStart: start, in: order, trip: trip))
        if order != day.itemIds { try setOrder(order, forDay: day.id, base: base) }
        for id in order where id != itemId {
            if let other = trip.items[id], trip.stayRole(of: other) == .goTo { try placeStayStep(id, base: base) }
        }
        // A ride with its time: the walks to its departure station and from its arrival station
        // were planned for no time, so they are planned again.
        if let bookingId = item.bookingId, case .transport? = trip.bookings[bookingId]?.details {
            forgetJourneys(aroundRide: bookingId, base: base)
        }
    }
}
