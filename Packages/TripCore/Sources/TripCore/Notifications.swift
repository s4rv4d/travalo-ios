import Foundation

/// A local notification to schedule. `id` is stable for the same item or booking across
/// recomputation, so the app can replace pending requests by id; `fireAt` is an absolute instant.
public struct PlannedNotification: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// 15 minutes before leave-by.
        case getReady
        /// At leave-by.
        case leaveNow
        /// At a stay's check-in time. No longer produced (stays do not drive the clock); kept so
        /// stored values still decode.
        case checkInOpens
        /// Optional "drop bags at Yamato" reminder (see `LuggageMoves`).
        case luggageDrop
    }

    /// `"<itemId>.getReady"`, `"<itemId>.leaveNow"` or `"<bookingId>.checkInOpens"`.
    public var id: String
    public var kind: Kind
    public var fireAt: Date
    public var title: String
    public var body: String
    public var itemId: String?
    public var bookingId: String?
    /// True when the wording is hedged because the related flight is waitlisted or standby.
    public var isSoftened: Bool

    public init(
        id: String, kind: Kind, fireAt: Date, title: String, body: String,
        itemId: String? = nil, bookingId: String? = nil, isSoftened: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.fireAt = fireAt
        self.title = title
        self.body = body
        self.itemId = itemId
        self.bookingId = bookingId
        self.isSoftened = isSoftened
    }
}

/// The reminders still ahead of `now`, soonest first, capped at `options.notificationLimit`
/// (40 by default).
///
/// - Every fixed item that has a leave-by gets "get ready" 15 minutes before it and "leave now"
///   at it. The leave-by is `ScheduledItem.leaveBy`: the planned departure of the journey to the
///   item when it has one (the step's "Leave about", with that journey's minutes in the text),
///   else the estimate. A fixed item where you already are uses its start minus the default
///   buffer instead (announced as "Coming up"). Flexible items get none (their times are derived,
///   not commitments), and neither do arrivals, items whose booking is cancelled, or items whose
///   journey the person has already started (a leg under way or done).
/// - Stays get none: a stay is a place, not an appointment, so its check-in and check-out times
///   set off no reminder, and its untimed "Go to" and "Leave" steps are not fixed.
/// - When the item's flight is waitlisted or standby the wording says so instead of telling the
///   owner to go.
///
/// Ids (`<itemId>.getReady`, `<itemId>.leaveNow`) and instants depend only on the trip, so
/// recomputing gives the same values: when a journey is planned, re-planned, edited or removed
/// the same ids move to the new time, and the app replaces pending requests by id.
public func notifications(
    for trip: EffectiveTrip, now: Date, options: NowOptions = .standard
) -> [PlannedNotification] {
    var planned: [PlannedNotification] = []

    for step in nowSteps(in: trip, options: options) where step.isFixed {
        // An item where you already are (checking out of the stay you slept in) has no leave-by;
        // it is announced the default buffer before it starts instead.
        let alreadyThereAt = step.isAlreadyThere
            ? step.start.instant.addingTimeInterval(-Double(options.schedule.defaultBufferMinutes) * 60) : nil
        guard let leaveBy = step.leaveBy ?? alreadyThereAt else { continue }
        // The person already set off on the journey to it: nothing left to remind them of.
        if trip.journeys[step.item.id]?.isUnderWay == true { continue }
        let booking = trip.booking(for: step.item)
        var flightNumber: String?
        if case .flight(let flight)? = booking?.details { flightNumber = flight.number }
        let softened = flightNumber != nil && booking?.status.isUncertain == true
        let statusWord = booking?.status == .standby ? "on standby" : "waitlisted"
        // A planned journey gives the travel time (its own legs); otherwise the estimated leg.
        let travel: String?
        if let journey = step.journeyTiming {
            let walking = trip.journeys[step.item.id]?.legs.allSatisfy { $0.kind == .walk } ?? false
            travel = "\(journey.minutes) min \(walking ? travelText(.walk) : travelText(.mixed))"
        } else {
            travel = step.leg.map { "\($0.minutes) min \(travelText($0.mode))" }
        }
        let leaveAt = LocalTime(instant: leaveBy, zone: step.start.timeZone).timeText
        let isDeparture = flightNumber != nil || step.item.kind == .flight
            || step.anchor == .flightDeparture || step.anchor == .transportDeparture
        let starts = "\(isDeparture ? "Departs" : "Starts") \(step.start.timeText)"
        // "Leave now" only when there is somewhere to go or real lead time; otherwise the
        // reminder simply announces the item.
        let hasLeadTime = step.journeyTiming != nil || step.leg != nil
            || step.bufferMinutes > options.schedule.defaultBufferMinutes

        let readyTitle: String
        let readyBody: String
        let leaveTitle: String
        let leaveBody: String
        if softened, let flightNumber {
            readyTitle = "\(flightNumber) is still \(statusWord)"
            readyBody = "If your seat clears, leave by \(leaveAt). Departs \(step.start.timeText). Check the status before you go."
            leaveTitle = "\(flightNumber) is still \(statusWord)"
            leaveBody = "If you are travelling, it is time to leave. Departs \(step.start.timeText). Check the status first."
        } else {
            readyTitle = "Get ready: \(step.item.title)"
            readyBody = sentence([step.isAlreadyThere ? nil : "Leave by \(leaveAt)", travel, starts])
            leaveTitle = hasLeadTime ? "Leave now: \(step.item.title)" : "Coming up: \(step.item.title)"
            leaveBody = sentence([starts, travel])
        }

        planned.append(PlannedNotification(
            id: "\(step.item.id).getReady", kind: .getReady,
            fireAt: leaveBy.addingTimeInterval(-Double(options.getReadyLeadMinutes) * 60),
            title: readyTitle, body: readyBody,
            itemId: step.item.id, bookingId: booking?.id, isSoftened: softened))
        planned.append(PlannedNotification(
            id: "\(step.item.id).leaveNow", kind: .leaveNow, fireAt: leaveBy,
            title: leaveTitle, body: leaveBody,
            itemId: step.item.id, bookingId: booking?.id, isSoftened: softened))
    }

    return Array(planned
        .filter { $0.fireAt > now }
        .sorted { ($0.fireAt, $0.id) < ($1.fireAt, $1.id) }
        .prefix(max(options.notificationLimit, 0)))
}

private func travelText(_ mode: TransitMode) -> String {
    switch mode {
    case .walk: return "on foot"
    case .metro: return "by metro"
    case .rail: return "by train"
    case .bus: return "by bus"
    case .mixed, .unknown: return "of travel"
    }
}

private func sentence(_ parts: [String?]) -> String {
    parts.compactMap { $0 }.joined(separator: ". ") + "."
}
