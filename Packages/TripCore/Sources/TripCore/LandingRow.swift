import Foundation

/// The landing of a flight on the day it arrives, shown as a row of its own.
///
/// A flight is listed only on its departure day; for a long-haul flight the next day would start
/// with "Go to <stay>" and say nothing of the landing. `schedule` therefore adds, on the arrival
/// day, a derived row "Land at <airport> · <time>" built from the flight booking. It is not an
/// item of the trip: nothing is stored, nobody can reorder or delete it, and there is no second
/// booking. It is fixed at the booking's arrival time (an arrival: no leave-by, no reminder),
/// comes first on the day (after anything fixed that starts earlier) and so precedes the stay's
/// "Go to" step; the Now engine reads it as the step before "Go to".
///
/// No row is made when the flight lands on the day it departs (its own item shows both times),
/// when the booking is cancelled, when no item of the trip stands on the booking any more (the
/// owner deleted the flight), or when the day already lists an item for that arrival (a pack's
/// "Arrive" item).
public enum LandingRow {
    public static let idPrefix = "landing:"

    public static func itemId(forBooking bookingId: String) -> String { idPrefix + bookingId }

    /// The booking id inside a landing item id; nil for any other id.
    public static func bookingId(fromItemId id: String) -> String? {
        id.hasPrefix(idPrefix) ? String(id.dropFirst(idPrefix.count)) : nil
    }

    /// "Land at NRT · 11:55".
    public static func title(for flight: FlightDetails) -> String {
        "Land at \(flight.to.label) · \(flight.scheduledArrive.timeText)"
    }

    /// The landing rows of a day, in order of landing time.
    public static func rows(for day: Day, in trip: EffectiveTrip) -> [(item: PlanItem, booking: Booking)] {
        var result: [(item: PlanItem, booking: Booking, at: Date)] = []
        let listed = day.itemIds.compactMap { trip.items[$0] }
        for id in trip.bookings.keys.sorted() {
            guard let booking = trip.bookings[id], booking.status != .cancelled,
                  case .flight(let flight) = booking.details,
                  flight.scheduledArrive.day == day.date, flight.scheduledDepart.day != flight.scheduledArrive.day,
                  trip.items.values.contains(where: { $0.bookingId == id }),
                  !listed.contains(where: { $0.bookingId == id && trip.anchor(of: $0) == .flightArrival })
            else { continue }
            let item = PlanItem(
                id: itemId(forBooking: id), kind: .flight, title: title(for: flight), bookingId: id,
                timing: .fixed(start: flight.scheduledArrive, end: nil))
            result.append((item, booking, flight.scheduledArrive.instant))
        }
        return result.sorted { $0.at < $1.at }.map { ($0.item, $0.booking) }
    }

    /// Where a landing row goes in a day's order: first, or after the last fixed item (not a stay
    /// step) that starts before the landing.
    static func index(of landing: PlanItem, in order: [String], trip: EffectiveTrip) -> Int {
        guard let at = landing.timing.fixedStart?.instant else { return 0 }
        var index = 0
        for (position, id) in order.enumerated() {
            guard let item = trip.items[id], trip.stayRole(of: item) == nil,
                  let start = item.timing.fixedStart, start.instant < at else { continue }
            index = position + 1
        }
        return index
    }
}
