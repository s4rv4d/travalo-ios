import Foundation
import TripCore

struct ImportSummary: Equatable {
    var flights = 0
    var stays = 0
    var activities = 0
    var transports = 0
    var others = 0
    var updated = 0
    var itineraryItems = 0
    var firstDay: CalendarDate?
    var lastDay: CalendarDate?
    var addedBookings: Int { flights + stays + activities + transports + others }
}

struct ImportOutcome {
    var base: Pack
    var edits: Edits
    var summary: ImportSummary
}

struct ImportFailure: Error, CustomStringConvertible {
    var description: String
}

/// The pure part of importing: given the current pack and overlay plus accepted drafts, produce the
/// new pack (days, documents, places) and the new overlay (bookings and items). Nothing is written here.
@MainActor
enum TripImporter {
    static let maxDays = 366

    static func run(
        drafts: [DraftBooking], days draftDays: [DraftDay], documents: [Document],
        base: Pack?, edits: Edits, title: String, homeZone: String, today: CalendarDate,
        plannedRange: (first: CalendarDate, last: CalendarDate)? = nil
    ) throws(ImportFailure) -> ImportOutcome {
        let existingTrip = base.map { apply(edits, to: $0) }
        let accepted = drafts.filter(\.accepted)
        let places = PlaceBook(existing: base?.places ?? [])

        // 1. Build every accepted booking.
        /// `fills`: the planned ride (not bought yet, see `Booking.isPlannedRide`) a new ticket for
        /// the same hop on the same day takes the place of, instead of being added as another ride.
        struct Entry { var draft: DraftBooking; var built: BuiltBooking; var existing: Booking?; var fills: String? = nil }
        var entries: [Entry] = []
        var allProblems: [String] = []
        for draft in accepted {
            let existing = draft.existingId.flatMap { existingTrip?.bookings[$0] }
            let newId = "bk-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            switch BookingBuilder.build(draft, existing: existing, homeZone: homeZone, places: places, bookingId: newId, documentId: draft.sourceDocId) {
            case .success(var built):
                // Values still to check stay on a new booking as its "needs a check" marker.
                if existing == nil { built.booking.review = DraftFactory.review(of: draft, documentId: draft.sourceDocId) }
                var fills: String?
                if existing == nil, let trip = existingTrip, !built.booking.isPlannedRide {
                    let created = Dictionary(places.created.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                    fills = PlannedRides.plannedRide(absorbedBy: built.booking, in: trip, placeName: { created[$0] })?.id
                    if fills != nil, entries.contains(where: { $0.fills == fills }) { fills = nil }
                }
                entries.append(Entry(draft: draft, built: built, existing: existing, fills: fills))
            case .failure(let failure): allProblems.append(draft.title + ": " + failure.problems.joined(separator: " "))
            }
        }
        if !allProblems.isEmpty { throw ImportFailure(description: allProblems.joined(separator: "\n")) }

        // 2. Itinerary days that are included.
        let includedDays = draftDays.compactMap { day -> DraftDay? in
            var copy = day
            copy.items = day.items.filter(\.include)
            return copy.items.isEmpty && !day.items.isEmpty ? nil : copy
        }

        // 2b. Itinerary lines that describe a booking become its steps. Bookings that update a pack
        // booking cannot carry steps, so they are not candidates.
        let ownerIds = existingTrip?.ownerBookingIds ?? []
        var candidates: [ItineraryFolder.Candidate] = entries
            .filter { $0.existing == nil || ownerIds.contains($0.existing!.id) }
            .map { .init(key: $0.built.booking.id, booking: $0.built.booking) }
        for booking in edits.addedBookings where !candidates.contains(where: { $0.key == booking.id }) {
            candidates.append(.init(key: booking.id, booking: booking))
        }
        let folded = ItineraryFolder.assign(days: includedDays, candidates: candidates)
        var foldedSteps: [String: [BookingStep]] = [:]
        for day in includedDays {
            for item in day.items {
                guard let key = folded[item.id], let candidate = candidates.first(where: { $0.key == key }) else { continue }
                foldedSteps[key, default: []].append(ItineraryFolder.step(for: item, on: day.date, booking: candidate.booking))
            }
        }
        for index in entries.indices {
            let id = entries[index].built.booking.id
            if let steps = foldedSteps[id] { entries[index].built.booking = entries[index].built.booking.addingSteps(steps) }
        }

        // 3. Date range.
        var dates: [CalendarDate] = []
        for entry in entries {
            for (_, day) in entry.built.items { dates.append(day) }
            for anchor in entry.built.booking.anchors { dates.append(anchor.time.day) }
            if case .stay(let s) = entry.built.booking.details { dates.append(s.checkIn.day); dates.append(s.checkOut.day) }
        }
        for day in includedDays { dates.append(day.date) }

        let currentDays = base?.trip.days ?? []
        let hasContent = !(base?.items.isEmpty ?? true) || !(base?.bookings.isEmpty ?? true)
            || !edits.addedItems.isEmpty || !edits.addedBookings.isEmpty
        let rebuildAll = base == nil || !hasContent
        if rebuildAll, let plannedRange, plannedRange.first <= plannedRange.last {
            dates.append(plannedRange.first); dates.append(plannedRange.last)
        }
        var first: CalendarDate
        var last: CalendarDate
        if let lo = dates.min(), let hi = dates.max() {
            first = lo; last = hi
        } else {
            first = today; last = today.adding(days: 6)
        }
        if !rebuildAll, let firstExisting = currentDays.first?.date, let lastExisting = currentDays.last?.date {
            first = min(first, firstExisting); last = max(last, lastExisting)
        }
        let span = first.days(until: last) + 1
        if span > maxDays {
            throw ImportFailure(description: "These dates span \(span) days (\(first.displayText) to \(last.displayText)). Check the years and dates before adding.")
        }

        // 4. Day list.
        var existingByDate: [CalendarDate: Day] = [:]
        if !rebuildAll { for day in currentDays { existingByDate[day.date] = day } }
        var newDates: Set<CalendarDate> = []
        var dayList: [Day] = []
        var cursor = first
        while cursor <= last {
            if let day = existingByDate[cursor] {
                dayList.append(day)
            } else {
                dayList.append(Day(id: "d-\(cursor)", date: cursor, city: "", zone: homeZone))
                newDates.insert(cursor)
            }
            cursor = cursor.adding(days: 1)
        }

        // 5. City and zone from stays, flights and the itinerary.
        var stays: [(from: CalendarDate, to: CalendarDate, zone: String)] = []
        var arrivals: [(date: CalendarDate, city: String, zone: String)] = []
        var allBookings: [Booking] = rebuildAll ? [] : Array((existingTrip?.bookings ?? [:]).values)
        allBookings.removeAll { b in entries.contains { $0.existing?.id == b.id } }
        allBookings.append(contentsOf: entries.map(\.built.booking))
        for booking in allBookings {
            switch booking.details {
            case .stay(let s): stays.append((s.checkIn.day, s.checkOut.day, s.checkIn.zone))
            case .flight(let f): arrivals.append((f.scheduledArrive.day, f.to.city, f.scheduledArrive.zone))
            default: break
            }
        }
        var itineraryCity: [CalendarDate: String] = [:]
        for day in includedDays where !day.city.trimmingCharacters(in: .whitespaces).isEmpty { itineraryCity[day.date] = day.city }
        for index in dayList.indices {
            let date = dayList[index].date
            let isNew = newDates.contains(date)
            let lastArrival = arrivals.filter { $0.date <= date }.max { $0.date < $1.date }
            let covering = stays.first { $0.from <= date && date < $0.to }
            if let city = itineraryCity[date], dayList[index].city.isEmpty { dayList[index].city = city }
            if dayList[index].city.isEmpty, covering != nil, let city = lastArrival?.city.nonEmpty { dayList[index].city = city }
            if isNew {
                if let covering { dayList[index].zone = covering.zone }
                else if let lastArrival { dayList[index].zone = lastArrival.zone }
            }
        }

        // 6. New pack.
        var pack: Pack
        let existingDocIds = Set(base?.documents.map(\.id) ?? [])
        var newDocs = documents.filter { !existingDocIds.contains($0.id) }
        if var existing = base {
            existing.trip.days = dayList
            pack = existing
        } else {
            pack = Pack(
                name: "trip-" + UUID().uuidString.lowercased(), version: 1, builtAt: Date(),
                trip: Trip(title: title.nonEmpty?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "My trip", days: dayList))
        }
        // A document that updates a pack booking is tied to it through the document's own link.
        for index in newDocs.indices {
            if let entry = entries.first(where: { $0.draft.sourceDocId == newDocs[index].id }),
               let existing = entry.existing, existingTrip?.ownerBookingIds.contains(existing.id) == false {
                newDocs[index].bookingId = existing.id
            }
        }
        pack.documents.append(contentsOf: newDocs)
        pack.places.append(contentsOf: places.created)

        // 7. New overlay.
        var overlay = rebuildAll ? Edits() : edits
        var summary = ImportSummary()
        summary.firstDay = first
        summary.lastDay = last

        func dayId(_ date: CalendarDate) -> String { "d-\(date)" }

        /// Position that keeps a day's items in clock order.
        func insertionIndex(for start: Date?, in day: Day, trip: EffectiveTrip) -> Int? {
            guard let start else { return nil }
            let items = trip.items(on: day)
            for (index, item) in items.enumerated() {
                let itemStart: Date?
                switch item.timing {
                case .fixed(let s, _): itemStart = s.instant
                case .flexible(_, let preferred): itemStart = preferred?.instant
                }
                if let itemStart, itemStart > start { return index }
            }
            return nil
        }

        do {
            for entry in entries {
                let booking = entry.built.booking
                // A ticket for a ride planned but not bought yet fills that ride: one train, with
                // the ticket's times and seat, and the walks to and from it planned again.
                if let planned = entry.fills {
                    summary.updated += 1
                    try overlay.fillPlannedRide(planned, with: booking, base: pack)
                    continue
                }
                if let existing = entry.existing {
                    summary.updated += 1
                    if let index = overlay.addedBookings.firstIndex(where: { $0.id == existing.id }) {
                        for field in BookingTimeField.allCases where booking.supports(field) {
                            if let new = booking.time(field), new != existing.time(field) {
                                try overlay.setBookingTime(new, for: field, ofBooking: existing.id, base: pack)
                            }
                        }
                        var updated = booking
                        updated.review = overlay.addedBookings[index].review
                        overlay.addedBookings[index] = updated
                        // A ride with new times: its station walks are planned again for them.
                        if case .transport = booking.details,
                           booking.time(.depart) != existing.time(.depart) || booking.time(.arrive) != existing.time(.arrive) {
                            overlay.forgetJourneys(aroundRide: existing.id, base: pack)
                        }
                        // A plan whose time was not set takes the time the booking now has.
                        let start: LocalTime? = {
                            switch booking.details {
                            case .transport(let t): return t.depart
                            case .activity(let a): return a.meetAt
                            default: return nil
                            }
                        }()
                        if let start {
                            for added in overlay.addedItems where added.item.bookingId == existing.id && added.item.awaitsTime {
                                try overlay.setTime(ofUntimedPlan: added.item.id, start: start, base: pack)
                            }
                        }
                        // Items standing on a moved time may now belong on another day; so may a
                        // stay's "Go to" (check-in day) and "Leave" (check-out day) steps.
                        for itemIndex in overlay.addedItems.indices where overlay.addedItems[itemIndex].item.bookingId == existing.id {
                            let addedItem = overlay.addedItems[itemIndex].item
                            var targetDay = addedItem.timing.fixedStart?.day
                            if case .stay(let stay) = booking.details, let role = addedItem.stayRole {
                                targetDay = role == .leave ? stay.checkOut.day : stay.checkIn.day
                            }
                            guard let targetDay else { continue }
                            let target = dayId(targetDay)
                            let old = overlay.addedItems[itemIndex].dayId
                            guard target != old else { continue }
                            let itemId = overlay.addedItems[itemIndex].item.id
                            let trip = apply(overlay, to: pack)
                            overlay.addedItems[itemIndex].dayId = target
                            overlay.dayOrder[old] = (trip.day(id: old)?.itemIds ?? []).filter { $0 != itemId }
                            overlay.dayOrder[target] = (trip.day(id: target)?.itemIds ?? []).filter { $0 != itemId } + [itemId]
                        }
                    } else {
                        if booking.status != existing.status {
                            try overlay.setBookingStatus(booking.status, ofBooking: existing.id, base: pack)
                        }
                        for field in BookingTimeField.allCases where booking.supports(field) {
                            if let new = booking.time(field), new != existing.time(field) {
                                try overlay.setBookingTime(new, for: field, ofBooking: existing.id, base: pack)
                            }
                        }
                    }
                } else {
                    switch booking.details {
                    case .flight: summary.flights += 1
                    case .stay: summary.stays += 1
                    case .activity: summary.activities += 1
                    case .transport: summary.transports += 1
                    case .unknown: summary.others += 1
                    }
                    try overlay.addBooking(booking, base: pack)
                    for (item, date) in entry.built.items {
                        let trip = apply(overlay, to: pack)
                        guard let day = trip.day(id: dayId(date)) else { throw EditError.dayNotFound(dayId(date)) }
                        try overlay.addItem(item, toDay: day.id, at: insertionIndex(for: item.timing.fixedStart?.instant, in: day, trip: trip), base: pack)
                        // Clock order counts the untimed stay steps too: a train on a changeover
                        // day goes after "Leave A" and before "Go to B", not after it.
                        if item.timing.isFixed { try overlay.placeTimedItem(item.id, base: pack) }
                    }
                }
            }

            // Steps for owner bookings from earlier imports that this import did not rebuild.
            for (key, steps) in foldedSteps where !entries.contains(where: { $0.built.booking.id == key }) {
                try overlay.addSteps(steps, toBooking: key)
            }

            // Places found on the map for places that already existed.
            for (id, match) in places.locations {
                if let index = pack.places.firstIndex(where: { $0.id == id }) { PlaceBook.locate(&pack.places[index], match) }
            }
            // Stay places are needed before the stay steps can be placed in their days.
            let knownPlaces = Set(pack.places.map(\.id))
            pack.places.append(contentsOf: places.created.filter { !knownPlaces.contains($0.id) })

            var untimedLines: [String] = []
            var addedLines: Set<String> = []
            for day in includedDays {
                for item in day.items where folded[item.id] == nil {
                    let trip = apply(overlay, to: pack)
                    guard let target = trip.day(id: dayId(day.date)) else { continue }
                    let clash = trip.items(on: target).contains { $0.title.lowercased() == item.title.lowercased() }
                    if clash { continue }
                    var preferred: LocalTime?
                    if let p = DraftTime.parse("\(day.date) \(item.time)"), let h = p.hour, let m = p.minute {
                        preferred = target.time(hour: h, minute: m)
                    }
                    var placeId: String?
                    if let name = item.place.nonEmpty { placeId = places.id(name: name, address: nil, zone: target.zone) }
                    let kind = ItemKind(rawValue: item.kind)
                    // A line with a time keeps it. A train or an activity without one is a plan
                    // whose time is not set yet; anything else follows the order of the day.
                    let awaitsTime = preferred == nil && (kind == .transport || kind == .activity || kind == .flight)
                    let planItem = PlanItem(
                        id: "owner-" + UUID().uuidString.lowercased(), kind: kind, title: item.title,
                        placeId: placeId,
                        timing: preferred.map { .fixed(start: $0, end: nil) }
                            ?? (awaitsTime ? UntimedPlans.timing : .flexible(minutes: 60, preferredStart: nil)),
                        timeNotSet: awaitsTime ? true : nil)
                    try overlay.addItem(planItem, toDay: target.id, at: insertionIndex(for: preferred?.instant, in: target, trip: trip), base: pack)
                    if awaitsTime { untimedLines.append(planItem.id) }
                    addedLines.insert(planItem.id)
                    summary.itineraryItems += 1
                }
            }

            // Plans whose time is not set yet (a train booked later) follow the day's last timed
            // item, such as the morning's check-out.
            for item in entries.flatMap({ $0.built.items.map(\.item) }) where item.awaitsTime {
                try overlay.placeUntimedPlan(item.id, base: pack)
            }
            for id in untimedLines { try overlay.placeUntimedPlan(id, base: pack) }

            // Stay steps go where they belong once everything else is in: every "Leave" first in
            // its day, then every "Go to" after the last timed item (and after any "Leave").
            let stayStepIds = entries.flatMap { $0.built.items.map(\.item) }.filter { $0.stayRole != nil }
            for item in stayStepIds where item.stayRole == .leave { try overlay.placeStayStep(item.id, base: pack) }
            for item in stayStepIds where item.stayRole == .goTo { try overlay.placeStayStep(item.id, base: pack) }
            // A stay whose dates moved: its steps were moved to their new days above.
            for entry in entries where entry.existing != nil {
                for added in overlay.addedItems where added.item.bookingId == entry.built.booking.id && added.item.stayRole != nil {
                    try overlay.placeStayStep(added.item.id, base: pack)
                }
            }
            // The ride from the airport ("Transfer to <area>", no time, right after a landing) is
            // the "Go to <stay>" journey: it becomes a step of the stay instead of a row.
            overlay.foldItineraryLines(base: pack, only: addedLines)
        } catch {
            throw ImportFailure(description: TripStore.describe(error))
        }
        // Places created while adding itinerary items.
        let known = Set(pack.places.map(\.id))
        pack.places.append(contentsOf: places.created.filter { !known.contains($0.id) })
        // The train lines of a move between stays (an itinerary printing the same Shinkansen
        // twice, say) become one planned ride between the main stations, or go when a ticket
        // already covers that hop.
        consolidatePlannedRides(base: &pack, edits: &overlay)
        // A journey planned before a ride was added (from the stay before it straight to the
        // place after it) is planned again from the ride's arrival station.
        overlay.dropStaleRideJourneys(base: pack)

        return ImportOutcome(base: pack, edits: overlay, summary: summary)
    }
}
