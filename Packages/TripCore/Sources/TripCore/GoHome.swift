import Foundation

// "Go home": a way back to the stay you are sleeping at tonight, from wherever you are, for the
// days you leave the plan early. Pure: which stay is home right now, when the route home should
// be planned again, and the few words the pill and the sheet show. The app plans the route (with
// the same planners as the itinerary journeys) and follows it with the step tracker once started.

// MARK: - Which stay is home right now

/// The stay the pill leads to.
public struct HomeTarget: Sendable, Hashable, Identifiable {
    public var bookingId: String
    public var name: String
    /// The city or area ("Osaka"), from the day the stay starts, else from its address.
    public var area: String?
    public var placeId: String?
    public var coordinate: JourneyCoordinate?
    public var address: String
    public var addressJapanese: String?
    /// Station exits the trip data lists for the stay ("Asakusa Station, exit A4 (Toei Asakusa Line)").
    public var exits: [String]
    public var checkIn: LocalTime
    public var checkOut: LocalTime
    /// Checked in today: on a move day the pill reads "New home".
    public var isNewHome: Bool

    public var id: String { bookingId }

    public init(
        bookingId: String, name: String, area: String? = nil, placeId: String? = nil, coordinate: JourneyCoordinate? = nil,
        address: String, addressJapanese: String? = nil, exits: [String] = [], checkIn: LocalTime, checkOut: LocalTime,
        isNewHome: Bool = false
    ) {
        self.bookingId = bookingId; self.name = name; self.area = area; self.placeId = placeId
        self.coordinate = coordinate; self.address = address; self.addressJapanese = addressJapanese
        self.exits = exits; self.checkIn = checkIn; self.checkOut = checkOut; self.isNewHome = isNewHome
    }

    /// "Home" or, on the day you moved in, "New home".
    public var label: String { isNewHome ? "New home" : "Home" }
}

public enum HomeDecision: Sendable, Hashable {
    case show(HomeTarget)
    case hidden(HomeHiddenReason)

    public var target: HomeTarget? {
        if case .show(let target) = self { return target }
        return nil
    }
}

public enum HomeHiddenReason: Sendable, Hashable {
    /// Before or after the trip, or a night with no stay booked.
    case noStay
    /// A move day after checking out of one stay and before checking in at the next.
    case betweenStays
    /// Already within `HomeStay.atHomeMeters` of the stay.
    case atHome
}

public enum HomeStay {
    /// Closer than this to the stay and the pill hides.
    public static let atHomeMeters = 150.0

    /// Which stay is home at `now`: the (not cancelled) stay whose check-in has passed and whose
    /// check-out has not, read from the booking in its own time zone. On a move day that is the
    /// stay just left until its check-out, then nothing until the next check-in, then the new
    /// stay ("New home"). When two stays overlap, the one checked into last. `here` (the phone's
    /// position, when known) hides the pill once within `atHomeMeters` of the stay.
    public static func decide(in trip: EffectiveTrip, now: Date, here: JourneyCoordinate? = nil) -> HomeDecision {
        let stays: [(booking: Booking, stay: StayDetails)] = trip.bookings.values
            .filter { $0.status != .cancelled }
            .compactMap { booking in
                guard case .stay(let stay) = booking.details else { return nil }
                return (booking, stay)
            }
            .sorted { ($0.stay.checkIn.instant, $0.booking.id) < ($1.stay.checkIn.instant, $1.booking.id) }

        let current = stays.filter { $0.stay.checkIn.instant <= now && now < $0.stay.checkOut.instant }
        guard let (booking, stay) = current.last else {
            func today(_ time: LocalTime) -> Bool { LocalTime(instant: now, zone: time.timeZone).day == time.day }
            let leftToday = stays.contains { $0.stay.checkOut.instant <= now && today($0.stay.checkOut) }
            let arrivesToday = stays.contains { $0.stay.checkIn.instant > now && today($0.stay.checkIn) }
            return .hidden(leftToday && arrivesToday ? .betweenStays : .noStay)
        }

        let place = trip.stayPlace(forBooking: booking.id)
        let coordinate: JourneyCoordinate? = place.flatMap { place in
            guard let lat = place.lat, let lon = place.lon else { return nil }
            return JourneyCoordinate(lat: lat, lon: lon)
        }
        if let here, let coordinate, here.distance(to: coordinate) <= atHomeMeters { return .hidden(.atHome) }

        let address = stay.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let japanese = (stay.addressJapanese ?? place?.addressJapanese)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .show(HomeTarget(
            bookingId: booking.id, name: stay.name, area: area(of: stay, in: trip), placeId: place?.id,
            coordinate: coordinate, address: address.isEmpty ? (place?.address ?? "") : address,
            addressJapanese: japanese?.isEmpty == false ? japanese : nil, exits: place?.exits ?? [],
            checkIn: stay.checkIn, checkOut: stay.checkOut,
            isNewHome: LocalTime(instant: now, zone: stay.checkIn.timeZone).day == stay.checkIn.day))
    }

