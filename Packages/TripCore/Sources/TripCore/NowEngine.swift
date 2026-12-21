import Foundation

// MARK: - Options and results

public struct NowOptions: Sendable, Hashable {
    /// Scheduling rules, including the leave-by buffers (airport 180, meeting point 10, default 5).
    public var schedule: ScheduleOptions
    /// "Get ready" fires this long before leave-by.
    public var getReadyLeadMinutes: Int
    /// At most this many notifications are returned (iOS keeps 64 pending per app).
    public var notificationLimit: Int

    public init(
        schedule: ScheduleOptions = .standard,
        getReadyLeadMinutes: Int = 15,
        notificationLimit: Int = 40
    ) {
        self.schedule = schedule
        self.getReadyLeadMinutes = getReadyLeadMinutes
        self.notificationLimit = notificationLimit
    }

    public static let standard = NowOptions()
}

/// One scheduled item as the now engine sees it.
public struct NowStep: Sendable, Hashable, Identifiable {
    public var id: String { item.id }
    public var item: PlanItem
    public var dayId: String
    public var start: LocalTime
    public var end: LocalTime
    public var isFixed: Bool
    /// Travel needed to reach the item.
    public var leg: TransitLeg?
    public var bookingStatus: BookingStatus?
    public var anchor: BookingAnchor?
    public var bufferMinutes: Int
    /// When to leave (`ScheduledItem.leaveBy`): a planned journey's departure, else
    /// `start - leg minutes - buffer`; nil for arrivals and when already there.
    public var leaveBy: Date?
    /// The planned journey whose departure is `leaveBy`; nil when `leaveBy` is the estimate.
    public var journeyTiming: JourneyTiming?
    /// Already at the item's place (for example checking out of the stay slept in): no leg,
    /// no leave-by, the countdown runs to the start.
    public var isAlreadyThere: Bool
    /// The leave-by rests on an estimated leg, so the travel time is a guess.
    public var travelIsEstimate: Bool
    /// A "Go to <stay>" step: no clock time, no leave-by, no countdown. It is `next` from the
    /// moment the item before it ends (or while that item, say a flight, is under way) until
    /// `pendingUntil`.
    public var isUntimed: Bool
    public var stayRole: StayRole?
    /// For an untimed step: it stays `next` after its start until this instant (the leave-by or
    /// start of the next item that takes time, and at the latest 04:00 the next morning).
    public var pendingUntil: Date?
    /// Where the traveller is before this step (see `ScheduledItem.origin`).
    public var origin: StepOrigin?

    public init(
        item: PlanItem, dayId: String, start: LocalTime, end: LocalTime, isFixed: Bool,
        leg: TransitLeg? = nil, bookingStatus: BookingStatus? = nil, anchor: BookingAnchor? = nil,
        bufferMinutes: Int = 0, leaveBy: Date? = nil, isAlreadyThere: Bool = false, travelIsEstimate: Bool = false,
        isUntimed: Bool = false, stayRole: StayRole? = nil, pendingUntil: Date? = nil, origin: StepOrigin? = nil,
        journeyTiming: JourneyTiming? = nil
    ) {
        self.journeyTiming = journeyTiming
        self.isUntimed = isUntimed
        self.stayRole = stayRole
        self.pendingUntil = pendingUntil
        self.origin = origin
        self.item = item
        self.dayId = dayId
        self.start = start
        self.end = end
        self.isFixed = isFixed
        self.leg = leg
        self.bookingStatus = bookingStatus
        self.anchor = anchor
        self.bufferMinutes = bufferMinutes
        self.leaveBy = leaveBy
        self.isAlreadyThere = isAlreadyThere
        self.travelIsEstimate = travelIsEstimate
    }

    /// True when the item has a booking and it is confirmed; nil when it has no booking.
    public var isConfirmed: Bool? { bookingStatus.map { $0 == .confirmed } }
}

public enum NowPhase: String, Sendable, Hashable, Codable {
    /// Nothing in the trip has started yet.
    case upcoming
    /// Something is happening and it is not yet time to leave for the next thing.
    case inProgress
    /// Between items, with time in hand.
    case free
    /// Leave-by for the next item has passed and it has not started.
    case leaveNow
    /// Nothing is left.
    case finished
}

