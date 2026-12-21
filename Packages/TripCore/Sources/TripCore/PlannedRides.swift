import Foundation

// A move between stays in different cities is one train ride: leave stay A, walk or ride to the
// departure station, the train, then from the arrival station to stay B. The day must show that
// OR (when no train is planned) one journey from stay A to stay B, never both.
//
// Trips imported by older builds carry the train as itinerary lines that no booking stands for,
// often twice ("Shinkansen: Tokyo to Osaka" and "Shinkansen Tokyo to Osaka"), each an hour long
// with no place. Such a line has no stations, so "Go to <stay B>" was placed before it and planned
// straight from stay A by local lines, and the train showed again after it.
//
// `consolidatePlannedRides` turns those lines, on a day that moves from one stay to another in
// another city, into one planned ride: an owner transport booking with the main stations (a
// Shinkansen hop uses Shin-Osaka for Osaka), no time yet ("Time not set") and no reference
// (`Booking.isPlannedRide`). The scheduler then leads the journey before it to the departure
// station and starts "Go to <stay B>" at the arrival station, and the stored stay-to-stay journey
// is dropped as stale (`staleRideJourneys`). Lines a booked ticket already covers are removed.
// When the ticket is bought, its details fill the planned ride (`fillPlannedRide`, or an import
// of the ticket, which absorbs it), and the walks to and from the stations are planned again.

extension Booking {
    /// A ride the owner plans but has not bought yet: a transport booking with no reference, no
    /// document and no status. A ticket for the same hop fills it instead of being added again.
    public var isPlannedRide: Bool {
        guard case .transport(let ride) = details, ride.mode != .walk else { return false }
        return status == .unknown && (reference?.nonBlank == nil) && documentIds.isEmpty
    }
}

extension EffectiveTrip {
    /// About how long a planned ride (not bought yet, no arrival time) takes between its stations
    /// (`PlannedRides.estimatedMinutes`). Nil for any other booking, and once the ride has an
    /// arrival time: the ticket's times replace the estimate.
    public func estimatedRideMinutes(of booking: Booking?) -> Int? {
        guard let booking, booking.isPlannedRide, case .transport(let ride) = booking.details, ride.arrive == nil,
              let from = ride.fromPlaceId.flatMap({ places[$0] }), let to = ride.toPlaceId.flatMap({ places[$0] })
        else { return nil }
        return PlannedRides.estimatedMinutes(from: from, to: to)
    }
}

public enum PlannedRides {
    /// Two ends closer than this are not an intercity move (a ride across Tokyo, to an airport).
    public static let minimumMeters = 30_000.0
    /// The furthest a stay may be from the station a ride without that end in its title uses.
    public static let nearestStationMeters = 25_000.0

    /// Stations the Shinkansen stops at (station keys, see `TrainStations.key`).
    static let shinkansenKeys: Set<String> = [
        "tokyo", "shinagawa", "shinyokohama", "odawara", "mishima", "shizuoka", "nagoya", "kyoto", "shinosaka",
        "shinkobe", "himeji", "okayama", "hiroshima", "hakata", "sendai", "nagano", "kanazawa", "ueno",
    ]

    static let rideWords = ["shinkansen", "bullet", "train", "nozomi", "hikari", "kodama", "limited express", "rail",
                            "新幹線", "電車", "特急"]
    static let busWords = ["bus", "バス"]