    /// The city of the day the stay starts ("Tokyo / Kyoto" on a travel day: the last one), else
    /// a city-level name from the address.
    static func area(of stay: StayDetails, in trip: EffectiveTrip) -> String? {
        if let day = trip.days.first(where: { $0.date == stay.checkIn.day }),
           let last = day.city.components(separatedBy: "/").last?.trimmingCharacters(in: .whitespaces), !last.isEmpty {
            return last
        }
        return LuggageMoves.areaName(address: stay.address)
    }
}

// MARK: - When to plan the route home again

/// What the current route home was planned from.
public struct HomePlanStamp: Sendable, Hashable {
    /// The stay it leads to.
    public var bookingId: String
    /// Where the phone was.
    public var origin: JourneyCoordinate
    public var plannedAt: Date
    /// The first ride's planned departure; nil for a walk or a route without times.
    public var firstDeparture: Date?

    public init(bookingId: String, origin: JourneyCoordinate, plannedAt: Date, firstDeparture: Date? = nil) {
        self.bookingId = bookingId
        self.origin = origin
        self.plannedAt = plannedAt
        self.firstDeparture = firstDeparture
    }
}

public enum HomeReplanReason: Sendable, Hashable {
    /// Nothing planned yet (or the last try failed and it is time to try again).
    case noPlan
    /// Home is another stay now (a move day).
    case targetChanged
    /// The phone is far enough from where the route starts.
    case moved
    /// The first ride's departure has passed.
    case departurePassed
    /// The route is old.
    case interval
    /// The app came to the front.
    case becameActive
}

/// When the route home is planned again. The open sheet follows the person closely; the pill,
/// always on screen, more gently. Both never ask the planner more than once per `minimumGap`,
/// and nothing is planned once the route is started (the step tracker follows it then).
public struct HomeReplanPolicy: Sendable, Hashable {
    public var movedMeters: Double
    public var interval: TimeInterval
    public var minimumGap: TimeInterval
    /// Plan again when the first ride has left.
    public var followsDeparture: Bool
    /// Plan again when the app comes to the front.
    public var followsBecomingActive: Bool

    public init(movedMeters: Double, interval: TimeInterval, minimumGap: TimeInterval, followsDeparture: Bool,
                followsBecomingActive: Bool) {
        self.movedMeters = movedMeters
        self.interval = interval
        self.minimumGap = minimumGap
        self.followsDeparture = followsDeparture
        self.followsBecomingActive = followsBecomingActive
    }

    /// The "Go home" sheet while open: 150 m, the first departure, or every 2 minutes; 45 s apart at least.
    public static let sheet = HomeReplanPolicy(movedMeters: 150, interval: 120, minimumGap: 45, followsDeparture: true,
                                               followsBecomingActive: true)
    /// The pill: the app coming to the front, 300 m, or every 5 minutes; a minute apart at least.
    public static let pill = HomeReplanPolicy(movedMeters: 300, interval: 300, minimumGap: 60, followsDeparture: false,
                                              followsBecomingActive: true)

