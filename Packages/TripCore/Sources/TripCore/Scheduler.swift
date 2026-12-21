import Foundation

// MARK: - Options and results

public struct ScheduleOptions: Sendable, Hashable {
    /// Where the cursor starts on a day whose first item is flexible, in the day's zone.
    public var dayStartHour: Int
    public var dayStartMinute: Int
    /// End of the day window, used only for the trailing free block.
    public var dayEndHour: Int
    public var dayEndMinute: Int
    /// Gaps shorter than this are not reported as free blocks (60 by default: a shorter gap is
    /// slack between plans, not time worth offering to fill).
    public var minimumFreeMinutes: Int
    /// Walking speed for estimated legs.
    public var walkMetersPerMinute: Double
    /// Shortest estimated leg.
    public var minimumWalkMinutes: Int
    /// No walking estimate is made beyond this distance (the leg is then unknown, not hours
    /// long). Nil removes the cap.
    public var maxWalkEstimateMeters: Double?
    /// An estimated leg (`source: .estimate`) never puts the leave-by more than this many
    /// minutes before the start: its travel time is cut so that travel plus buffer stays within
    /// it. When the buffer alone is longer (the airport's 180), the buffer is kept and the
    /// estimate adds at most this many minutes on top. Stored legs are never capped. Nil
    /// removes the cap.
    public var maxEstimatedLeadMinutes: Int?
    /// Leave-by buffers: `leave-by = start - leg minutes - buffer` (when no planned journey sets
    /// the leave-by; see `JourneyRules.leaveTiming`).
    public var airportBufferMinutes: Int
    public var meetingBufferMinutes: Int
    public var defaultBufferMinutes: Int

    public init(
        dayStartHour: Int = 9,
        dayStartMinute: Int = 0,
        dayEndHour: Int = 22,
        dayEndMinute: Int = 0,
        minimumFreeMinutes: Int = 60,
        walkMetersPerMinute: Double = 80,
        minimumWalkMinutes: Int = 3,
        maxWalkEstimateMeters: Double? = 5000,
        maxEstimatedLeadMinutes: Int? = 120,
        airportBufferMinutes: Int = 180,
        meetingBufferMinutes: Int = 10,
        defaultBufferMinutes: Int = 5
    ) {
        self.dayStartHour = dayStartHour
        self.dayStartMinute = dayStartMinute
        self.dayEndHour = dayEndHour
        self.dayEndMinute = dayEndMinute
        self.minimumFreeMinutes = minimumFreeMinutes
        self.walkMetersPerMinute = walkMetersPerMinute
        self.minimumWalkMinutes = minimumWalkMinutes
        self.maxWalkEstimateMeters = maxWalkEstimateMeters
        self.maxEstimatedLeadMinutes = maxEstimatedLeadMinutes
        self.airportBufferMinutes = airportBufferMinutes
        self.meetingBufferMinutes = meetingBufferMinutes
        self.defaultBufferMinutes = defaultBufferMinutes
    }

    public static let standard = ScheduleOptions()
}

/// One day laid out on the clock. Derived every time; never stored.
public struct DaySchedule: Sendable, Hashable {
    public var dayId: String
    public var date: CalendarDate
    public var zone: String
    /// Where the day starts from: the place of the stay covering the night before, if any.
    public var originPlaceId: String?
    /// The day's items in display order, each with its derived times.
    public var entries: [ScheduledItem]
    /// Unclaimed time, in chronological order.
    public var freeBlocks: [FreeBlock]

    public init(
        dayId: String, date: CalendarDate, zone: String, originPlaceId: String? = nil,
        entries: [ScheduledItem] = [], freeBlocks: [FreeBlock] = []
    ) {
        self.dayId = dayId
        self.date = date
        self.zone = zone
        self.originPlaceId = originPlaceId
        self.entries = entries
        self.freeBlocks = freeBlocks
    }
}