public enum CountdownKind: String, Sendable, Hashable, Codable {
    /// Counting down to the moment to leave for `next`.
    case leaveBy
    /// Counting down to the start of `next`.
    case start
    /// Counting down to the end of `current`.
    case end
}

/// What the Now card shows from `from` until `until`.
public struct NowState: Sendable, Hashable {
    /// This state holds from this instant ...
    public var from: Date
    /// ... until this one (nil for the last state).
    public var until: Date?
    public var phase: NowPhase
    /// The item under way, if any.
    public var current: NowStep?
    /// The next item to start, if any.
    public var next: NowStep?
    /// When to leave for `next`; always `next.leaveBy`. When `countdown == .leaveBy`,
    /// `countdownTarget` is this same instant, so a card's "leave by" and its countdown agree.
    public var leaveBy: Date?
    /// The instant the big countdown runs to, and what it means.
    public var countdownTarget: Date?
    public var countdown: CountdownKind?
    /// Whether `next`'s booking is confirmed; nil when `next` has no booking.
    public var nextConfirmed: Bool?
    /// `leaveBy` rests on an estimated leg, so the UI should say the travel time is an estimate.
    public var travelIsEstimate: Bool

    public init(
        from: Date, until: Date? = nil, phase: NowPhase, current: NowStep? = nil, next: NowStep? = nil,
        leaveBy: Date? = nil, countdownTarget: Date? = nil, countdown: CountdownKind? = nil,
        nextConfirmed: Bool? = nil, travelIsEstimate: Bool = false
    ) {
        self.from = from
        self.until = until
        self.phase = phase
        self.current = current
        self.next = next
        self.leaveBy = leaveBy
        self.countdownTarget = countdownTarget
        self.countdown = countdown
        self.nextConfirmed = nextConfirmed
        self.travelIsEstimate = travelIsEstimate
    }

    /// True when `date` falls inside this state.
    public func contains(_ date: Date) -> Bool {
        date >= from && (until.map { date < $0 } ?? true)
    }
}

extension Array where Element == NowState {
    /// The state that holds at `date` (the first one when `date` is earlier than all of them).
    public func state(at date: Date) -> NowState? {
        last { $0.from <= date } ?? first
    }
}

// MARK: - Timeline

/// The ordered states for the rest of the trip, starting at `now`.
///
/// The first state starts at `now`; each later state starts at the instant something changes
/// (a leave-by passes, an item starts or ends), so the app can step through them without
/// recomputing. Only instants are compared: the result does not depend on the device's zone.
///
/// - `current`: the latest-started item that has not ended (an item with no length is never
///   current).
/// - `next`: the first item starting after the state's start.
/// - `leaveBy`: `next.leaveBy`, the planned departure of the journey to `next` when it has one
///   (its "Leave about"), else `next.start - leg minutes - buffer`; nil when `next` is an arrival
///   or happens where you already are (then the countdown runs to its start).
/// - `countdownTarget`: past leave-by, the start of `next`; during a fixed item, its end (or
///   the leave-by if that comes first); otherwise the leave-by for `next`.
/// - Items with a cancelled booking are skipped.
/// - A stay is a place, not an appointment. Its "Go to <stay>" step is untimed: it is `next`
///   from the end of the item before it (and while that item is under way, so during the flight
///   in) until the next item that takes time is due (its leave-by, else its start), and at the
///   latest until 04:00 the next morning. It has no leave-by and no countdown. "Leave <stay>"
///   steps only order the day and never appear here.
/// - A plan whose time is not set yet (`PlanItem.awaitsTime`) is untimed in the same way: it
///   can be `next`, but never has a leave-by or a countdown, and no reminder is planned for it.
public func timeline(trip: EffectiveTrip, now: Date, options: NowOptions = .standard) -> [NowState] {
    let steps = nowSteps(in: trip, options: options)

    var boundaries: Set<Date> = [now]
    for step in steps {
        for instant in [step.leaveBy, step.start.instant, step.end.instant, step.pendingUntil] {
            if let instant, instant > now { boundaries.insert(instant) }
        }
    }

    var states: [NowState] = []
    for instant in boundaries.sorted() {
        let state = nowState(at: instant, steps: steps)
        if let last = states.last, sameContent(last, state) { continue }
        states.append(state)
    }
    for index in states.indices {
        states[index].until = index + 1 < states.count ? states[index + 1].from : nil
    }
    return states
}

