import Foundation

// What the home screen widgets read: a small JSON snapshot the app writes to the App Group
// whenever the trip, a day's schedule or the step under way changes. It holds only what a widget
// shows on a locked phone: step titles, times, kinds and statuses, each night's stay name with
// its check-in time, and for a flight its airline, number, airports, terminals and seat
// (`WidgetFlight`). Never notes, booking references, addresses, hosts, door codes or anything
// from the vault. Times are absolute instants, so the widget works out "next" and "leave in" by
// itself at any moment, without the app running.

// MARK: - Snapshot

public struct WidgetSnapshot: Codable, Sendable, Hashable {
    public static let schemaVersion = 1

    public var schema: Int
    public var generatedAt: Date
    public var tripTitle: String
    /// Midnight at the start of the trip's first day, in that day's zone.
    public var tripStart: Date
    /// Midnight after the trip's last day, in that day's zone.
    public var tripEnd: Date
    /// The trip's first step with a time (the flight out, say): the countdown before the trip.
    public var departure: WidgetStep?
    public var days: [WidgetDay]
    /// Seconds the app's test clock adds to the real one ("Pretend it is…", debug builds only);
    /// always 0 in release builds. The widget shows the moment the app shows.
    public var clockOffset: TimeInterval

    public init(
        schema: Int = WidgetSnapshot.schemaVersion, generatedAt: Date, tripTitle: String, tripStart: Date,
        tripEnd: Date, departure: WidgetStep? = nil, days: [WidgetDay], clockOffset: TimeInterval = 0
    ) {
        self.schema = schema
        self.generatedAt = generatedAt
        self.tripTitle = tripTitle
        self.tripStart = tripStart
        self.tripEnd = tripEnd
        self.departure = departure
        self.days = days
        self.clockOffset = clockOffset
    }
}

public struct WidgetDay: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var date: CalendarDate
    /// 1-based position in the trip.
    public var number: Int
    public var city: String
    public var zone: String
    /// Midnight to midnight in the day's zone.
    public var start: Date
    public var end: Date
    /// The day's steps in order (free time and changes between rides left out).
    public var steps: [WidgetStep]
    /// Where the person sleeps after this day, if a stay covers the night.
    public var stay: WidgetStay?

    public init(
        id: String, date: CalendarDate, number: Int, city: String, zone: String, start: Date, end: Date,
        steps: [WidgetStep], stay: WidgetStay? = nil
    ) {
        self.id = id
        self.date = date
        self.number = number
        self.city = city
        self.zone = zone
        self.start = start
        self.end = end
        self.steps = steps
        self.stay = stay
    }

    public var doneCount: Int { steps.filter { $0.status == .done }.count }
}

public struct WidgetStep: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable {
        /// A flight's "Land at" row.
        case landing
        /// A booked item or a plan.
        case item
        /// "Go to <stay>" or "Leave <stay>".
        case stay
        /// Legs of a journey.
        case walk, ride, other
        /// The place a journey leads to, after its legs.
        case arrival

        /// Whether the person starts this step (an arrival is reached through its legs).
        public var isStartable: Bool { self != .arrival }
    }

    public enum Status: String, Codable, Sendable, Hashable {
        case upcoming, active, done
    }

    public var id: String
    public var dayId: String
    public var kind: Kind
    public var title: String
    /// An SF Symbol name.
    public var symbol: String
    /// Nil for a step with no clock time (a stay step, a plan whose time is not set, a walk
    /// with nothing to time it from).
    public var start: Date?
    public var end: Date?
    /// "14:05", in the step's own zone. Nil when `start` is.
    public var timeText: String?
    /// When to set off for it; nil when there is nothing to leave for.
    public var leaveBy: Date?
    /// A short second line: line and direction of a ride, a flight's number and terminal.
    public var detail: String?
    /// Where it is, when the title does not say.
    public var area: String?
    /// For a ride: the line colour as hex (`"#FF9500"`).
    public var lineColor: String?
    public var status: Status
    /// A plan whose day is known but whose time is not yet ("Time not set").
    public var isTimeNotSet: Bool
    /// For a flight's take-off step: the flight, for the widgets' flight card. Absent in
    /// snapshots written before it existed (they still decode).
    public var flight: WidgetFlight?

    public init(
        id: String, dayId: String, kind: Kind, title: String, symbol: String, start: Date? = nil, end: Date? = nil,
        timeText: String? = nil, leaveBy: Date? = nil, detail: String? = nil, area: String? = nil,
        lineColor: String? = nil, status: Status = .upcoming, isTimeNotSet: Bool = false, flight: WidgetFlight? = nil
    ) {
        self.flight = flight
        self.id = id
        self.dayId = dayId
        self.kind = kind
        self.title = title
        self.symbol = symbol
        self.start = start
        self.end = end
        self.timeText = timeText
        self.leaveBy = leaveBy
        self.detail = detail
        self.area = area
        self.lineColor = lineColor
        self.status = status
        self.isTimeNotSet = isTimeNotSet
    }

    /// The moment the countdown runs to: the leave-by, else the start.
    public var setOffAt: Date? { leaveBy ?? start }
}