public struct ScheduledItem: Sendable, Hashable, Identifiable {
    public var id: String { item.id }
    public var item: PlanItem
    /// For a fixed item, exactly its own times. For a flexible item, derived from the cursor,
    /// shown in the zone of its place (or the day's zone).
    public var start: LocalTime
    public var end: LocalTime
    public var isFixed: Bool
    /// The travel needed to get here from the previous place; nil when unknown or not needed.
    public var legBefore: TransitLeg?
    /// Set on a fixed item that cannot be reached in time after the item before it.
    public var conflict: ScheduleConflict?
    public var bookingStatus: BookingStatus?
    /// Which moment of its booking the item stands for.
    public var anchor: BookingAnchor?
    /// The item's booking is cancelled. It is listed but takes no time and gets no leg.
    public var isCancelled: Bool
    /// Slack kept before the start: airport 180, a booked train 15 (bus 20, 10 more when its
    /// tickets have to be collected), meeting point 10, otherwise 5; 0 for arrivals and when you
    /// are already there.
    public var bufferMinutes: Int
    /// When to leave. For a fixed-time item with a planned journey, that journey's planned
    /// departure (`journeyTiming`, see `JourneyRules.leaveTiming`), the same moment as the step's
    /// "Leave about"; otherwise `start - leg minutes - buffer`. Nil for arrivals (you are already
    /// on the way), for items at the place you are already at (nothing to leave for) and for
    /// cancelled items. Reminders, the countdown, the widgets and the Live Activity all use it.
    public var leaveBy: Date?
    /// The planned journey whose departure is `leaveBy`; nil when `leaveBy` is the estimate.
    public var journeyTiming: JourneyTiming?
    /// The item happens where the previous one (or the night's stay) left you, for example
    /// checking out of the hotel you slept in: no leg, no buffer, no leave-by.
    public var isAlreadyThere: Bool
    /// The leave-by rests on an estimated leg (`legBefore.source == .estimate`), possibly cut
    /// to `ScheduleOptions.maxEstimatedLeadMinutes`. False when a planned journey sets it.
    public var travelIsEstimate: Bool
    /// A stay step ("Go to" or "Leave") or a plan whose time is not set yet: no clock time of its
    /// own, no leave-by, no conflict, no reminder. `start` and `end` are both the moment it comes up in the day's order (the end of
    /// the item before it), for ordering only; the app shows no time for it. A planned ride
    /// (`estimatedRideMinutes`) ends that many minutes later.
    public var isUntimed: Bool
    /// For a ride planned but not bought yet with no arrival time: about how long it takes
    /// (`EffectiveTrip.estimatedRideMinutes`). The ride holds the day that long, so the step
    /// after it ("Go to" the next stay) comes up after it; the ticket's times replace it.
    public var estimatedRideMinutes: Int?
    /// The stay role, for a stay step.
    public var stayRole: StayRole?
    /// Where the traveller is when the item comes up: the place the item before it left them at,
    /// or the airport of a flight that just landed. Nil when unknown.
    public var origin: StepOrigin?
    /// Set on the landing row of a flight (see `LandingRow`): derived from the booking, not stored
    /// in the day's order. The item's id is `LandingRow.itemId(forBooking:)`.
    public var landingBookingId: String?
    /// True for a derived landing row.
    public var isLanding: Bool { landingBookingId != nil }
    /// A plan whose time is not set yet (`PlanItem.awaitsTime`): untimed like a stay step, shown
    /// with a "Time not set" prompt instead of a time.
    public var isTimeNotSet: Bool { isUntimed && stayRole == nil && item.awaitsTime }