/// Every non-cancelled item of the trip with its scheduled times, in start order. "Leave"
/// stay steps are left out (they only order a day).
func nowSteps(in trip: EffectiveTrip, options: NowOptions) -> [NowStep] {
    var steps: [NowStep] = []
    for day in trip.days {
        for entry in schedule(day, in: trip, options: options.schedule).entries
        where !entry.isCancelled && entry.stayRole != .leave {
            steps.append(NowStep(
                item: entry.item, dayId: day.id, start: entry.start, end: entry.end, isFixed: entry.isFixed,
                leg: entry.legBefore, bookingStatus: entry.bookingStatus, anchor: entry.anchor,
                bufferMinutes: entry.bufferMinutes, leaveBy: entry.leaveBy,
                isAlreadyThere: entry.isAlreadyThere, travelIsEstimate: entry.travelIsEstimate,
                isUntimed: entry.isUntimed, stayRole: entry.stayRole, origin: entry.origin,
                journeyTiming: entry.journeyTiming))
        }
    }
    // Stable sort by start instant: ties keep day and display order.
    var sorted = steps.enumerated()
        .sorted { ($0.element.start.instant, $0.offset) < ($1.element.start.instant, $1.offset) }
        .map(\.element)
    // How long each "Go to" stays next once the item before it is over.
    for index in sorted.indices where sorted[index].isUntimed {
        let start = sorted[index].start
        var until = LocalTime(day: start.day.adding(days: 1), hour: 4, minute: 0, zone: start.zone)?.instant
            ?? start.instant.addingTimeInterval(12 * 3600)
        if let following = sorted[(index + 1)...].first(where: { !$0.isUntimed }) {
            until = min(until, following.leaveBy ?? following.start.instant)
        }
        sorted[index].pendingUntil = max(until, start.instant)
    }
    return sorted
}

private func nowState(at instant: Date, steps: [NowStep]) -> NowState {
    let current = steps.last { $0.start.instant <= instant && instant < $0.end.instant }
    // A "Go to" whose moment has come stays next until it lapses; otherwise the next item to start.
    let pending = steps.first {
        $0.isUntimed && $0.start.instant <= instant && instant < ($0.pendingUntil ?? $0.start.instant)
    }
    let next = pending ?? steps.first { $0.start.instant > instant }
    let leaveBy = next?.leaveBy
    let pastLeaveBy = leaveBy.map { instant >= $0 } ?? false

    var target: Date?
    var kind: CountdownKind?
    if next?.isUntimed == true {
        // No countdown for a stay: the card says "Next" and how long the way there takes.
    } else if let next, pastLeaveBy {
        (target, kind) = (next.start.instant, .start)
    } else if let current, current.isFixed {
        if let leaveBy, leaveBy < current.end.instant {
            (target, kind) = (leaveBy, .leaveBy)
        } else {
            (target, kind) = (current.end.instant, .end)
        }
    } else if let next {
        if let leaveBy {
            (target, kind) = (leaveBy, .leaveBy)
        } else {
            (target, kind) = (next.start.instant, .start)
        }
    } else if let current {
        (target, kind) = (current.end.instant, .end)
    }

    let phase: NowPhase
    if next != nil, pastLeaveBy {
        phase = .leaveNow
    } else if current != nil {
        phase = .inProgress
    } else if next != nil {
        phase = steps.contains { $0.start.instant <= instant } ? .free : .upcoming
    } else {
        phase = .finished
    }

    return NowState(
        from: instant, phase: phase, current: current, next: next, leaveBy: leaveBy,
        countdownTarget: target, countdown: kind, nextConfirmed: next?.isConfirmed,
        travelIsEstimate: leaveBy != nil && next?.travelIsEstimate == true)
}

private func sameContent(_ a: NowState, _ b: NowState) -> Bool {
    a.phase == b.phase && a.current == b.current && a.next == b.next && a.leaveBy == b.leaveBy
        && a.countdownTarget == b.countdownTarget && a.countdown == b.countdown
        && a.nextConfirmed == b.nextConfirmed && a.travelIsEstimate == b.travelIsEstimate
}
