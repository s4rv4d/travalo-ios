import Foundation

// When a journey is planned for. A journey to something with its own fixed time (a tour, a
// train, a bus at a meeting point) is planned to ARRIVE a little before that time; a journey to
// something with no time of its own (a stay, a plan whose time is not set, a flexible plan)
// leaves after the item before it ends, as before. Pure: the app asks the router with the
// answer and shows the warnings.

/// The time a journey is planned for.
public enum JourneyPlanTime: Sendable, Hashable {
    /// Leave at or after this moment (Transitous `arriveBy=false`, Apple `departureDate`).
    case departAfter(Date)
    /// Be there by this moment (Transitous `arriveBy=true`, Apple `arrivalDate`).
    case arriveBy(Date)

    public var date: Date {
        switch self {
        case .departAfter(let date), .arriveBy(let date): return date
        }
    }

    /// The moment to arrive by, for an arrive-by plan.
    public var arrivalTarget: Date? {
        if case .arriveBy(let date) = self { return date }
        return nil
    }
}

/// What is wrong with a journey's times against the item it leads to.
public enum JourneyLateness: Sendable, Hashable {
    /// The planned arrival is this many minutes after the item starts.
    case arrivesAfterStart(minutes: Int)
    /// Arriving in time means leaving this many minutes before the item before it ends (or, after
    /// a landing, before the airport buffer is over). `previousItemId` is that item.
    case leavesBeforePreviousEnds(minutes: Int, previousItemId: String)
}

extension JourneyRules {
    /// The version of the timing rules a journey was planned with (`Journey.planVersion`).
    /// 1 (or absent): every journey left at its destination's start, so one to a fixed time
    /// arrived after it began. 2: arrive-by planning for fixed times. A stored journey to a
    /// fixed time planned with older rules is planned again once (`needsArriveByReplan`).
    public static let planVersion = 2

    // How long before a fixed start to arrive. The journey is planned to be there by
    // `start - buffer`, so a late train or a wrong exit does not make you miss it.

    /// A plan or an activity (meeting a guide at a market, a museum slot): time to find the spot.
    public static let planArrivalBufferMinutes = 10
    /// A train (Shinkansen, limited express) or other booked ride: ticket gates, finding the
    /// platform and the car in a big station.
    public static let trainArrivalBufferMinutes = 15
    /// A highway bus or coach (Fuji-Q Liner at Shinjuku West Exit, Busta Shinjuku): finding the
    /// stop or bay among many and boarding, which closes before the bus leaves on time.
    public static let coachArrivalBufferMinutes = 20
    /// A flight: the same 3 hours the leave-by uses (`ScheduleOptions.airportBufferMinutes`).
    public static var flightArrivalBufferMinutes: Int { ScheduleOptions.standard.airportBufferMinutes }

    /// True when the item a journey leads to has its own clock time, so the journey is planned to
    /// arrive by it: a fixed item that is not a stay step, a plan whose time is not set, a landing
    /// or a ride's arrival, and is not cancelled.
    public static func hasFixedTime(_ entry: ScheduledItem) -> Bool {
        entry.isFixed && !entry.isUntimed && entry.stayRole == nil && !entry.isCancelled && !entry.isLanding
            && entry.anchor?.isArrival != true && entry.anchor != .stayCheckIn && entry.anchor != .stayCheckOut
    }

    /// Extra minutes before a booked ride whose voucher has to be exchanged (or ticket collected)
    /// at a ticket machine or office first (`TransportDetails.collectTickets`): queues at a JR
    /// ticket office are long in the morning.
    public static let ticketCollectionMinutes = 10

    /// Minutes to be at the boarding point before a booked ride leaves: a bus or coach 20, a train
    /// 15, plus `ticketCollectionMinutes` when the tickets have to be collected first.
    public static func rideBufferMinutes(_ ride: TransportDetails, title: String) -> Int {
        let coach = ride.mode == .bus || mentionsCoach(ride.mode.rawValue) || mentionsCoach(title)
        return (coach ? coachArrivalBufferMinutes : trainArrivalBufferMinutes)
            + (ride.collectTickets ? ticketCollectionMinutes : 0)
    }

    /// Minutes to arrive before a fixed start: a flight 180, a bus or coach 20 (also an activity
    /// whose title or meeting place says bus, coach or liner), a train or other ride 15 (each
    /// booked ride 10 more when its tickets have to be collected first), anything else 10.
    public static func arrivalBufferMinutes(for entry: ScheduledItem, in trip: EffectiveTrip) -> Int {
        let item = entry.item
        let booking = trip.booking(for: item)
        if item.kind == .flight || booking?.type == .flight { return flightArrivalBufferMinutes }
        if case .transport(let transport)? = booking?.details {
            return rideBufferMinutes(transport, title: item.title)
        }
        let words = [item.title, trip.destinationPlace(of: item)?.name ?? ""].joined(separator: " ")
        if mentionsCoach(words) { return coachArrivalBufferMinutes }
        if item.kind == .transport { return trainArrivalBufferMinutes }
        return planArrivalBufferMinutes
    }