    public init(
        item: PlanItem, start: LocalTime, end: LocalTime, isFixed: Bool, legBefore: TransitLeg? = nil,
        conflict: ScheduleConflict? = nil, bookingStatus: BookingStatus? = nil, anchor: BookingAnchor? = nil,
        isCancelled: Bool = false, bufferMinutes: Int = 0, leaveBy: Date? = nil,
        isAlreadyThere: Bool = false, travelIsEstimate: Bool = false,
        isUntimed: Bool = false, stayRole: StayRole? = nil, origin: StepOrigin? = nil,
        landingBookingId: String? = nil
    ) {
        self.landingBookingId = landingBookingId
        self.isUntimed = isUntimed
        self.stayRole = stayRole
        self.origin = origin
        self.item = item
        self.start = start
        self.end = end
        self.isFixed = isFixed
        self.legBefore = legBefore
        self.conflict = conflict
        self.bookingStatus = bookingStatus
        self.anchor = anchor
        self.isCancelled = isCancelled
        self.bufferMinutes = bufferMinutes
        self.leaveBy = leaveBy
        self.isAlreadyThere = isAlreadyThere
        self.travelIsEstimate = travelIsEstimate
    }
}

/// Where the traveller is before an item.
public enum StepOrigin: Sendable, Hashable {
    /// At a known place.
    case place(String)
    /// At the arrival airport of a flight that just landed (flights carry no place of their own).
    case airport(Airport)
}

public struct ScheduleConflict: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// The gap before the fixed item is shorter than the travel time to it.
        case tight
        /// The fixed item starts before the previous item ends.
        case overlap
    }

    public var kind: Kind
    /// The item before, which runs into this one.
    public var withItemId: String
    /// How many minutes later the fixed item would have to start to be reachable.
    public var minutesShort: Int

    public init(kind: Kind, withItemId: String, minutesShort: Int) {
        self.kind = kind
        self.withItemId = withItemId
        self.minutesShort = minutesShort
    }
}

/// Time nothing claims: "Free 12:30 to 18:00". The block ends when you have to leave for the
/// next item (its travel time and, for a fixed item, its buffer are already taken off). Times
/// are in the zone the traveller is in at that point of the day.
public struct FreeBlock: Sendable, Hashable {
    public var start: LocalTime
    public var end: LocalTime
    public var minutes: Int
    /// The item before the block; nil for the stretch from the start of the day.
    public var afterItemId: String?
    /// The item after the block; nil for the stretch to the end of the day.
    public var beforeItemId: String?

    public init(start: LocalTime, end: LocalTime, minutes: Int, afterItemId: String? = nil, beforeItemId: String? = nil) {
        self.start = start
        self.end = end
        self.minutes = minutes
        self.afterItemId = afterItemId
        self.beforeItemId = beforeItemId
    }
}

// MARK: - Legs

extension EffectiveTrip {
    /// The travel leg from one place to another.
    ///
    /// 1. A stored leg for exactly `(from, to)`; an owner leg beats a pack leg.
    /// 2. A stored leg for `(to, from)`: its minutes and mode, no steps, `source: .estimate`.
    /// 3. A walking estimate from the great-circle distance when both places have coordinates
    ///    (about 80 m per minute, at least 3 minutes), `source: .estimate`.
    /// 4. Otherwise nil: the travel time is unknown.
    public func leg(from fromPlaceId: String, to toPlaceId: String, options: ScheduleOptions = .standard) -> TransitLeg? {
        guard fromPlaceId != toPlaceId else { return nil }
        let direct = legs.filter { $0.fromPlaceId == fromPlaceId && $0.toPlaceId == toPlaceId && $0.source != .estimate }
        if let stored = direct.first(where: { $0.source == .owner }) ?? direct.first {
            return stored
        }
        let estimateId = "estimate:\(fromPlaceId)>\(toPlaceId)"
        let reverse = legs.filter { $0.fromPlaceId == toPlaceId && $0.toPlaceId == fromPlaceId && $0.source != .estimate }
        if let stored = reverse.first(where: { $0.source == .owner }) ?? reverse.first {
            return TransitLeg(
                id: estimateId, fromPlaceId: fromPlaceId, toPlaceId: toPlaceId,
                mode: stored.mode, minutes: stored.minutes, source: .estimate)
        }
        guard let from = places[fromPlaceId], let to = places[toPlaceId],
              let fromLat = from.lat, let fromLon = from.lon, let toLat = to.lat, let toLon = to.lon,
              options.walkMetersPerMinute > 0 else { return nil }
        let meters = greatCircleMeters(fromLat: fromLat, fromLon: fromLon, toLat: toLat, toLon: toLon)
        if let cap = options.maxWalkEstimateMeters, meters > cap { return nil }
        let minutes = max(options.minimumWalkMinutes, Int((meters / options.walkMetersPerMinute).rounded(.up)))
        return TransitLeg(
            id: estimateId, fromPlaceId: fromPlaceId, toPlaceId: toPlaceId,
            mode: .walk, minutes: minutes, source: .estimate)
    }
}