    /// Why the route should be planned now, or nil to keep the current one.
    /// - Parameters:
    ///   - stamp: the route shown now, if any.
    ///   - bookingId: the stay home is now.
    ///   - here: the phone's position; nil plans nothing (there is nowhere to plan from).
    ///   - lastRequest: when the planner was last asked (answered or not).
    ///   - lastFailed: that request found nothing (offline, no route): the next try waits `interval`
    ///     (unless home changed).
    ///   - started: the person started the route; the tracker follows it and nothing is planned.
    ///   - becameActive: the app has just come to the front.
    public func reason(
        stamp: HomePlanStamp?, bookingId: String, here: JourneyCoordinate?, now: Date, lastRequest: Date?,
        lastFailed: Bool = false, started: Bool = false, becameActive: Bool = false
    ) -> HomeReplanReason? {
        guard !started, let here else { return nil }
        let sinceRequest = lastRequest.map { now.timeIntervalSince($0) }
        if let sinceRequest, sinceRequest < minimumGap { return nil }

        guard let stamp else {
            // A failed try is not repeated every few seconds: wait as long as a stale route would.
            if lastFailed, let sinceRequest, sinceRequest < interval { return nil }
            return .noPlan
        }
        if stamp.bookingId != bookingId { return .targetChanged }
        // After a failed try the route shown stays until a stale route would be planned again.
        if lastFailed, let sinceRequest, sinceRequest < interval { return nil }
        if here.distance(to: stamp.origin) >= movedMeters { return .moved }
        // (A plan whose first ride had already left when it was made is not asked again for that.)
        if followsDeparture, let departure = stamp.firstDeparture, now > departure, departure > stamp.plannedAt {
            return .departurePassed
        }
        if now.timeIntervalSince(stamp.plannedAt) >= interval { return .interval }
        if followsBecomingActive, becameActive { return .becameActive }
        return nil
    }
}

// MARK: - What the pill and the sheet say

/// A planned route home in a few numbers.
public struct HomeRouteSummary: Sendable, Hashable {
    /// Door to door; nil when a ride has no times (Apple Maps' fallback without an estimate).
    public var minutes: Int?
    /// When to leave and when you are home (nil without times).
    public var leave: Date?
    public var arrive: Date?
    /// The first ride's line ("Midosuji Line"), nil for a walk.
    public var firstLine: String?
    /// The first ride's departure.
    public var firstDeparture: Date?
    public var isWalkOnly: Bool

    public init(minutes: Int?, leave: Date?, arrive: Date?, firstLine: String?, firstDeparture: Date?, isWalkOnly: Bool) {
        self.minutes = minutes; self.leave = leave; self.arrive = arrive
        self.firstLine = firstLine; self.firstDeparture = firstDeparture; self.isWalkOnly = isWalkOnly
    }

    /// The summary of `legs` at `now`. A ride without times makes the total unknown unless
    /// `estimateMinutes` (Apple Maps' transit estimate) is given.
    public static func make(legs: [JourneyLeg], now: Date, estimateMinutes: Int? = nil) -> HomeRouteSummary? {
        guard !legs.isEmpty else { return nil }
        let rides = legs.filter { $0.kind == .ride }
        let firstRide = rides.first
        let timed = rides.allSatisfy { JourneyRules.minutes(of: $0) != nil }
        var minutes: Int?, leave: Date?, arrive: Date?
        if timed, let timing = JourneyRules.timing(of: legs, now: now) {
            leave = timing.start
            arrive = timing.arrival
            minutes = max(1, Int((timing.arrival.timeIntervalSince(now) / 60).rounded()))
        } else if let estimateMinutes {
            leave = now
            arrive = now.addingTimeInterval(TimeInterval(estimateMinutes * 60))
            minutes = estimateMinutes
        }
        return HomeRouteSummary(
            minutes: minutes, leave: leave, arrive: arrive, firstLine: firstRide?.line ?? firstRide?.operatorName,
            firstDeparture: firstRide?.departs?.instant, isWalkOnly: rides.isEmpty)
    }

