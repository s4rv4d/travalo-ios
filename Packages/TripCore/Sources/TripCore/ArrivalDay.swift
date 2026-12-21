import Foundation

// The day a flight lands, as a document's itinerary describes it ("Arrive Narita on <flight> 11:55",
// "Transfer to <area>", "Check in 15:00") and as the app shows it: one landing row, then one
// "Go to <stay>" journey from the airport. The itinerary's lines say again what the bookings
// already say, so they fold into them instead of standing as rows of their own:
//
// - a landing (or take-off, or meeting) line is a step of its flight or activity booking;
// - a stay's check-in or check-out line is a step of the stay (a stay is a place, not an
//   appointment: a 15:00 "Check in" row would push "Go to" after it and leave the traveller
//   at the stay's own address, so the journey from the airport was never planned);
// - the ride from the airport ("Transfer to <area>", no time, right after the landing) is the
//   "Go to <stay>" journey itself, so it becomes a step of the stay too.

extension Edits {
    /// Folds itinerary lines (the owner's items with no booking) into the bookings they
    /// describe, then puts the affected days back in order:
    ///
    /// 1. A line with a time (fixed, or a preferred start) that an owner booking accounts for
    ///    (`ItineraryFolding.folds`) becomes that booking's step and is removed.
    /// 2. On the days that lost a line, the "Go to" stay steps are placed again
    ///    (`placeStayStep`), so "Go to" follows the landing instead of a check-in time.
    /// 3. On a day a flight lands, a transport line with no time that follows the landing with
    ///    nothing timed in between is the ride from the airport to the stay whose "Go to" is
    ///    next to it: it becomes a step of that stay and is removed.
    /// 4. On the days that changed, a "Go to" step's stored journey that the person neither
    ///    changed nor started is forgotten, so it is planned again from where the traveller now
    ///    comes from (the airport, for a landing day).
    ///
    /// `only` limits the lines that may fold (an import passes the lines it just added); nil lets
    /// every owner line fold (the one-time clean-up of a stored trip). Returns true when anything
    /// changed; a second run changes nothing.
    @discardableResult
    public mutating func foldItineraryLines(base: Pack, only: Set<String>? = nil) -> Bool {
        var changedDays: Set<String> = []
        var trip = apply(self, to: base)

        func isLine(_ item: PlanItem) -> Bool {
            item.bookingId == nil && item.stayRole == nil && (only?.contains(item.id) ?? true)
                && addedItems.contains { $0.item.id == item.id }
        }
        func placeName(_ item: PlanItem) -> String? { trip.place(for: item)?.name }
        func printedTime(_ item: PlanItem) -> LocalTime? {
            switch item.timing {
            case .fixed(let start, _): return start
            case .flexible(_, let preferred): return preferred
            }
        }
        /// A transport line with no time: no fixed start and no preferred start.
        func isAirportRide(_ item: PlanItem) -> Bool {
            isLine(item) && item.kind == .transport && printedTime(item) == nil
        }
        func remove(_ itemId: String) {
            if let day = trip.day(containing: itemId) { changedDays.insert(day.id) }
            try? deleteItem(itemId, base: base)
            journeys[itemId] = nil
            stepStatuses[itemId] = nil
        }

        // 1. Timed lines that a booking accounts for.
        for added in addedItems {
            let item = added.item
            guard isLine(item), let time = printedTime(item) else { continue }
            // A stay's own check-in or check-out line wins over a flight it happens during.
            let matches = addedBookings.filter {
                $0.status != .cancelled && ItineraryFolding.folds(time, title: item.title, kind: item.kind.rawValue, into: $0)
            }
            guard let booking = matches.first(where: { $0.type == .stay }) ?? matches.first else { continue }
            try? addSteps([BookingStep(time: time, title: item.title, place: placeName(item))], toBooking: booking.id)
            remove(item.id)
        }

        // 2. "Go to" where it belongs on the days that lost a line.
        func placeGoToSteps() {
            trip = apply(self, to: base)
            for dayId in changedDays.sorted() {
                guard let day = trip.day(id: dayId) else { continue }
                for item in trip.items(on: day) where trip.stayRole(of: item) == .goTo {
                    try? placeStayStep(item.id, base: base)
                }
            }
            trip = apply(self, to: base)
        }
        placeGoToSteps()

        // 3. The ride from the airport to the stay.
        var folded = false
        for day in trip.days {
            let entries = schedule(day, in: trip).entries
            guard let landing = entries.firstIndex(where: { $0.isLanding || $0.anchor == .flightArrival }) else { continue }
            var rides: [PlanItem] = []
            var goTo: ScheduledItem?
            for entry in entries[(landing + 1)...] {
                if entry.isLanding || entry.anchor == .flightArrival {
                    continue  // a second record of the same landing
                } else if entry.stayRole == .goTo, goTo == nil {
                    goTo = entry
                } else if isAirportRide(entry.item) {
                    rides.append(entry.item)
                } else {
                    break
                }
            }
            guard !rides.isEmpty, let goTo, let stayId = goTo.item.bookingId,
                  addedBookings.contains(where: { $0.id == stayId }) else { continue }
            try? addSteps(rides.map { BookingStep(title: $0.title, place: placeName($0)) }, toBooking: stayId)
            for ride in rides { remove(ride.id) }
            folded = true
        }
        if folded { placeGoToSteps() }

        // 4. A journey planned from where the traveller no longer comes from.
        for dayId in changedDays.sorted() {
            guard let day = trip.day(id: dayId) else { continue }
            for item in trip.items(on: day) where trip.stayRole(of: item) == .goTo {
                guard let journey = journeys[item.id], !journey.hasOwnerLegs,
                      !journey.legs.contains(where: { $0.isActive || $0.isDone }) else { continue }
                journeys[item.id] = nil
            }
        }
        return !changedDays.isEmpty
    }
}
