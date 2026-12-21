import Foundation

// The day as a list of steps on one line, the way a transit app lists directions: the landing,
// each leg of a journey, the place it leads to, booked items with their times, and thin "free"
// separators. Pure: derived from the schedule and the overlay every time, nothing stored but the
// person's statuses.

// MARK: - Steps

/// One step of a day, in order.
public struct DayStep: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// The derived "Land at" row of a flight (`entry` is set).
        case landing
        /// An item of the day without a journey: a booked item, a plan, a stay step (`entry`).
        case item
        /// One leg of the journey to `itemId`.
        case leg(JourneyLeg, itemId: String, index: Int)
        /// A change between two rides with no walk of its own ("Change at Shinjuku").
        case transfer(at: String, itemId: String)
        /// The item a journey leads to, after its legs (`entry` is set).
        case arrival
        /// Time with nothing planned, between two steps.
        case free(FreeBlock)
    }

    public var id: String
    public var kind: Kind
    /// The scheduled item for landing, item and arrival steps; for a leg, the item it leads to.
    public var entry: ScheduledItem?

    public init(id: String, kind: Kind, entry: ScheduledItem? = nil) {
        self.id = id
        self.kind = kind
        self.entry = entry
    }

    public var leg: JourneyLeg? {
        if case .leg(let leg, _, _) = kind { return leg }
        return nil
    }

    /// The item whose journey a leg, transfer or arrival belongs to; the item itself otherwise.
    public var itemId: String? {
        switch kind {
        case .leg(_, let itemId, _), .transfer(_, let itemId): return itemId
        case .landing, .item, .arrival: return entry?.item.id
        case .free: return nil
        }
    }

    /// Whether the person can start and stop this step: legs, landings and items. An arrival
    /// (reached through its legs), a transfer and free time cannot.
    public var isStartable: Bool {
        switch kind {
        case .leg, .landing: return true
        case .item: return entry.map { !$0.isCancelled } ?? false
        case .transfer, .arrival, .free: return false
        }
    }

    /// The step's status: a leg's own, an item's from the overlay, an arrival's from its legs
    /// (done when every leg is). Free time and transfers read as upcoming.
    public func status(in trip: EffectiveTrip) -> JourneyLegStatus {
        switch kind {
        case .leg(let leg, _, _): return leg.status
        case .landing, .item: return trip.stepStatuses[id] ?? .upcoming
        case .arrival:
            guard let itemId = entry?.item.id, let journey = trip.journeys[itemId] else { return .upcoming }
            return journey.isFinished ? .done : .upcoming
        case .transfer, .free: return .upcoming
        }
    }
}

/// A top-level step with the steps under it: a journey's legs (and transfers) under the item they
/// lead to; every other step stands alone with no children.
public struct DayStepGroup: Sendable, Hashable, Identifiable {
    public var parent: DayStep
    public var children: [DayStep]
    public var id: String { parent.id }

    public init(parent: DayStep, children: [DayStep] = []) {
        self.parent = parent
        self.children = children
    }

    /// The legs among the children.
    public var legs: [JourneyLeg] { children.compactMap(\.leg) }
}

public enum DaySteps {
    /// Two levels: each journey's legs and transfers become the children of its arrival step,
    /// which takes their place in the day; other steps are groups of their own.
    public static func groups(_ steps: [DayStep]) -> [DayStepGroup] {
        var result: [DayStepGroup] = []
        var pending: [DayStep] = []
        for step in steps {
            switch step.kind {
            case .leg, .transfer:
                pending.append(step)
            case .arrival:
                result.append(DayStepGroup(parent: step, children: pending))
                pending = []
            default:
                result += pending.map { DayStepGroup(parent: $0) }
                pending = []
                result.append(DayStepGroup(parent: step))
            }
        }
        return result + pending.map { DayStepGroup(parent: $0) }
    }