    /// "Fuji-Q Liner", "highway bus", "coach", "バス" (but not "Skyliner" or "business").
    static func mentionsCoach(_ text: String) -> Bool {
        if text.contains("バス") { return true }
        return text.range(of: #"\b(bus|coach|liner)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// When to plan the journey to `entry`. A fixed time: arrive by its start minus the buffer
    /// (`arrivalBufferMinutes`). Anything else: leave when it comes up in the day (after the item
    /// before it), and from an airport after the arrival buffer (`transitDeparture`).
    public static func planTime(for entry: ScheduledItem, in trip: EffectiveTrip) -> JourneyPlanTime {
        if hasFixedTime(entry) {
            let buffer = arrivalBufferMinutes(for: entry, in: trip)
            return .arriveBy(entry.start.instant.addingTimeInterval(-Double(buffer) * 60))
        }
        var fromAirport = false
        if case .airport? = entry.origin { fromAirport = true }
        return .departAfter(transitDeparture(start: entry.start.instant, fromAirport: fromAirport))
    }

    /// The earliest the traveller can set off for `entry`: when the fixed item before it ends
    /// (after a landing: the landing plus `airportArrivalBufferMinutes`). Stay steps and plans
    /// with no time are skipped; a flexible item before it, or none, gives nil (no limit: a
    /// flexible plan can be cut short).
    public static func earliestDeparture(for entry: ScheduledItem, in plan: DaySchedule) -> (date: Date, itemId: String)? {
        guard let index = plan.entries.firstIndex(where: { $0.item.id == entry.item.id }) else { return nil }
        for previous in plan.entries[..<index].reversed() where !previous.isCancelled && !previous.isUntimed {
            guard previous.isFixed else { return nil }
            let end = previous.isLanding
                ? previous.end.instant.addingTimeInterval(Double(airportArrivalBufferMinutes) * 60)
                : previous.end.instant
            return (end, previous.item.id)
        }
        return nil
    }

    /// What is wrong with a journey's planned times for a fixed-time item: it arrives after the
    /// start (first), or it has to leave before the item before it ends. Nil when the times work,
    /// or the item has no fixed time (a flexible plan follows the order of the day). A minute
    /// either way is not counted.
    public static func lateness(
        of timing: JourneyTiming, for entry: ScheduledItem, earliestDeparture: (date: Date, itemId: String)?
    ) -> JourneyLateness? {
        guard hasFixedTime(entry) else { return nil }
        let late = timing.arrival.timeIntervalSince(entry.start.instant)
        if late > 60 { return .arrivesAfterStart(minutes: Int((late / 60).rounded(.up))) }
        if let earliest = earliestDeparture {
            let early = earliest.date.timeIntervalSince(timing.start)
            if early > 60 {
                return .leavesBeforePreviousEnds(minutes: Int((early / 60).rounded(.up)), previousItemId: earliest.itemId)
            }
        }
        return nil
    }

    /// The journey's timing for `entry`, anchored on the arrive-by target when nothing else
    /// anchors it (a walk to a fixed-time item: leave so as to arrive by the target).
    public static func timing(
        of journey: Journey, for entry: ScheduledItem, in trip: EffectiveTrip, now: Date?,
        minutes fallback: (JourneyLeg) -> Int? = { _ in nil }
    ) -> JourneyTiming? {
        timing(of: journey.legs, now: now, arriveBy: planTime(for: entry, in: trip).arrivalTarget, minutes: fallback)
    }

    /// True when a stored journey to a fixed time was planned with the old rules (left at the
    /// item's start) and should be planned once more, arriving by the target: it is not stamped
    /// with `planVersion`, the person made or changed no leg and started none, it has a router
    /// ride (only those carry times), the item is still ahead, and the stored plan arrives after
    /// the target. A journey the person changed is left alone (the late warning still shows).
    public static func needsArriveByReplan(_ journey: Journey, for entry: ScheduledItem, in trip: EffectiveTrip, now: Date) -> Bool {
        guard (journey.planVersion ?? 1) < planVersion, !journey.legs.isEmpty, !journey.hasOwnerLegs,
              !journey.legs.contains(where: { $0.isActive || $0.isDone }),
              journey.legs.contains(where: { $0.kind == .ride && $0.source == .router }),
              entry.start.instant > now,
              let target = planTime(for: entry, in: trip).arrivalTarget,
              let timing = timing(of: journey.legs, now: nil) else { return false }
        return timing.arrival.timeIntervalSince(target) > 60
    }
}