    /// The pill's second line: "Midosuji Line · leave 5:41", "Walk · 12 min".
    public func detail(zone: TimeZone) -> String? {
        if isWalkOnly { return minutes.map { "Walk · \($0) min" } ?? "Walk" }
        var parts: [String] = []
        if let firstLine { parts.append(firstLine) }
        if let leave { parts.append("leave " + LocalTime(instant: leave, zone: zone).clockText) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public enum HomeRoute {
    /// The exit to use at the station a ride ends at, from the stay's listed exits: one naming the
    /// station, the one naming the ride's line first ("Asakusa Station, exit 2 (Ginza Line)").
    public static func exit(atStation station: String, line: String?, exits: [String]) -> String? {
        func letters(_ text: String) -> String {
            text.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let name = letters(station.replacingOccurrences(of: "station", with: "", options: .caseInsensitive))
        guard !name.isEmpty else { return nil }
        let matching = exits.filter { exit in
            let head = exit.components(separatedBy: ",").first ?? exit
            return letters(head).contains(name)
        }
        if let line, let word = line.components(separatedBy: " ").first.map(letters), !word.isEmpty,
           let byLine = matching.first(where: { letters($0).contains(word) }) {
            return byLine
        }
        return matching.first
    }

    /// Legs planned for one item id, renumbered for another (`<itemId>#1`, ...), so a route
    /// planned before the item existed can be stored on it.
    public static func legs(_ legs: [JourneyLeg], forItem itemId: String) -> [JourneyLeg] {
        legs.enumerated().map { index, leg in
            var leg = leg
            leg.id = "\(itemId)#\(index + 1)"
            return leg
        }
    }
}

// MARK: - Starting the route home

/// Where a started route home lives: the step of the day and its first leg (the one started).
public struct HomeStart: Sendable, Hashable {
    public var itemId: String
    public var dayId: String
    public var firstLegId: String

    public init(itemId: String, dayId: String, firstLegId: String) {
        self.itemId = itemId
        self.dayId = dayId
        self.firstLegId = firstLegId
    }
}

extension Edits {
    /// Ids of the "Go home to <stay>" steps the route home adds start with this.
    public static let homeItemPrefix = "owner-home-"

    /// Starts a planned route home as a step of `dayId`, so it is followed like any journey.
    ///
    /// One step per day: today's "Go home" step is reused whether it is under way or finished
    /// (its journey is replaced, its legs start again, it takes the new stay and moves to the
    /// current point of the day). Without one, the stay's own "Go to" step on its check-in day
    /// takes the route while it is still open and unchanged by the person; otherwise a new
    /// "Go home to <stay>" step (`newItemId`) is added after the last step that has begun by
    /// `now`. The legs are renumbered for the step and the first one is made active.
    @discardableResult
    public mutating func startHome(
        legs planned: [JourneyLeg], otherRoutes: [[JourneyLeg]] = [], origin: JourneyStop, destination: JourneyStop,
        target: HomeTarget, dayId: String, now: Date, newItemId: String, base: Pack
    ) throws(EditError) -> HomeStart {
        let trip = apply(self, to: base)
        guard let day = trip.day(id: dayId) else { throw .dayNotFound(dayId) }
        let title = "Go home to " + target.name
        let timing = Timing.flexible(minutes: 0, preferredStart: LocalTime(instant: now, zone: day.zone))

        let existing = day.itemIds.last { $0.hasPrefix(Self.homeItemPrefix) && trip.items[$0] != nil }
        let goTo = existing == nil ? trip.staySteps(forBooking: target.bookingId).first {
            trip.stayRole(of: $0) == .goTo && day.itemIds.contains($0.id) && trip.stepStatuses[$0.id] != .done
                && trip.journeys[$0.id]?.hasOwnerLegs != true && trip.journeys[$0.id]?.isFinished != true
        }?.id : nil
        let id = existing ?? goTo ?? newItemId
        let legs = HomeRoute.legs(planned, forItem: id)
        guard let first = legs.first else { throw .journeyNotFound(id) }

        // After the last step that has begun (not counting the go-home step itself).
        let others = day.itemIds.filter { $0 != id }
        let begun = schedule(day, in: trip).entries.last { $0.item.id != id && $0.start.instant <= now }
        let position = begun.flatMap { others.firstIndex(of: $0.item.id) }.map { $0 + 1 } ?? 0

        if let existing {
            if let index = addedItems.firstIndex(where: { $0.item.id == existing }) {
                addedItems[index].item.title = title
                addedItems[index].item.placeId = target.placeId
                addedItems[index].item.timing = timing
            }
            var order = others
            order.insert(existing, at: min(position, order.count))
            try setOrder(order, forDay: day.id, base: base)
            stepStatuses[existing] = nil
        } else if goTo == nil {
            let item = PlanItem(id: id, kind: .plan, title: title, placeId: target.placeId, timing: timing)
            try addItem(item, toDay: day.id, at: position, base: base)
        }
        // A fresh journey: nothing carries over from an earlier route (done legs, other routes).
        removeJourney(ofItem: id)
        try applyPlan(legs, origin: origin, destination: destination, forItem: id, base: base,
                      otherRoutes: otherRoutes.map { HomeRoute.legs($0, forItem: id) })
        try activateLeg(first.id, ofItem: id)
        return HomeStart(itemId: id, dayId: day.id, firstLegId: first.id)
    }
}