    /// The steps of a scheduled day. An item with a journey becomes its legs (a change between
    /// two rides with no walk between them gets a transfer step) followed by an arrival step; any
    /// other item is one step (a landing row is a landing step). Free blocks after an item follow
    /// it; the block before the first item is left out. Cancelled items have no journey.
    public static func steps(for plan: DaySchedule, in trip: EffectiveTrip) -> [DayStep] {
        var result: [DayStep] = []
        for entry in plan.entries {
            let id = entry.item.id
            if !entry.isCancelled, let journey = trip.journeys[id], !journey.legs.isEmpty {
                for (index, leg) in journey.legs.enumerated() {
                    if leg.kind == .ride, index > 0, journey.legs[index - 1].kind == .ride {
                        let at = leg.from?.name ?? journey.legs[index - 1].to?.name ?? ""
                        result.append(DayStep(id: "transfer:" + leg.id, kind: .transfer(at: at, itemId: id), entry: entry))
                    }
                    result.append(DayStep(id: leg.id, kind: .leg(leg, itemId: id, index: index), entry: entry))
                }
                result.append(DayStep(id: "arrival:" + id, kind: .arrival, entry: entry))
            } else {
                result.append(DayStep(id: id, kind: entry.isLanding ? .landing : .item, entry: entry))
            }
            for block in plan.freeBlocks where block.afterItemId == id {
                guard let block = freeBlock(block, before: plan, in: trip) else { continue }
                result.append(DayStep(id: "free:\(block.start.local)", kind: .free(block)))
            }
        }
        return result
    }

    /// A free block cut to end when the journey to the item after it sets off (an arrive-by plan
    /// can leave earlier than the scheduler's estimate); nil when too little is left.
    static func freeBlock(_ block: FreeBlock, before plan: DaySchedule, in trip: EffectiveTrip) -> FreeBlock? {
        guard let nextId = block.beforeItemId, let journey = trip.journeys[nextId],
              let entry = plan.entries.first(where: { $0.item.id == nextId }), !entry.isCancelled,
              let timing = JourneyRules.timing(of: journey, for: entry, in: trip, now: nil),
              timing.start < block.end.instant else { return block }
        let end = max(timing.start, block.start.instant)
        let minutes = Int(end.timeIntervalSince(block.start.instant) / 60)
        guard minutes >= ScheduleOptions.standard.minimumFreeMinutes else { return nil }
        var cut = block
        cut.end = LocalTime(instant: end, zone: block.end.timeZone)
        cut.minutes = minutes
        return cut
    }

    /// The step after `stepId` that the person can start and has not finished, if any.
    public static func nextStartable(after stepId: String, in steps: [DayStep], trip: EffectiveTrip) -> DayStep? {
        guard let index = steps.firstIndex(where: { $0.id == stepId }) else { return nil }
        return steps[(index + 1)...].first { $0.isStartable && $0.status(in: trip) != .done }
    }

    /// The steps a short list shows (the small sheet): from `anchorId` on, the steps the person
    /// can start and has not finished, at most `limit`. The anchor is the active step, else the
    /// step last under way (stopped or just finished), so the list stays where the person is
    /// in the day instead of jumping back to an earlier step nobody ticked off (a landing row,
    /// say). With no anchor on this day, or nothing left after it, the day's first such steps.
    public static func upNext(
        in steps: [DayStep], trip: EffectiveTrip, anchorId: String?, limit: Int = 2
    ) -> [DayStep] {
        func open(_ step: DayStep) -> Bool { step.isStartable && step.status(in: trip) != .done }
        if let anchorId, let index = steps.firstIndex(where: { $0.id == anchorId }) {
            let fromAnchor = steps[index...].filter(open).prefix(limit)
            if !fromAnchor.isEmpty { return Array(fromAnchor) }
        }
        return Array(steps.filter(open).prefix(limit))
    }
}

// MARK: - The collapsed sheet

/// One row of the collapsed sheet: a step the person can start, or a whole journey folded into
/// the row of the item it leads to with a one-line summary of its legs.
public struct UpNextRow: Sendable, Hashable, Identifiable {
    /// The landing or item step; for a journey, its arrival ("Go to ...") step.
    public var step: DayStep
    /// A journey's legs the person has not finished, in order. Empty for any other row.
    public var legs: [DayStep]
    /// "Skyliner → JR → Keiō · 87 min" for a journey with planned legs, else nil.
    public var summary: String?

    public var id: String { step.id }
    /// What Start begins on this row: a journey's first open leg, else the step itself.
    public var startStep: DayStep { legs.first ?? step }