/// Haversine distance on a sphere of radius 6,371 km.
public func greatCircleMeters(fromLat: Double, fromLon: Double, toLat: Double, toLon: Double) -> Double {
    let radius = 6_371_000.0
    let phi1 = fromLat * .pi / 180
    let phi2 = toLat * .pi / 180
    let deltaPhi = (toLat - fromLat) * .pi / 180
    let deltaLambda = (toLon - fromLon) * .pi / 180
    let a = sin(deltaPhi / 2) * sin(deltaPhi / 2)
        + cos(phi1) * cos(phi2) * sin(deltaLambda / 2) * sin(deltaLambda / 2)
    return radius * 2 * atan2(sqrt(a), sqrt(1 - a))
}

// MARK: - Scheduler

/// Lays one day out on the clock from its item order.
///
/// A cursor walks the items. A flexible item starts at the cursor plus the travel time to it
/// (or at its preferred start, if that is later) and runs for its minutes. A fixed item stays
/// exactly where it is; if the item before it leaves too little time it is flagged `tight`
/// (gap shorter than the travel time) or `overlap` (it starts before the previous item ends),
/// and never moved. Gaps of at least `minimumFreeMinutes` become `FreeBlock`s, including the
/// stretch from the day start to the first item and from the last item to the day end. Each
/// entry also carries its leave-by instant: for a fixed-time item with a planned journey, the
/// journey's planned departure (`JourneyRules.leaveTiming`), otherwise `start - leg minutes -
/// buffer`. The free block before an item ends at that leave-by.
///
/// The cursor starts at the day's start hour, at the place of the stay covering the night
/// before (when there is one), so the first item gets a leg too; an overnight flight from an
/// earlier day that is still in the air holds the day until it lands, where it lands. A day with
/// no items is one free block. Items whose booking is cancelled are listed but take no time.
/// Stay steps ("Go to", "Leave") and plans whose time is not set yet (`PlanItem.awaitsTime`) are
/// untimed: they come up at the cursor, take no time and never cause or receive a conflict (see
/// `StaySteps`, `UntimedPlans`).
public func schedule(_ day: Day, in trip: EffectiveTrip, options: ScheduleOptions = .standard) -> DaySchedule {
    let dayStart = day.time(hour: options.dayStartHour, minute: options.dayStartMinute)
    let dayZone = dayStart.timeZone
    let minimumFree = Double(max(options.minimumFreeMinutes, 1)) * 60
    let origin = originPlaceId(for: day, in: trip)

    var entries: [ScheduledItem] = []
    var freeBlocks: [FreeBlock] = []
    var cursor = dayStart.instant
    var currentPlace = origin
    var currentAirport: Airport?
    // The item before in display order (free blocks hang after it) ...
    var previousId: String?
    // ... and the last item that takes time (fixed or flexible). Conflicts are measured against
    // it; a stay step never causes one.
    var previousTimedId: String?
    // The zone the traveller is in: the day's zone until an item ends somewhere else.
    var currentZone = dayZone

    // An item from an earlier day that runs past this day's start (an overnight flight) holds
    // the day until it ends: the day starts when it lands, where it lands.
    if let carried = carriedOverItem(into: day, after: dayStart.instant, in: trip) {
        cursor = carried.end.instant
        currentZone = carried.end.timeZone
        previousTimedId = carried.item.id
        let booking = trip.booking(for: carried.item)
        let anchor = trip.anchor(of: carried.item)
        let arrival = arrivalPlaceId(of: carried.item, booking: booking)
        currentPlace = placeAfter(carried.item, booking: booking, anchor: anchor, arrivalPlace: arrival, current: currentPlace)
        if currentPlace == nil, case .flight(let flight)? = booking?.details { currentAirport = flight.to }
    }

    func addFree(from: Date, to: Date, after: String?, before: String?) {
        guard to.timeIntervalSince(from) >= minimumFree else { return }
        freeBlocks.append(FreeBlock(
            start: LocalTime(instant: from, zone: currentZone),
            end: LocalTime(instant: to, zone: currentZone),
            minutes: Int(to.timeIntervalSince(from) / 60),
            afterItemId: after, beforeItemId: before))
    }

    // Flights that land on this day show a derived "Land at" row before everything else.
    let landings = LandingRow.rows(for: day, in: trip)
    var landingByItemId: [String: Booking] = [:]
    var itemIds = day.itemIds
    for landing in landings {
        landingByItemId[landing.item.id] = landing.booking
        itemIds.insert(landing.item.id, at: LandingRow.index(of: landing.item, in: itemIds, trip: trip))
    }
    func lookup(_ id: String) -> PlanItem? { landings.first { $0.item.id == id }?.item ?? trip.items[id] }

    for itemId in itemIds {
        guard let item = lookup(itemId) else { continue }
        let booking = trip.booking(for: item)
        let anchor = trip.anchor(of: item)
        let itemZone = trip.place(for: item).flatMap { TimeZone(identifier: $0.zone) } ?? dayZone

        if booking?.status == .cancelled {
            let start = item.timing.fixedStart ?? LocalTime(instant: cursor, zone: itemZone)
            entries.append(ScheduledItem(
                item: item, start: start, end: item.timing.fixedEnd ?? start, isFixed: item.timing.isFixed,
                bookingStatus: booking?.status, anchor: anchor, isCancelled: true))
            continue
        }

        let arrivalPlace = arrivalPlaceId(of: item, booking: booking)
        var leg: TransitLeg?
        if let from = currentPlace, let to = arrivalPlace {
            leg = trip.leg(from: from, to: to, options: options)
        }
        let originHere: StepOrigin? = currentPlace.map { .place($0) } ?? currentAirport.map { .airport($0) }

        // A stay step takes no time: it comes up where the item before it ended. "Go to" moves
        // the traveller to the stay (the cursor moves on by the travel time when it is known);
        // "Leave" happens where they slept.
        if let role = trip.stayRole(of: item) {
            let isAlreadyThere = currentPlace != nil && currentPlace == arrivalPlace
            let stepLeg = isAlreadyThere ? nil : leg
            var travelMinutes = stepLeg?.minutes ?? 0
            if stepLeg?.source == .estimate, let cap = options.maxEstimatedLeadMinutes {
                travelMinutes = min(travelMinutes, cap)
            }
            let at = LocalTime(instant: cursor, zone: currentZone)
            entries.append(ScheduledItem(
                item: item, start: at, end: at, isFixed: false, legBefore: stepLeg,
                bookingStatus: booking?.status, anchor: anchor, bufferMinutes: 0, leaveBy: nil,
                isAlreadyThere: isAlreadyThere, travelIsEstimate: stepLeg?.source == .estimate,
                isUntimed: true, stayRole: role, origin: originHere))
            if role == .goTo { cursor = cursor.addingTimeInterval(Double(travelMinutes) * 60) }
            previousId = item.id
            if let arrivalPlace { currentPlace = arrivalPlace; currentAirport = nil }
            continue
        }

        // A plan whose time is not set yet (a train to be booked later): it comes up where the
        // item before it ended, takes no time, has no leave-by and never causes or receives a
        // conflict. Afterwards the traveller is where it leads (a ride's destination when the
        // booking names one, else unknown), so no walk is guessed across it.
        if item.awaitsTime {
            let at = LocalTime(instant: cursor, zone: currentZone)
            // A ride planned but not bought yet takes about its usual time, so the next stay is
            // reached after it; any other such plan takes no time.
            let estimate = trip.estimatedRideMinutes(of: booking)
            if let estimate { cursor = cursor.addingTimeInterval(Double(estimate) * 60) }
            var scheduled = ScheduledItem(
                item: item, start: at, end: LocalTime(instant: cursor, zone: currentZone), isFixed: false,
                bookingStatus: booking?.status, anchor: anchor, bufferMinutes: 0, leaveBy: nil,
                isUntimed: true, origin: originHere)
            scheduled.estimatedRideMinutes = estimate
            entries.append(scheduled)
            previousId = item.id
            currentPlace = placeAfter(item, booking: booking, anchor: anchor, arrivalPlace: arrivalPlace, current: currentPlace)
            currentAirport = nil
            continue
        }

        // A derived landing row: the flight's arrival, a fixed point at the landing time. It
        // takes no time, has no leave-by and never causes a conflict; it sets where and when the
        // day starts (at the airport).
        if let landed = landingByItemId[item.id], case .flight(let flight) = landed.details {
            cursor = max(cursor, flight.scheduledArrive.instant)
            entries.append(ScheduledItem(
                item: item, start: flight.scheduledArrive, end: flight.scheduledArrive, isFixed: true,
                bookingStatus: booking?.status, anchor: .flightArrival, origin: originHere,
                landingBookingId: landed.id))
            currentZone = flight.scheduledArrive.timeZone
            previousId = item.id
            previousTimedId = item.id
            currentPlace = nil
            currentAirport = flight.to
            continue
        }

        let isArrival = anchor?.isArrival == true
        // Already where the item happens (checking out of the stay you slept in): nothing to
        // leave for, so no buffer and no leave-by; the countdown runs to the start.
        let isAlreadyThere = !isArrival && currentPlace != nil && currentPlace == arrivalPlace
        let buffer = isAlreadyThere ? 0 : bufferMinutes(for: item, booking: booking, anchor: anchor, options: options)
        let travelIsEstimate = leg?.source == .estimate
        var travelMinutes = leg?.minutes ?? 0
        if travelIsEstimate, let cap = options.maxEstimatedLeadMinutes {
            // Ordinary items: travel + buffer stays within the cap. A buffer that is already
            // longer (the airport's) is kept, and the estimate adds at most the cap on top.
            travelMinutes = min(travelMinutes, max(0, buffer < cap ? cap - buffer : cap))
        }
        let travel = Double(travelMinutes) * 60

        switch item.timing {
        case .fixed(let start, let end):
            let startInstant = start.instant
            // An end before the start is ignored: the item is then a point in time.
            var endTime = end.flatMap { $0.instant >= startInstant ? $0 : nil } ?? start
            // A planned ride with a departure but no arrival yet: about its usual time.
            let estimate = endTime.instant == startInstant ? trip.estimatedRideMinutes(of: booking) : nil
            if let estimate {
                endTime = LocalTime(instant: startInstant.addingTimeInterval(Double(estimate) * 60), zone: start.timeZone)
            }
            let estimatedLeaveBy = startInstant.addingTimeInterval(-travel - Double(buffer) * 60)
            var scheduled = ScheduledItem(
                item: item, start: start, end: endTime, isFixed: true, legBefore: leg,
                bookingStatus: booking?.status, anchor: anchor,
                bufferMinutes: buffer, leaveBy: isArrival || isAlreadyThere ? nil : estimatedLeaveBy,
                isAlreadyThere: isAlreadyThere, travelIsEstimate: travelIsEstimate && leg != nil,
                origin: originHere)
            scheduled.estimatedRideMinutes = estimate
            // A planned journey to it decides when to leave (its "Leave about"), not the estimate.
            if scheduled.leaveBy != nil, let timing = JourneyRules.leaveTiming(for: scheduled, in: trip) {
                scheduled.leaveBy = timing.start
                scheduled.journeyTiming = timing
                scheduled.travelIsEstimate = false
            }
            let leaveBy = scheduled.journeyTiming?.start ?? estimatedLeaveBy
            var conflict: ScheduleConflict?
            if let previousTimedId {
                let reachable = cursor.addingTimeInterval(travel)
                if startInstant < cursor {
                    conflict = ScheduleConflict(
                        kind: .overlap, withItemId: previousTimedId,
                        minutesShort: minutesUp(reachable.timeIntervalSince(startInstant)))
                } else if startInstant < reachable {
                    conflict = ScheduleConflict(
                        kind: .tight, withItemId: previousTimedId,
                        minutesShort: minutesUp(reachable.timeIntervalSince(startInstant)))
                } else {
                    addFree(from: cursor, to: leaveBy, after: previousId, before: item.id)
                }
                cursor = max(cursor, endTime.instant)
            } else {
                addFree(from: cursor, to: leaveBy, after: previousId, before: item.id)
                cursor = previousId == nil ? endTime.instant : max(cursor, endTime.instant)
            }
            scheduled.conflict = conflict
            entries.append(scheduled)

        case .flexible(let minutes, let preferredStart):
            var startInstant = cursor.addingTimeInterval(travel)
            if let preferred = preferredStart?.instant {
                startInstant = previousId == nil && previousTimedId == nil ? preferred : max(startInstant, preferred)
            }
            // No time of its own: the words of the title may say when it belongs ("Evening ...").
            // That only holds it back; it still follows earlier items that run late.
            if preferredStart == nil, let hint = TimeOfDayHint.hint(for: item),
               let hinted = LocalTime(day: day.date, hour: hint.hour, minute: hint.minute, zone: itemZone.identifier) {
                startInstant = max(startInstant, hinted.instant)
            }
            addFree(from: cursor, to: startInstant.addingTimeInterval(-travel), after: previousId, before: item.id)
            let endInstant = startInstant.addingTimeInterval(Double(max(minutes, 0)) * 60)
            cursor = endInstant
            entries.append(ScheduledItem(
                item: item,
                start: LocalTime(instant: startInstant, zone: itemZone),
                end: LocalTime(instant: endInstant, zone: itemZone),
                isFixed: false, legBefore: leg, bookingStatus: booking?.status, anchor: anchor,
                bufferMinutes: buffer,
                leaveBy: isAlreadyThere ? nil : startInstant.addingTimeInterval(-travel - Double(buffer) * 60),
                isAlreadyThere: isAlreadyThere, travelIsEstimate: travelIsEstimate, origin: originHere))
        }

        previousId = item.id
        previousTimedId = item.id
        if let last = entries.last { currentZone = last.end.timeZone }
        currentPlace = placeAfter(item, booking: booking, anchor: anchor, arrivalPlace: arrivalPlace, current: currentPlace)
        if currentPlace != nil {
            currentAirport = nil
        } else if case .flight(let flight)? = booking?.details {
            currentAirport = flight.to
        } else {
            currentAirport = nil
        }
    }

    // The day window closes at the end hour on the day's date, read where the traveller now is.
    let dayEnd = LocalTime(
        day: day.date, hour: options.dayEndHour, minute: options.dayEndMinute, zone: currentZone.identifier)
        ?? day.time(hour: options.dayEndHour, minute: options.dayEndMinute)
    addFree(from: cursor, to: dayEnd.instant, after: previousId, before: nil)

    return DaySchedule(
        dayId: day.id, date: day.date, zone: day.zone, originPlaceId: origin,
        entries: entries, freeBlocks: freeBlocks)
}

