import Foundation

// When to leave for a step: one answer for every surface. The scheduler puts it in
// `ScheduledItem.leaveBy`, and leave reminders, the now engine's countdown, the widget snapshot
// and the Live Activity all read it from there. For a fixed-time item with a planned journey it
// is that journey's planned departure, the same moment the step detail shows as "Leave about"
// before the journey is started; otherwise the scheduler's estimate (start - travel - buffer).

extension JourneyRules {
    /// A journey's planned departure decides the leave time only when it falls within this many
    /// hours before the item starts. A journey planned for another time (the item was moved after
    /// it was planned) would otherwise set off a reminder hours or days off; the estimate stands.
    public static let journeyLeaveWindowHours = 12

    /// The planned journey that decides when to leave for `entry`, or nil when the scheduler's
    /// estimate stands.
    ///
    /// Only an item with its own fixed time (`hasFixedTime`: not a stay step, a plan with no time,
    /// a landing or an arrival) whose journey has legs counts. The timing is
    /// `timing(of:now:arriveBy:)` with no `now`, over every leg whatever its status, so it is the
    /// plan itself and does not move once the person sets off: a timed ride anchors it (the walks
    /// before it counted back from its departure), else the arrive-by target with every leg's
    /// length known. The person's own edits count as they do for "Leave about": a ride time or
    /// minutes they entered, a walk's minutes, legs they added, removed or reordered. Nil when
    /// nothing anchors the time (an Apple Maps ride with no minutes), or the departure is not in
    /// the `journeyLeaveWindowHours` before the start.
    public static func leaveTiming(for entry: ScheduledItem, in trip: EffectiveTrip) -> JourneyTiming? {
        guard hasFixedTime(entry), !entry.isAlreadyThere,
              let journey = trip.journeys[entry.item.id], !journey.legs.isEmpty else { return nil }
        var legs = journey.legs
        for index in legs.indices { legs[index].status = .upcoming }
        guard let timing = timing(of: legs, now: nil, arriveBy: planTime(for: entry, in: trip).arrivalTarget)
        else { return nil }
        let start = entry.start.instant
        guard timing.start < start,
              start.timeIntervalSince(timing.start) <= Double(journeyLeaveWindowHours) * 3600 else { return nil }
        return timing
    }
}

extension Journey {
    /// The person has set off: a leg is under way or done. No "leave now" reminder is due then.
    public var isUnderWay: Bool { legs.contains { $0.isActive || $0.isDone } }
}