/// The stay covering a night. Its name and check-in time only: the door code and any private
/// note stay in the app.
public struct WidgetStay: Codable, Sendable, Hashable {
    public var bookingId: String
    public var name: String
    public var checkIn: Date
    /// "15:00", in the stay's zone.
    public var checkInText: String
    public var checkOutText: String
    /// The night the person checks in (else a later night of the same stay).
    public var isCheckInNight: Bool
    /// The "Go to <stay>" step, for the link into the app.
    public var goToStepId: String?
    public var goToDayId: String?

    public init(
        bookingId: String, name: String, checkIn: Date, checkInText: String, checkOutText: String,
        isCheckInNight: Bool, goToStepId: String? = nil, goToDayId: String? = nil
    ) {
        self.bookingId = bookingId
        self.name = name
        self.checkIn = checkIn
        self.checkInText = checkInText
        self.checkOutText = checkOutText
        self.isCheckInNight = isCheckInNight
        self.goToStepId = goToStepId
        self.goToDayId = goToDayId
    }
}

// MARK: - Building it from the trip

extension WidgetSnapshot {
    /// The snapshot of `trip`. Nil for a trip with no days.
    public static func make(
        from trip: EffectiveTrip, generatedAt: Date, clockOffset: TimeInterval = 0, options: ScheduleOptions = .standard
    ) -> WidgetSnapshot? {
        guard let first = trip.days.first, let last = trip.days.last,
              let tripStart = midnight(of: first.date, zone: first.zone),
              let tripEnd = midnight(of: last.date.adding(days: 1), zone: last.zone) else { return nil }
        var days: [WidgetDay] = []
        for (index, day) in trip.days.enumerated() {
            guard let start = midnight(of: day.date, zone: day.zone),
                  let end = midnight(of: day.date.adding(days: 1), zone: day.zone) else { continue }
            let plan = schedule(day, in: trip, options: options)
            let steps = DaySteps.steps(for: plan, in: trip).flatMap { widgetSteps(for: $0, day: day, in: trip) }
            days.append(WidgetDay(
                id: day.id, date: day.date, number: index + 1, city: day.city, zone: day.zone,
                start: start, end: end, steps: steps, stay: stay(forNightOf: day, in: trip)))
        }
        let departure = days.lazy.flatMap(\.steps).first { $0.start != nil }
        return WidgetSnapshot(
            generatedAt: generatedAt, tripTitle: trip.title, tripStart: tripStart, tripEnd: tripEnd,
            departure: departure, days: days, clockOffset: clockOffset)
    }

    static func midnight(of date: CalendarDate, zone: String) -> Date? {
        LocalTime(day: date, hour: 0, minute: 0, zone: zone)?.instant
    }