    public init(step: DayStep, legs: [DayStep] = [], summary: String? = nil) {
        self.step = step
        self.legs = legs
        self.summary = summary
    }
}

extension DaySteps {
    /// How many rows the collapsed sheet shows when nothing is under way.
    public static let collapsedRowLimit = 4

    /// The rows of the collapsed sheet: `upNext` (anchored on the active or last step), with each
    /// journey's open legs folded into one row for the item they lead to. `minutes` gives a walk
    /// its own estimate (a routed time) when the leg carries none; `now` makes the total count
    /// from the present for today.
    public static func upNextRows(
        in steps: [DayStep], trip: EffectiveTrip, anchorId: String?, limit: Int = collapsedRowLimit,
        now: Date? = nil, minutes: (JourneyLeg) -> Int? = { _ in nil }
    ) -> [UpNextRow] {
        let open = upNext(in: steps, trip: trip, anchorId: anchorId, limit: max(steps.count, 1))
        var rows: [UpNextRow] = []
        var folded: Set<String> = []
        for step in open {
            guard rows.count < limit else { break }
            guard case .leg(_, let itemId, _) = step.kind else {
                rows.append(UpNextRow(step: step))
                continue
            }
            guard folded.insert(itemId).inserted else { continue }
            guard let arrival = steps.first(where: { $0.id == "arrival:" + itemId }),
                  let journey = trip.journeys[itemId] else {
                rows.append(UpNextRow(step: step))
                continue
            }
            rows.append(UpNextRow(
                step: arrival, legs: open.filter { $0.itemId == itemId && $0.leg != nil },
                summary: journeySummary(of: journey.legs.filter { !$0.isDone }, now: now, minutes: minutes)))
        }
        return rows
    }