// MARK: - Places along the day

/// Where you have to be for an item: its own place, else the booking's meeting or departure place.
private func arrivalPlaceId(of item: PlanItem, booking: Booking?) -> String? {
    if let placeId = item.placeId { return placeId }
    switch booking?.details {
    case .activity(let activity): return activity.meetingPlaceId
    case .transport(let transport): return transport.fromPlaceId
    default: return nil
    }
}

/// Where you are once an item is over. A ride ends at its destination when the booking names
/// one and at an unknown place otherwise, so no walking leg is ever guessed across a journey.
private func placeAfter(
    _ item: PlanItem, booking: Booking?, anchor: BookingAnchor?, arrivalPlace: String?, current: String?
) -> String? {
    if anchor?.isArrival == true { return arrivalPlace }
    if case .transport(let transport)? = booking?.details { return transport.toPlaceId }
    if item.kind == .flight || item.kind == .transport || booking?.type == .flight { return nil }
    return arrivalPlace ?? current
}

/// The latest-ending fixed item listed on an earlier day that is still under way at `dayStart`
/// and ends before this day is over (an overnight flight landing in the morning).
private func carriedOverItem(into day: Day, after dayStart: Date, in trip: EffectiveTrip) -> (item: PlanItem, end: LocalTime)? {
    guard let index = trip.days.firstIndex(where: { $0.id == day.id }), index > 0 else { return nil }
    let dayOver = LocalTime(day: day.date.adding(days: 1), hour: 0, minute: 0, zone: day.zone)?.instant
        ?? dayStart.addingTimeInterval(15 * 3600)
    var best: (item: PlanItem, end: LocalTime)?
    for earlier in trip.days[..<index] {
        for id in earlier.itemIds {
            guard let item = trip.items[id], case .fixed(let start, let end?) = item.timing,
                  trip.stayRole(of: item) == nil, trip.booking(for: item)?.status != .cancelled,
                  start.instant < dayStart, end.instant > dayStart, end.instant < dayOver else { continue }
            if best == nil || end.instant > best!.end.instant { best = (item, end) }
        }
    }
    return best
}