    private static func widgetSteps(for step: DayStep, day: Day, in trip: EffectiveTrip) -> [WidgetStep] {
        let status = WidgetStep.Status(step.status(in: trip))
        switch step.kind {
        case .free, .transfer:
            return []
        case .landing:
            guard let entry = step.entry else { return [] }
            var detail: [String] = []
            if let bookingId = entry.landingBookingId, case .flight(let flight)? = trip.bookings[bookingId]?.details {
                detail.append(flight.number)
                if let terminal = flight.to.terminal?.trimmingCharacters(in: .whitespaces), !terminal.isEmpty {
                    detail.append(terminal.lowercased().hasPrefix("terminal") ? terminal : "Terminal \(terminal)")
                }
            }
            return [WidgetStep(
                id: step.id, dayId: day.id, kind: .landing, title: entry.item.title, symbol: "airplane.arrival",
                start: entry.start.instant, end: nil, timeText: entry.start.timeText,
                detail: detail.isEmpty ? nil : detail.joined(separator: " · "), status: status)]
        case .item, .arrival:
            guard let entry = step.entry else { return [] }
            let role = trip.stayRole(of: entry.item)
            let title = itemTitle(entry.item, role: role, in: trip)
            let timed = !entry.isUntimed && !entry.isCancelled
            let place = trip.destinationPlace(of: entry.item)?.name
            let kind: WidgetStep.Kind = step.kind == .arrival ? .arrival : (role != nil ? .stay : .item)
            var end: Date?
            if timed, entry.end.instant > entry.start.instant { end = entry.end.instant }
            var flight: WidgetFlight?
            if entry.item.kind == .flight, !entry.isCancelled, trip.anchor(of: entry.item) != .flightArrival,
               let booking = trip.booking(for: entry.item), case .flight(let details) = booking.details {
                flight = WidgetFlight(booking: booking, flight: details, leaveBy: entry.leaveBy)
            }
            return [WidgetStep(
                id: step.id, dayId: day.id, kind: kind, title: title,
                symbol: role.map { $0 == .leave ? "door.left.hand.open" : "house.fill" } ?? symbol(for: entry.item.kind),
                start: timed ? entry.start.instant : nil, end: end, timeText: timed ? entry.start.timeText : nil,
                leaveBy: kind == .arrival ? nil : entry.leaveBy,
                detail: entry.isCancelled ? "Cancelled" : nil,
                area: place.flatMap { title.localizedCaseInsensitiveContains($0) ? nil : $0 },
                status: status, isTimeNotSet: entry.isTimeNotSet, flight: flight)]
        case .leg(let leg, let itemId, let index):
            guard let journey = trip.journeys[itemId] else { return [] }
            let times = legTimes(journey.legs, journeyStart: step.entry?.leaveBy)
            let (start, end) = index < times.count ? times[index] : (nil, nil)
            let zone = leg.departs?.zone ?? day.zone
            return [WidgetStep(
                id: step.id, dayId: day.id, kind: WidgetStep.Kind(leg.kind), title: legTitle(leg), symbol: legSymbol(leg.kind),
                start: start, end: end, timeText: start.flatMap { LocalTime(instant: $0, zone: zone)?.timeText },
                leaveBy: start, detail: legDetail(leg), lineColor: leg.kind == .ride ? leg.lineColor : nil,
                status: status)]
        }
    }

    /// When each leg of a journey starts and ends. A timed ride anchors the plan: the legs before
    /// it are counted back from its departure, the ones after it follow on. With no timed ride
    /// the legs follow on from `journeyStart` (the journey's leave-by), else they have no times.
    static func legTimes(_ legs: [JourneyLeg], journeyStart: Date?) -> [(start: Date?, end: Date?)] {
        var result = [(start: Date?, end: Date?)](repeating: (nil, nil), count: legs.count)
        func length(_ leg: JourneyLeg) -> TimeInterval? { JourneyRules.minutes(of: leg).map { TimeInterval($0 * 60) } }
        var cursor: Date? = journeyStart
        var from = 0
        if let anchor = legs.firstIndex(where: { $0.kind == .ride && $0.departs != nil }), let departs = legs[anchor].departs?.instant {
            var back = departs
            for index in stride(from: anchor - 1, through: 0, by: -1) {
                guard let length = length(legs[index]) else { break }
                result[index] = (back.addingTimeInterval(-length), back)
                back = back.addingTimeInterval(-length)
            }
            cursor = departs
            from = anchor
        }
        for index in legs.indices where index >= from {
            let leg = legs[index]
            if leg.kind == .ride, let departs = leg.departs?.instant {
                let end = leg.arrives?.instant ?? length(leg).map { departs.addingTimeInterval($0) }
                result[index] = (departs, end)
                cursor = end
            } else if let start = cursor {
                let end = length(leg).map { start.addingTimeInterval($0) }
                result[index] = (start, end)
                cursor = end
            }
        }
        return result
    }