    /// True when an item reads as a train or bus ride: a transport item, or a title that names one
    /// ("Shinkansen ...", "Train ...", "JR ...", "Bullet train ...").
    public static func looksLikeRide(_ item: PlanItem) -> Bool {
        if item.kind == .transport { return true }
        let title = " " + item.title.lowercased() + " "
        if title.range(of: #"[\s:]jr[\s:]"#, options: .regularExpression) != nil { return true }
        return (rideWords + busWords).contains { title.contains($0) }
    }

    static func isBus(_ title: String) -> Bool {
        let lower = title.lowercased()
        return busWords.contains { lower.contains($0) }
    }

    /// The two ends a ride's title names: "Shinkansen: Tokyo to Osaka" gives Tokyo and Osaka,
    /// "Train back to Tokyo" gives only Tokyo, "Bullet train Osaka → Kyoto" both. Nil when the title
    /// names no destination.
    public static func route(inTitle title: String) -> (from: String?, to: String)? {
        var text = TransitNames.normalizeWidth(title).trimmingCharacters(in: .whitespacesAndNewlines)
        // The kind of ride in front ("Shinkansen:", "Train", "JR", "Bullet train -").
        let prefix = #"^(?i)(?:\s*(?:shinkansen|bullet\s+train|bullet|train|jr|rail|nozomi|hikari|kodama|limited\s+express|express|highway\s+bus|bus|ride|take\s+the|take)\b[\s:：\-–—]*)+"#
        text = text.replacingOccurrences(of: prefix, with: "", options: .regularExpression)
        guard let arrow = text.range(of: #"(?i)(?:^|\s)(?:to|→|->|⇒|＞|>)\s+|\s*(?:→|->|⇒)\s*"#, options: .regularExpression) else {
            return nil
        }
        func clean(_ part: Substring) -> String? {
            var name = String(part)
            // "Osaka, then metro" or "Osaka (Nozomi 21)": the name only.
            if let cut = name.firstIndex(where: { ",;(（/".contains($0) }) { name = String(name[..<cut]) }
            name = name.replacingOccurrences(of: #"(?i)^\s*(?:back|from|the)\b\s*"#, with: "", options: .regularExpression)
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:：.").union(.whitespaces))
            return name.isEmpty ? nil : name
        }
        guard let to = clean(text[arrow.upperBound...]) else { return nil }
        return (clean(text[..<arrow.lowerBound]), to)
    }

    /// The station a ride uses for a place name: the pin table's station, and for a train the
    /// Shinkansen station of a city whose main station the Shinkansen does not stop at ("Osaka"
    /// gives Shin-Osaka). Nil for a name the table does not know.
    public static func station(named name: String, bus: Bool = false) -> TrainStations.Pin? {
        let key = TrainStations.key(name)
        guard !key.isEmpty else { return nil }
        if !bus, !shinkansenKeys.contains(key), let shin = TrainStations.pins.first(where: { $0.keys.contains("shin" + key) }) {
            return shin
        }
        return TrainStations.pins.first { $0.keys.contains(key) }
    }

    /// The Shinkansen station nearest a place, within `nearestStationMeters`.
    public static func nearestShinkansenStation(to coordinate: JourneyCoordinate) -> TrainStations.Pin? {
        TrainStations.pins
            .filter { pin in pin.keys.contains { shinkansenKeys.contains($0) } }
            .map { ($0, $0.coordinate.distance(to: coordinate)) }
            .filter { $0.1 <= nearestStationMeters }
            .min { $0.1 < $1.1 }?.0
    }

    /// A station's city, for telling whether two rides make the same hop: the station key without
    /// a leading "shin" ("Shin-Osaka" and "Osaka" agree).
    public static func cityKey(_ name: String) -> String {
        let key = TrainStations.key(name)
        return key.hasPrefix("shin") && key.count > 6 ? String(key.dropFirst(4)) : key
    }

    /// The planned ride a bought ticket stands for: a planned ride (`Booking.isPlannedRide`) on
    /// the ticket's day between the same two cities. `placeName` names the ticket's station
    /// places (they may not be in the trip yet).
    public static func plannedRide(
        absorbedBy ticket: Booking, in trip: EffectiveTrip, placeName: (String) -> String? = { _ in nil }
    ) -> Booking? {
        guard case .transport(let ride) = ticket.details, ride.mode != .walk,
              let fromId = ride.fromPlaceId, let toId = ride.toPlaceId else { return nil }
        func name(_ id: String) -> String? { placeName(id) ?? trip.places[id]?.name }
        guard let fromName = name(fromId), let toName = name(toId) else { return nil }
        let ticketDay = ride.depart?.day
        for booking in trip.bookings.values.sorted(by: { $0.id < $1.id })
        where booking.id != ticket.id && booking.isPlannedRide {
            guard case .transport(let planned) = booking.details,
                  let plannedFrom = planned.fromPlaceId.flatMap({ trip.places[$0]?.name }),
                  let plannedTo = planned.toPlaceId.flatMap({ trip.places[$0]?.name }),
                  cityKey(plannedFrom) == cityKey(fromName), cityKey(plannedTo) == cityKey(toName) else { continue }
            let plannedDay = planned.depart?.day
                ?? trip.items.values.first { $0.bookingId == booking.id }.flatMap { trip.day(containing: $0.id)?.date }
            guard let ticketDay, let plannedDay, ticketDay == plannedDay else { continue }
            return booking
        }
        return nil
    }

    /// Typical Shinkansen times between the main cities (minutes, either way), by city key.
    static let rideMinutes: [Set<String>: Int] = [
        ["tokyo", "osaka"]: 150, ["tokyo", "kyoto"]: 135, ["kyoto", "osaka"]: 15,
    ]
    /// For other pairs: straight-line kilometres per minute, plus minutes for stops and slowing.
    static let kilometresPerMinute = 2.7
    static let extraMinutes = 10

    /// About how long a ride between two stations takes, for a ride planned but not bought yet:
    /// the table for the main Shinkansen hops, else straight-line distance at
    /// `kilometresPerMinute` plus `extraMinutes`. Nil when neither works.
    public static func estimatedMinutes(from: Place, to: Place) -> Int? {
        let pair: Set<String> = [cityKey(from.name), cityKey(to.name)]
        if pair.count == 2, let minutes = rideMinutes[pair] { return minutes }
        guard let a = from.coordinate, let b = to.coordinate else { return nil }
        let kilometres = a.distance(to: b) / 1000
        guard kilometres > 1 else { return nil }
        return Int((kilometres / kilometresPerMinute).rounded()) + extraMinutes
    }

    /// Station names as the timeline shows them ("Shin-Osaka", not "Shin-Osaka Station").
    static func shortName(_ pin: TrainStations.Pin) -> String {
        pin.name.replacingOccurrences(of: #"\s+Station$"#, with: "", options: .regularExpression)
    }
}

// MARK: - Turning itinerary lines into one planned ride

/// Turns the train lines of every move day into one planned ride (see the top of this file):
///
/// - a day counts when it starts at (or leaves) stay A and has "Go to" a different stay B;
/// - a line counts when no booking stands for it, it reads as a ride (`looksLikeRide`), its ends
///   are known stations (from its title, else the Shinkansen station nearest stay A or B) and they
///   are at least `minimumMeters` apart, so rides within a city (to an airport) are left alone;
/// - lines for a hop a ticket (any transport booking that day between the same cities) already
///   covers are removed; the others become one planned ride per hop, where the first of them was,
///   with the lines' notes, and the lines are removed;
/// - a planned ride whose item was left an hour long by an older build becomes "Time not set";
/// - the day's "Go to" steps are placed again, after the ride.
///
/// Station places are reused when the pack has one with coordinates, else added to `base` with
/// the pin table's coordinates. Ids are derived from the day and the hop, so a second run changes
/// nothing. Returns true when anything changed.
@discardableResult
public func consolidatePlannedRides(base: inout Pack, edits: inout Edits) -> Bool {
    var changed = false
    let dayIds = apply(edits, to: base).days.map(\.id)
    for dayId in dayIds {
        if consolidatePlannedRides(onDay: dayId, base: &base, edits: &edits) { changed = true }
    }
    return changed
}

private struct RideLine {
    var item: PlanItem
    var from: TrainStations.Pin
    var to: TrainStations.Pin
    var bus: Bool
    var hop: String { PlannedRides.cityKey(from.name) + ">" + PlannedRides.cityKey(to.name) }
}

private func consolidatePlannedRides(onDay dayId: String, base: inout Pack, edits: inout Edits) -> Bool {
    var trip = apply(edits, to: base)
    guard let day = trip.day(id: dayId) else { return false }
    let plan = schedule(day, in: trip)
    // A move day: the stay the day starts at (or leaves), and "Go to" another stay.
    let leaving = plan.entries.first { $0.stayRole == .leave }.flatMap { trip.place(for: $0.item) }
        ?? plan.originPlaceId.flatMap { trip.places[$0] }
    guard let stayA = leaving, let goTo = plan.entries.first(where: { $0.stayRole == .goTo }),
          let stayB = trip.place(for: goTo.item), stayA.id != stayB.id else { return false }

    var lines: [RideLine] = []
    var bookedHops: Set<String> = []
    var plannedToRetime: [String] = []
    for entry in plan.entries where entry.stayRole == nil && !entry.isCancelled {
        let item = entry.item
        if let booking = trip.booking(for: item) {
            guard case .transport(let ride) = booking.details, ride.mode != .walk,
                  let from = ride.fromPlaceId.flatMap({ trip.places[$0]?.name }),
                  let to = ride.toPlaceId.flatMap({ trip.places[$0]?.name }) else { continue }
            bookedHops.insert(PlannedRides.cityKey(from) + ">" + PlannedRides.cityKey(to))
            // An older build made a ride with no time an hour-long plan: it takes no time.
            if ride.depart == nil, !item.timing.isFixed, !item.awaitsTime,
               edits.addedItems.contains(where: { $0.item.id == item.id }) {
                plannedToRetime.append(item.id)
            }
            continue
        }
        guard PlannedRides.looksLikeRide(item) else { continue }
        let bus = PlannedRides.isBus(item.title)
        // An end the title names must be a known station; an end it leaves out is the
        // Shinkansen station nearest the stay ("Train back to Tokyo" leaves from stay A's).
        let route = PlannedRides.route(inTitle: item.title)
        let from: TrainStations.Pin?
        if let named = route?.from {
            from = PlannedRides.station(named: named, bus: bus)
        } else {
            from = stayA.coordinate.flatMap(PlannedRides.nearestShinkansenStation(to:))
        }
        let to: TrainStations.Pin?
        if let named = route?.to {
            to = PlannedRides.station(named: named, bus: bus)
        } else {
            to = stayB.coordinate.flatMap(PlannedRides.nearestShinkansenStation(to:))
        }
        guard let from, let to, from.coordinate.distance(to: to.coordinate) >= PlannedRides.minimumMeters else { continue }
        lines.append(RideLine(item: item, from: from, to: to, bus: bus))
    }
    guard !lines.isEmpty || !plannedToRetime.isEmpty else { return false }

    func remove(_ itemId: String) {
        try? edits.deleteItem(itemId, base: base)
        edits.journeys[itemId] = nil
        edits.stepStatuses[itemId] = nil
    }

    var newItems: [String] = []
    var hops: [String] = []
    for line in lines where !hops.contains(line.hop) { hops.append(line.hop) }
    for hop in hops {
        let group = lines.filter { $0.hop == hop }
        if bookedHops.contains(hop) {
            for line in group { remove(line.item.id) }
            continue
        }
        let first = group[0]
        let suffix = "\(day.date)-\(TrainStations.key(first.from.name))-\(TrainStations.key(first.to.name))"
        let bookingId = "bk-plan-" + suffix
        let itemId = "ride-plan-" + suffix
        guard trip.bookings[bookingId] == nil, trip.items[itemId] == nil else {
            for line in group { remove(line.item.id) }
            continue
        }
        let zone = stayA.zone
        func stationPlace(_ pin: TrainStations.Pin) -> String {
            if let existing = base.places.first(where: { $0.hasCoordinates && pin.keys.contains(TrainStations.key($0.name)) }) {
                return existing.id
            }
            let id = "pl-station-" + (pin.keys.first ?? TrainStations.key(pin.name))
            if !base.places.contains(where: { $0.id == id }) {
                base.places.append(Place(id: id, name: pin.name, lat: pin.coordinate.lat, lon: pin.coordinate.lon, zone: zone))
            }
            return id
        }
        let fromId = stationPlace(first.from)
        let toId = stationPlace(first.to)
        let shinkansen = !first.bus && [first.from, first.to].allSatisfy { pin in
            pin.keys.contains { PlannedRides.shinkansenKeys.contains($0) }
        }
        let label = first.bus ? "Bus" : (shinkansen ? "Shinkansen" : "Train")
        // A line with a time keeps it; otherwise the ride waits for its time.
        let timed = group.first { $0.item.timing.isFixed }?.item
        var depart: LocalTime?
        var arrive: LocalTime?
        if case .fixed(let start, let end)? = timed?.timing { depart = start; arrive = end }
        let booking = Booking(
            id: bookingId, provider: label, status: .unknown,
            details: .transport(TransportDetails(mode: first.bus ? .bus : .rail, fromPlaceId: fromId, toPlaceId: toId,
                                                 depart: depart, arrive: arrive)))
        let notes = group.compactMap { $0.item.notes?.nonBlank }
        var seen: Set<String> = []
        let item = PlanItem(
            id: itemId, kind: .transport,
            title: "\(label): \(PlannedRides.shortName(first.from)) to \(PlannedRides.shortName(first.to))",
            bookingId: bookingId, notes: notes.filter { seen.insert($0).inserted }.joined(separator: "\n").nonBlank,
            timing: depart.map { .fixed(start: $0, end: arrive) } ?? UntimedPlans.timing,
            timeNotSet: depart == nil ? true : nil)
        do {
            try edits.addBooking(booking, base: base)
            let order = trip.day(id: dayId)?.itemIds ?? []
            try edits.addItem(item, toDay: dayId, at: order.firstIndex(of: first.item.id), base: base)
        } catch {
            continue
        }
        for line in group { remove(line.item.id) }
        newItems.append(itemId)
        trip = apply(edits, to: base)
    }
    for itemId in plannedToRetime {
        guard let index = edits.addedItems.firstIndex(where: { $0.item.id == itemId }) else { continue }
        edits.addedItems[index].item.timing = UntimedPlans.timing
        edits.addedItems[index].item.timeNotSet = true
        newItems.append(itemId)
    }

    // The ride in its place, then "Go to" after it.
    trip = apply(edits, to: base)
    for itemId in newItems {
        guard let item = trip.items[itemId] else { continue }
        if item.awaitsTime { try? edits.placeUntimedPlan(itemId, base: base) } else { try? edits.placeTimedItem(itemId, base: base) }
    }
    trip = apply(edits, to: base)
    if let day = trip.day(id: dayId) {
        for item in trip.items(on: day) where trip.stayRole(of: item) == .goTo {
            try? edits.placeStayStep(item.id, base: base)
        }
    }
    return true
}

// MARK: - Bought tickets

extension Edits {
    /// Fills a planned ride with a bought ticket's details (times, stations, train, car, seat,
    /// platform, tickets to collect, reference, provider, documents). The planned ride keeps its id
    /// and its step; a station the ticket names like the planned one keeps the planned place (with
    /// its coordinates). The step takes the ticket's time and moves into clock order, and the
    /// journeys to and from the ride are planned again (`forgetJourneys(aroundRide:)`).
    public mutating func fillPlannedRide(_ plannedId: String, with ticket: Booking, base: Pack) throws(EditError) {
        guard let index = addedBookings.firstIndex(where: { $0.id == plannedId }),
              case .transport(let old) = addedBookings[index].details,
              case .transport(var new) = ticket.details else { throw .bookingNotFound(plannedId) }
        var trip = apply(self, to: base)
        func keep(_ newId: String?, _ oldId: String?) -> String? {
            guard let newId else { return oldId }
            guard let oldId, let newName = trip.places[newId]?.name, let oldName = trip.places[oldId]?.name,
                  TrainStations.key(newName) == TrainStations.key(oldName) || PlannedRides.cityKey(newName) == PlannedRides.cityKey(oldName)
            else { return newId }
            return oldId
        }
        new.fromPlaceId = keep(new.fromPlaceId, old.fromPlaceId)
        new.toPlaceId = keep(new.toPlaceId, old.toPlaceId)
        var merged = ticket
        merged.id = plannedId
        merged.details = .transport(new)
        merged.steps = addedBookings[index].steps + ticket.steps.filter { step in !addedBookings[index].steps.contains(step) }
        addedBookings[index] = merged

        trip = apply(self, to: base)
        let linked = trip.items.values.filter { $0.bookingId == plannedId }.map(\.id).sorted()
        if let depart = new.depart {
            for itemId in linked {
                guard let item = trip.items[itemId] else { continue }
                if item.awaitsTime || !item.timing.isFixed {
                    try setTime(ofUntimedPlan: itemId, start: depart, base: base)
                } else if let added = addedItems.firstIndex(where: { $0.item.id == itemId }) {
                    addedItems[added].item.timing = .fixed(start: depart, end: new.arrive.flatMap { $0.instant > depart.instant ? $0 : nil })
                    try placeTimedItem(itemId, base: base)
                }
            }
        }
        forgetJourneys(aroundRide: plannedId, base: base)
    }

    /// Forgets the stored journeys that lead to a ride's departure station and that start at its
    /// arrival station (on the ride's day), unless the person changed or started them, so the app
    /// plans them again for the ride's time and stations.
    public mutating func forgetJourneys(aroundRide bookingId: String, base: Pack) {
        let trip = apply(self, to: base)
        guard case .transport(let ride)? = trip.bookings[bookingId]?.details else { return }
        for day in trip.days where trip.items(on: day).contains(where: { $0.bookingId == bookingId }) {
            for entry in schedule(day, in: trip).entries {
                var touches = entry.item.bookingId == bookingId
                if case .place(let id)? = entry.origin, id == ride.toPlaceId { touches = true }
                guard touches, let journey = journeys[entry.item.id], !journey.isUnderWay, !journey.hasOwnerLegs else { continue }
                journeys[entry.item.id] = nil
            }
        }
    }
}