/// The place of the stay whose check-in to check-out span covers 04:00 on this day.
private func originPlaceId(for day: Day, in trip: EffectiveTrip) -> String? {
    let reference = day.time(hour: 4).instant
    var best: (booking: Booking, checkIn: Date)?
    for id in trip.bookings.keys.sorted() {
        guard let booking = trip.bookings[id], booking.status != .cancelled,
              case .stay(let stay) = booking.details else { continue }
        let checkIn = stay.checkIn.instant
        guard checkIn <= reference, reference < stay.checkOut.instant else { continue }
        if best == nil || checkIn > best!.checkIn { best = (booking, checkIn) }
    }
    guard let stay = best?.booking else { return nil }
    let linked = trip.items.keys.sorted().compactMap { trip.items[$0] }
        .filter { $0.bookingId == stay.id && $0.placeId != nil }
    let goToItem = linked.first { trip.stayRole(of: $0) == .goTo }
    return (goToItem ?? linked.first)?.placeId
}

/// Airport 180 for a flight departure; a booked ride's boarding time (train 15, bus 20, 10 more
/// when its tickets have to be collected, see `JourneyRules.rideBufferMinutes`); meeting point
/// 10, otherwise 5; nothing for an arrival.
private func bufferMinutes(
    for item: PlanItem, booking: Booking?, anchor: BookingAnchor?, options: ScheduleOptions
) -> Int {
    if anchor?.isArrival == true { return 0 }
    if item.timing.isFixed, item.kind == .flight || booking?.type == .flight {
        return options.airportBufferMinutes
    }
    if item.timing.isFixed, anchor == .transportDeparture, case .transport(let ride)? = booking?.details, ride.mode != .walk {
        return JourneyRules.rideBufferMinutes(ride, title: item.title)
    }
    if anchor == .activityMeeting { return options.meetingBufferMinutes }
    return options.defaultBufferMinutes
}

private func minutesUp(_ seconds: TimeInterval) -> Int {
    Int((seconds / 60).rounded(.up))
}