    /// "Skyliner to Ueno", "Walk to Ueno Station", or the text of another kind of leg.
    static func legTitle(_ leg: JourneyLeg) -> String {
        guard leg.kind == .ride, let line = leg.line?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return leg.title }
        guard let to = leg.to?.name.trimmingCharacters(in: .whitespaces), !to.isEmpty else { return line }
        return "\(line) to \(to)"
    }

    static func legDetail(_ leg: JourneyLeg) -> String? {
        var parts: [String] = []
        switch leg.kind {
        case .ride:
            if let from = leg.from?.name, !from.isEmpty { parts.append("from \(from)") }
            if let direction = leg.direction.map({ TransitousPlan.displayHeadsign($0) })?.trimmingCharacters(in: .whitespaces), !direction.isEmpty {
                parts.append(direction.lowercased().hasPrefix("for ") || direction.lowercased().hasPrefix("toward") ? direction : "toward \(direction)")
            }
            if let stops = leg.stops, stops > 0 { parts.append(stops == 1 ? "1 stop" : "\(stops) stops") }
        case .walk:
            if let minutes = JourneyRules.minutes(of: leg) { parts.append("\(minutes) min walk") }
        default:
            break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func legSymbol(_ kind: JourneyLegKind) -> String {
        switch kind {
        case .walk: return "figure.walk"
        case .ride: return "tram.fill"
        case .other, .unknown: return "ellipsis.circle"
        }
    }

    private static func itemTitle(_ item: PlanItem, role: StayRole?, in trip: EffectiveTrip) -> String {
        if let role, case .stay(let stay)? = trip.booking(for: item)?.details {
            return StaySteps.title(for: role, name: stay.name)
        }
        return item.title
    }

    private static func symbol(for kind: ItemKind) -> String {
        switch kind {
        case .flight: return "airplane"
        case .stay: return "bed.double.fill"
        case .activity: return "ticket.fill"
        case .transport: return "tram.fill"
        case .plan: return "mappin.and.ellipse"
        case .note: return "note.text"
        case .unknown: return "square.dashed"
        }
    }

    /// The stay whose nights include the night after `day` (check-in on or before the day,
    /// check-out after it). Cancelled stays are left out.
    static func stay(forNightOf day: Day, in trip: EffectiveTrip) -> WidgetStay? {
        let candidates = trip.bookings.values.sorted { $0.id < $1.id }.compactMap { booking -> (Booking, StayDetails)? in
            guard booking.status != .cancelled, case .stay(let stay) = booking.details,
                  stay.checkIn.day <= day.date, day.date < stay.checkOut.day else { return nil }
            return (booking, stay)
        }
        // A night with two stays (a booking overlap) shows the one checked into last.
        guard let (booking, stay) = candidates.max(by: { $0.1.checkIn.instant < $1.1.checkIn.instant }) else { return nil }
        let goTo = trip.staySteps(forBooking: booking.id).first { trip.stayRole(of: $0) == .goTo }
        return WidgetStay(
            bookingId: booking.id, name: stay.name, checkIn: stay.checkIn.instant, checkInText: stay.checkIn.timeText,
            checkOutText: stay.checkOut.dateText + ", " + stay.checkOut.timeText,
            isCheckInNight: stay.checkIn.day == day.date, goToStepId: goTo?.id,
            goToDayId: goTo.flatMap { trip.day(containing: $0.id)?.id })
    }
}

extension WidgetStep.Status {
    init(_ status: JourneyLegStatus) {
        switch status {
        case .active: self = .active
        case .done: self = .done
        default: self = .upcoming
        }
    }
}

extension WidgetStep.Kind {
    init(_ kind: JourneyLegKind) {
        switch kind {
        case .walk: self = .walk
        case .ride: self = .ride
        default: self = .other
        }
    }
}

// MARK: - Reading it at a moment

/// What the widgets show at one moment.
public struct WidgetMoment: Sendable, Hashable {
    public enum Phase: Sendable, Hashable {
        /// Before the trip's first day: a countdown to `snapshot.departure`.
        case beforeTrip
        case during
        /// After the trip's last day.
        case afterTrip
    }

    public var phase: Phase
    /// The day shown: the day of the step under way, else the day the moment falls on.
    public var day: WidgetDay?
    /// The step the person has started, if any.
    public var current: WidgetStep?
    /// The next step to start: on `day`, else the first step of a later day.
    public var next: WidgetStep?
    /// Where the night is spent: `day`'s stay, or before the trip, the first night's.
    public var stay: WidgetStay?
}

extension WidgetSnapshot {
    /// What holds at `date` (already on the app's clock: add `clockOffset` to the real time).
    ///
    /// The step under way is the one the person started. Otherwise the next step is the first one
    /// after the last step the person finished that has not passed: a timed step passes when it
    /// ends (five minutes after its start when it has no end), an untimed one when a later timed
    /// step of the day has started.
    public func moment(at date: Date) -> WidgetMoment {
        if date < tripStart {
            return WidgetMoment(phase: .beforeTrip, day: nil, current: nil, next: departure,
                                stay: days.lazy.compactMap(\.stay).first)
        }
        let activeDay = days.first { $0.steps.contains { $0.status == .active } }
        if date >= tripEnd, activeDay == nil {
            return WidgetMoment(phase: .afterTrip, day: nil, current: nil, next: nil, stay: nil)
        }
        guard let day = activeDay ?? days.last(where: { $0.start <= date }) ?? days.first,
              let dayIndex = days.firstIndex(of: day) else {
            return WidgetMoment(phase: .afterTrip, day: nil, current: nil, next: nil, stay: nil)
        }
        let current = day.steps.first { $0.status == .active }
        var next = Self.nextStep(in: day.steps, at: date)
        if next == nil {
            next = days[(dayIndex + 1)...].lazy.compactMap { Self.nextStep(in: $0.steps, at: date) }.first
        }
        return WidgetMoment(phase: .during, day: day, current: current, next: next, stay: day.stay)
    }

    /// A timed step with no end stays "now" this long after its start.
    static let momentaryGrace: TimeInterval = 5 * 60

    /// The next step of one day at `date` (see `moment(at:)`).
    static func nextStep(in steps: [WidgetStep], at date: Date) -> WidgetStep? {
        if let active = steps.firstIndex(where: { $0.status == .active }) {
            return steps[(active + 1)...].first { $0.kind.isStartable && $0.status != .done }
        }
        let lastDone = steps.lastIndex { $0.status == .done }
        let from = lastDone.map { $0 + 1 } ?? 0
        guard from < steps.count else { return nil }
        for index in from..<steps.count {
            let step = steps[index]
            guard step.kind.isStartable, step.status != .done else { continue }
            if let start = step.start {
                if (step.end ?? start.addingTimeInterval(Self.momentaryGrace)) > date { return step }
            } else {
                let overtaken = steps[(index + 1)...].contains { later in later.start.map { $0 <= date } ?? false }
                if !overtaken { return step }
            }
        }
        return nil
    }

    /// The moments after `date` at which what a widget shows changes: every minute for the
    /// first `minuteWindow` (the "leave in N min" countdown), then each step boundary (a
    /// leave-by, a start, an end), each midnight and the trip's start and end, up to
    /// `horizon` later, at most `limit` of them. `date` itself comes first.
    public func timelineDates(
        from date: Date, minuteWindow: TimeInterval = 3 * 3600, horizon: TimeInterval = 24 * 3600, limit: Int = 300
    ) -> [Date] {
        let end = date.addingTimeInterval(horizon)
        var instants: Set<Date> = [tripStart, tripEnd]
        for day in days {
            instants.insert(day.start)
            instants.insert(day.end)
            for step in day.steps {
                let passes = step.end ?? step.start?.addingTimeInterval(Self.momentaryGrace)
                for instant in [step.leaveBy, step.start, passes].compactMap({ $0 }) { instants.insert(instant) }
            }
        }
        // Whole minutes from the next minute boundary, so "in 12 min" turns over on the minute.
        func addMinutes(from first: Date, to last: Date) {
            var minute = Date(timeIntervalSinceReferenceDate: (first.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
            while minute < last {
                instants.insert(minute)
                minute = minute.addingTimeInterval(60)
            }
        }
        if date < tripStart, let target = departure?.setOffAt, target > date {
            // Before the trip the hero counts down to the departure: whole hours back from it
            // while it is far off ("about 5 h"), then every minute for the last `minuteWindow`.
            var mark = target
            while mark > date {
                if mark <= end { instants.insert(mark) }
                mark = mark.addingTimeInterval(-3600)
            }
            addMinutes(from: max(date.addingTimeInterval(60), target.addingTimeInterval(-minuteWindow)), to: min(end, target))
        } else {
            addMinutes(from: date.addingTimeInterval(1), to: min(end, date.addingTimeInterval(minuteWindow)))
        }
        // The flight card: its phases, its countdowns (by the minute for their last
        // `WidgetText.flightMinuteWindow`) and the plane moving along the route every 10 minutes.
        for flight in flightSteps.compactMap(\.flight) where flight.from.at.addingTimeInterval(-24 * 3600) < end && flight.to.at > date {
            let takeOff = flight.from.at, landing = flight.to.at
            for instant in [takeOff.addingTimeInterval(-WidgetFlight.boardingLead), takeOff, landing,
                            landing.addingTimeInterval(WidgetFlight.landedGrace), flight.leaveBy].compactMap({ $0 }) {
                instants.insert(instant)
            }
            for target in [flight.leaveBy, takeOff, landing].compactMap({ $0 }) where target > date {
                addMinutes(from: max(date.addingTimeInterval(1), target.addingTimeInterval(-WidgetText.flightMinuteWindow)), to: min(end, target))
            }
            var mark = takeOff.addingTimeInterval(600)
            while mark < min(landing, end) {
                if mark > date { instants.insert(mark) }
                mark = mark.addingTimeInterval(600)
            }
        }
        let later = instants.filter { $0 > date && $0 <= end }.sorted()
        return [date] + later.prefix(max(0, limit - 1))
    }
}

// MARK: - Words

public enum WidgetText {
    /// "12 min", "1 h 5 min", "3 h".
    public static func duration(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int((interval / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// The countdown line for the next step at `now`: "Leave in 12 min", "Leave now", "Lands in
    /// 40 min", "Starts in 2 h", "Now", or "Time not set" for a plan without a time. Nil for an
    /// untimed step with nothing to say.
    public static func countdown(for step: WidgetStep, at now: Date) -> String? {
        if step.isTimeNotSet { return "Time not set" }
        if step.status == .active { return "Under way" }
        guard let start = step.start else { return nil }
        if let leaveBy = step.leaveBy, step.kind != .landing {
            if now < leaveBy { return "Leave in " + duration(leaveBy.timeIntervalSince(now)) }
            if now < start { return "Leave now" }
        } else if now < start {
            return (step.kind == .landing ? "Lands in " : "Starts in ") + duration(start.timeIntervalSince(now))
        }
        return "Now"
    }

    /// The big countdown before the trip: "12 min", "1 h 5 min" inside 3 hours, "about 5 h" up to
    /// two days out (whole hours, rounded up: it turns over on the hour), then "N days".
    public static func heroCountdown(to target: Date, from now: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: target)).day ?? 0
        let interval = target.timeIntervalSince(now)
        if days >= 2 { return "\(days) days" }
        if interval >= 3 * 3600 { return "about \(Int((interval / 3600).rounded(.up))) h" }
        return duration(interval)
    }

    /// Before the trip: "in 3 days", "tomorrow", "in 5 h", "in 20 min".
    public static func untilTrip(_ start: Date, from now: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: start)).day ?? 0
        if days >= 2 { return "in \(days) days" }
        let interval = start.timeIntervalSince(now)
        if days == 1 && interval > 12 * 3600 { return "tomorrow" }
        return "in " + duration(interval)
    }
}
