import Foundation

// A booked ride (a Shinkansen or Fuji Excursion ticket) is a step of the day like a tour: the
// journey before it leads to its boarding station, and the step after it starts at its arrival
// station (the scheduler's `placeAfter`). Two things follow when a ride is added to a day that
// already has journeys, or its stations are found later:
//
// - a journey planned before the ride, from the place before it straight to the place after it
//   (the "Go to <stay B>" journey from stay A, with its own train), no longer starts where the
//   traveller is: it is dropped, so a new one is planned from the arrival station and the day
//   does not show two trains (`staleRideJourneys`);
// - the ride takes its place in clock order among the day's untimed stay steps: after "Leave A",
//   before "Go to B" (`Edits.placeTimedItem`).

extension TransportDetails {
    /// True when a booking's sentence about tickets ("Please exchange this voucher at a JR ticket
    /// office", "Collect your tickets from the machine") asks for it before the ride, and false
    /// when it says there is no need ("No need to exchange: scan the QR code at the gate").
    public static func ticketCollectionIsNeeded(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return false }
        let negations = ["no need", "not need", "not required", "no exchange", "without exchang", "directly at the gate",
                         "straight to the gate", "不要", "必要ありません"]
        if ["no", "none", "n/a", "false"].contains(lower) || negations.contains(where: { lower.contains($0) }) {
            return false
        }
        return true
    }
}

extension EffectiveTrip {
    /// Items whose stored journey no longer fits the day because of a booked ride: the place the
    /// traveller comes from (or, for the ride itself, the station it leads to) is not the stored
    /// journey's, and one of the two is a ride's station. A journey the person has set off on
    /// (a leg active or done) is kept. Sorted. `dayId` limits the search to one day.
    public func staleRideJourneys(onDay dayId: String? = nil) -> [String] {
        let stations = rideStationPlaceIds
        guard !stations.isEmpty, !journeys.isEmpty else { return [] }
        var stale: Set<String> = []
        for day in days where dayId == nil || day.id == dayId {
            let ids = day.itemIds.filter { journeys[$0] != nil }
            guard !ids.isEmpty else { continue }
            for entry in schedule(day, in: self).entries {
                guard let journey = journeys[entry.item.id], !journey.isUnderWay else { continue }
                // Where the journey starts: the place before the step now.
                if case .place(let current)? = entry.origin, let stored = journey.origin.placeId,
                   !stored.hasPrefix("airport:"), stored != current,
                   stations.contains(current) || stations.contains(stored) {
                    stale.insert(entry.item.id)
                    continue
                }
                // Where it leads: a ride's boarding station that changed.
                if let stored = journey.destination.placeId, let now = destinationPlace(of: entry.item)?.id,
                   stored != now, stations.contains(now) || stations.contains(stored) {
                    stale.insert(entry.item.id)
                }
            }
        }
        return stale.sorted()
    }
}

extension Edits {
    /// Sets the platform of a booked ride the owner added (tickets rarely print it; the person
    /// reads it off the departure board). Blank clears it. Throws `.bookingNotFound` for a
    /// booking that is not the owner's or not a ride.
    public mutating func setRidePlatform(_ platform: String?, ofBooking bookingId: String) throws(EditError) {
        guard let index = addedBookings.firstIndex(where: { $0.id == bookingId }),
              case .transport(var ride) = addedBookings[index].details else { throw .bookingNotFound(bookingId) }
        ride.platform = platform?.trimmingCharacters(in: .whitespacesAndNewlines).nonBlank
        addedBookings[index].details = .transport(ride)
    }

    /// Drops the journeys `EffectiveTrip.staleRideJourneys` names, so the app plans them again
    /// from where the traveller now is. Returns their item ids.
    @discardableResult
    public mutating func dropStaleRideJourneys(base: Pack) -> [String] {
        let stale = apply(self, to: base).staleRideJourneys()
        for itemId in stale { removeJourney(ofItem: itemId) }
        return stale
    }

    /// For trips imported before rides were placed among the stay steps: a booked ride that sits
    /// after a "Go to" step of its day (the importer once put a train after "Go to B" when the day
    /// had no other timed item) is moved into clock order with `placeTimedItem`. Safe to run on
    /// every launch: a second run changes nothing. Returns true when anything moved.
    @discardableResult
    public mutating func placeRidesAmongStaySteps(base: Pack) -> Bool {
        let trip = apply(self, to: base)
        var moved = false
        for day in trip.days {
            for (index, id) in day.itemIds.enumerated() {
                guard let item = trip.items[id], item.timing.isFixed, case .transport? = trip.booking(for: item)?.details,
                      day.itemIds[..<index].contains(where: { trip.items[$0].map { trip.stayRole(of: $0) == .goTo } ?? false })
                else { continue }
                let before = apply(self, to: base).day(id: day.id)?.itemIds
                try? placeTimedItem(id, base: base)
                if apply(self, to: base).day(id: day.id)?.itemIds != before { moved = true }
            }
        }
        return moved
    }

    /// Moves a fixed-time item into clock order within its day (after any "Leave" step and every
    /// timed item that starts no later, before the first that starts after it, see
    /// `UntimedPlans.index(forStart:in:trip:)`), then places the day's "Go to" stay steps again,
    /// so a train on a changeover day reads "Leave A, train, Go to B". Does nothing for an item
    /// without a fixed start.
    public mutating func placeTimedItem(_ itemId: String, base: Pack) throws(EditError) {
        var trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        guard let start = item.timing.fixedStart, let day = trip.day(containing: itemId) else { return }
        var order = day.itemIds.filter { $0 != itemId }
        order.insert(itemId, at: UntimedPlans.index(forStart: start, in: order, trip: trip))
        if order != day.itemIds { try setOrder(order, forDay: day.id, base: base) }
        trip = apply(self, to: base)
        for id in order where id != itemId {
            if let other = trip.items[id], trip.stayRole(of: other) == .goTo { try placeStayStep(id, base: base) }
        }
    }
}