    /// The names of the rides in order joined by arrows, then the time: "Skyliner → JR → Keiō ·
    /// 87 min". A journey with no ride reads "Walk · 12 min". Nil without legs.
    public static func journeySummary(
        of legs: [JourneyLeg], now: Date? = nil, minutes fallback: (JourneyLeg) -> Int? = { _ in nil }
    ) -> String? {
        guard !legs.isEmpty else { return nil }
        let rides = legs.filter { $0.kind == .ride }.map { leg -> String in
            for name in [leg.line, leg.operatorName] {
                if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return shortLineName(name) }
            }
            return "Train"
        }
        let route = rides.isEmpty ? "Walk" : rides.joined(separator: " → ")
        let total = JourneyRules.timing(of: legs, now: now, minutes: fallback)?.minutes
            ?? legs.reduce(0) { $0 + (JourneyRules.minutes(of: $1, fallback: fallback($1)) ?? 0) }
        guard total > 0 else { return route }
        return route + " · " + minutesText(total)
    }

    /// "Keikyū Airport Line" reads "Keikyū Airport" on a single line; a name that is only "Line"
    /// stays whole.
    static func shortLineName(_ name: String) -> String {
        for suffix in [" Line", " line"] where name.hasSuffix(suffix) && name.count > suffix.count + 1 {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    /// "87 min" under two hours, then "2 h 5 min".
    static func minutesText(_ minutes: Int) -> String {
        guard minutes >= 120 else { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }
}

// MARK: - Statuses of item steps

extension EffectiveTrip {
    /// The item step (landing or item) the person has started, if any.
    public var activeStepId: String? {
        stepStatuses.keys.sorted().first { stepStatuses[$0] == .active }
    }
}

extension Edits {
    /// Starts an item step (a landing row or an item of the trip). Any other active step or leg
    /// in the trip goes back to upcoming.
    public mutating func activateStep(_ stepId: String, base: Pack) throws(EditError) {
        try requireStep(stepId, base: base)
        deactivateAllLegs()
        stepStatuses[stepId] = .active
    }

    /// Sets an item step back to upcoming.
    public mutating func deactivateStep(_ stepId: String) {
        if stepStatuses[stepId] == .active { stepStatuses[stepId] = nil }
    }

    /// Marks an item step done.
    public mutating func markStepDone(_ stepId: String, base: Pack) throws(EditError) {
        try requireStep(stepId, base: base)
        stepStatuses[stepId] = .done
    }

    /// Forgets an item step's status (upcoming again).
    public mutating func resetStep(_ stepId: String) {
        stepStatuses[stepId] = nil
    }

    private func requireStep(_ stepId: String, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        if trip.items[stepId] != nil { return }
        if let bookingId = LandingRow.bookingId(fromItemId: stepId), trip.bookings[bookingId] != nil { return }
        throw .itemNotFound(stepId)
    }
}

// MARK: - Timing

/// When the rest of a journey starts and ends.
public struct JourneyTiming: Sendable, Hashable {
    public var start: Date
    public var arrival: Date
    public var minutes: Int { max(0, Int((arrival.timeIntervalSince(start) / 60).rounded())) }

    public init(start: Date, arrival: Date) {
        self.start = start
        self.arrival = arrival
    }
}

extension JourneyRules {
    /// Minutes a leg takes: its own `minutes`, else a ride's departure to arrival, else
    /// `fallback` (a walking route's time, say), else a walking estimate from its ends.
    public static func minutes(of leg: JourneyLeg, fallback: Int? = nil) -> Int? {
        if let minutes = leg.minutes { return minutes }
        if let departs = leg.departs, let arrives = leg.arrives {
            return max(0, Int((arrives.instant.timeIntervalSince(departs.instant) / 60).rounded()))
        }
        if let fallback { return fallback }
        if leg.kind == .walk, let meters = leg.straightMeters { return walkMinutes(meters: meters * 1.25) }
        return nil
    }

    /// The time the legs not yet done take and when they end. A timed ride anchors the plan: the
    /// walks before it are counted back from its departure. From `now` (when given and later),
    /// the person catches a ride whose departure is still ahead and otherwise needs as long as
    /// the ride takes; an active ride ends at its arrival. With no timed ride, `arriveBy` (a
    /// journey to a fixed time) anchors it when every leg's length is known: leave so as to get
    /// there by then. Nil when every leg is done, or when nothing anchors the time and no `now`
    /// is given.
    public static func timing(
        of legs: [JourneyLeg], now: Date?, arriveBy: Date? = nil, minutes fallback: (JourneyLeg) -> Int? = { _ in nil }
    ) -> JourneyTiming? {
        let remaining = legs.filter { !$0.isDone }
        guard !remaining.isEmpty else { return nil }
        func length(_ leg: JourneyLeg) -> TimeInterval { TimeInterval((minutes(of: leg, fallback: fallback(leg)) ?? 0) * 60) }
        var planned: Date?
        if let anchor = remaining.firstIndex(where: { $0.kind == .ride && $0.departs != nil }),
           let departs = remaining[anchor].departs?.instant {
            planned = departs.addingTimeInterval(-remaining[..<anchor].reduce(0) { $0 + length($1) })
        } else if let arriveBy, remaining.allSatisfy({ minutes(of: $0, fallback: fallback($0)) != nil }) {
            planned = arriveBy.addingTimeInterval(-remaining.reduce(0) { $0 + length($1) })
        }
        let start: Date
        switch (planned, now) {
        case (let planned?, let now?): start = remaining[0].isActive ? now : max(planned, now)
        case (let planned?, nil): start = planned
        case (nil, let now?): start = now
        case (nil, nil): return nil
        }
        var cursor = start
        for leg in remaining {
            if leg.kind == .ride, let departs = leg.departs?.instant, let arrives = leg.arrives?.instant {
                if leg.isActive {
                    cursor = max(cursor, arrives)
                } else if departs >= cursor.addingTimeInterval(-60) {
                    cursor = arrives
                } else {
                    cursor = cursor.addingTimeInterval(arrives.timeIntervalSince(departs))
                }
            } else {
                cursor = cursor.addingTimeInterval(length(leg))
            }
        }
        return JourneyTiming(start: start, arrival: cursor)
    }
}

extension JourneyLeg {
    /// Stops along the ride still before the person's own (from the timetable), at `now`: all of
    /// them before departure, none once the last one is passed. Nil when the stops or their times
    /// are not known.
    public func stopsBeforeYours(at now: Date) -> Int? {
        guard kind == .ride, !intermediateStops.isEmpty else { return nil }
        let times = intermediateStops.compactMap(\.arrives)
        guard times.count == intermediateStops.count else { return nil }
        return times.filter { $0.instant > now }.count
    }
}
