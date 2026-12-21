import Foundation

// The flight behind a widget step, for the widgets' flight card: the airline and number, both
// airports with their local times, and the terminal, gate and seat when known. Never the booking
// reference, the passengers or anything from the vault.

/// A flight as the widgets show it. Every field past the number is optional or derived, so a
/// snapshot written before a field existed still decodes.
public struct WidgetFlight: Codable, Sendable, Hashable {
    /// One end of the flight.
    public struct End: Codable, Sendable, Hashable {
        /// The IATA code ("NRT"); empty when only the city is known.
        public var code: String
        public var city: String
        /// The terminal's number or letter ("1"), nil when unknown.
        public var terminal: String?
        /// Take-off or landing.
        public var at: Date
        /// The airport's zone, for its local clock time.
        public var zone: String

        public init(code: String, city: String, terminal: String? = nil, at: Date, zone: String) {
            self.code = code
            self.city = city
            self.terminal = terminal
            self.at = at
            self.zone = zone
        }

        /// The code, or the city when there is no code.
        public var label: String { code.isEmpty ? city : code }

        /// The airport's local time: "8:50 PM".
        public var timeText: String { local?.timeText ?? "" }

        /// The airport's local date.
        public var day: CalendarDate? { local?.day }

        var local: LocalTime? { LocalTime(instant: at, zone: zone) }
    }

    /// The airline's name ("Sample Air"), nil when the booking does not say.
    public var airline: String?
    /// "SA 123".
    public var number: String
    public var from: End
    public var to: End
    public var gate: String?
    public var seat: String?
    /// When to leave for the airport; nil when there is nothing to leave for (a connection).
    public var leaveBy: Date?

    public init(
        airline: String? = nil, number: String, from: End, to: End, gate: String? = nil, seat: String? = nil,
        leaveBy: Date? = nil
    ) {
        self.airline = airline
        self.number = number
        self.from = from
        self.to = to
        self.gate = gate
        self.seat = seat
        self.leaveBy = leaveBy
    }
}

// MARK: - Building it from a booking

extension WidgetFlight {
    /// The flight of a flight booking, on the scheduled times. Empty strings become nil.
    public init(booking: Booking, flight: FlightDetails, leaveBy: Date?) {
        func clean(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
            return text
        }
        func end(_ airport: Airport, _ time: LocalTime) -> End {
            End(code: airport.iata.trimmingCharacters(in: .whitespaces).uppercased(),
                city: airport.city.trimmingCharacters(in: .whitespaces),
                terminal: airport.terminalNumber?.uppercased(), at: time.instant, zone: time.zone)
        }
        self.init(
            airline: clean(booking.provider), number: clean(flight.number) ?? "",
            from: end(flight.from, flight.scheduledDepart), to: end(flight.to, flight.scheduledArrive),
            gate: nil, seat: clean(flight.seat), leaveBy: leaveBy)
    }
}

// MARK: - Reading it at a moment

extension WidgetFlight {
    /// Where the flight stands at a moment.
    public enum Phase: Sendable, Hashable {
        /// Before boarding.
        case upcoming
        /// From `boardingLead` before take-off to take-off.
        case boarding
        case inAir
        /// From landing on.
        case landed
    }

    /// Boarding is shown this long before take-off.
    public static let boardingLead: TimeInterval = 40 * 60
    /// The card stays up, saying "Landed", this long after landing.
    public static let landedGrace: TimeInterval = 30 * 60

    public func phase(at date: Date) -> Phase {
        if date >= to.at { return .landed }
        if date >= from.at { return .inAir }
        if date >= from.at.addingTimeInterval(-Self.boardingLead) { return .boarding }
        return .upcoming
    }

    /// How far along the flight is at `date`, 0 before take-off to 1 at landing.
    public func progress(at date: Date) -> Double {
        let length = to.at.timeIntervalSince(from.at)
        guard length > 0 else { return date >= to.at ? 1 : 0 }
        return min(1, max(0, date.timeIntervalSince(from.at) / length))
    }

    /// Take-off to landing.
    public var duration: TimeInterval { max(0, to.at.timeIntervalSince(from.at)) }

    /// "8 h 20".
    public var durationText: String { WidgetText.shortDuration(duration) }

    /// Days between the local date of take-off and of landing: 1 for a flight landing the next day.
    public var arrivalDayOffset: Int {
        guard let depart = from.day, let arrive = to.day else { return 0 }
        return depart.days(until: arrive)
    }

    /// "+1" for a flight that lands the next day (local dates), "-1" for the day before, nil the same day.
    public var arrivalDayOffsetText: String? {
        let offset = arrivalDayOffset
        if offset == 0 { return nil }
        return offset > 0 ? "+\(offset)" : "\u{2212}\(-offset)"
    }

    /// "Fri 20 Nov", the local date of take-off.
    public var departDateText: String { from.day?.displayText ?? "" }

    /// "Leave by 5:50 PM" time, in the departure airport's zone.
    public var leaveByText: String? {
        leaveBy.flatMap { LocalTime(instant: $0, zone: from.zone)?.timeText }
    }
}

// MARK: - Which flight the widgets show

/// A connection: the flight before lands where this one takes off.
public struct WidgetConnection: Sendable, Hashable {
    /// The city (or code) of the airport changed at.
    public var city: String
    /// Landing of the flight before to take-off of this one.
    public var layover: TimeInterval
}

extension WidgetSnapshot {
    /// A layover longer than this is a stay, not a connection.
    static let connectionLimit: TimeInterval = 24 * 3600

    /// Every step that is a flight's take-off (not its landing row), in trip order.
    public var flightSteps: [WidgetStep] {
        days.flatMap(\.steps).filter { $0.flight != nil && $0.kind != .landing }
    }

    /// The flight step the widgets put on their flight card at `date`, if any:
    /// - a flight boarding, in the air, or landed less than `WidgetFlight.landedGrace` ago (unless
    ///   the person has since started something else);
    /// - else the step in focus (the one under way, else the next) when it is a flight;
    /// - else the flight a not yet started journey to the airport leads to.
    ///
    /// During the trip a flight in focus is shown only on its own day or within a day of take-off:
    /// a quiet day before it keeps its own steps.
    public func flightFocus(at date: Date) -> WidgetStep? {
        guard let step = focusedFlight(at: date) else { return nil }
        let moment = self.moment(at: date)
        guard moment.phase == .during, let flight = step.flight, step.dayId != moment.day?.id,
              flight.from.at.timeIntervalSince(date) > Self.flightLookahead else { return step }
        return nil
    }

    /// How far ahead, during the trip, a flight on a later day takes over the widget.
    static let flightLookahead: TimeInterval = 24 * 3600

    private func focusedFlight(at date: Date) -> WidgetStep? {
        let moment = self.moment(at: date)
        for step in flightSteps {
            guard let flight = step.flight else { continue }
            let window = flight.from.at.addingTimeInterval(-WidgetFlight.boardingLead)..<flight.to.at.addingTimeInterval(WidgetFlight.landedGrace)
            guard window.contains(date) else { continue }
            if date >= flight.to.at, let current = moment.current, current.id != step.id { continue }
            return step
        }
        guard let focus = moment.current ?? moment.next else { return nil }
        if focus.flight != nil, focus.kind != .landing { return focus }
        // On the way to the airport: the legs of the journey, then the flight it leads to.
        guard focus.status == .upcoming, [.walk, .ride, .other].contains(focus.kind),
              let day = days.first(where: { $0.id == focus.dayId }),
              let index = day.steps.firstIndex(where: { $0.id == focus.id }) else { return nil }
        for step in day.steps[(index + 1)...] {
            if [.walk, .ride, .other].contains(step.kind) { continue }
            return step.flight != nil && step.kind != .landing ? step : nil
        }
        return nil
    }

    /// The first step to start after a flight lands, skipping its landing row: "Then: Express to
    /// Central Station". Nil when nothing follows.
    public func step(after flightStep: WidgetStep) -> (step: WidgetStep, day: WidgetDay)? {
        var passed = false
        for day in days {
            for step in day.steps {
                if step.id == flightStep.id { passed = true; continue }
                guard passed, step.kind.isStartable, step.kind != .landing else { continue }
                return (step, day)
            }
        }
        return nil
    }

    /// When the flight before `flightStep` lands at the airport it takes off from, within a day:
    /// the connection there and the layover.
    public func connection(before flightStep: WidgetStep) -> WidgetConnection? {
        guard let flight = flightStep.flight, !flight.from.code.isEmpty else { return nil }
        let before = flightSteps.compactMap(\.flight).filter {
            $0.to.code == flight.from.code && $0.to.at <= flight.from.at
                && flight.from.at.timeIntervalSince($0.to.at) <= Self.connectionLimit
        }
        guard let previous = before.max(by: { $0.to.at < $1.to.at }) else { return nil }
        let city = flight.from.city.isEmpty ? flight.from.code : flight.from.city
        return WidgetConnection(city: city, layover: flight.from.at.timeIntervalSince(previous.to.at))
    }
}

// MARK: - Words

extension WidgetText {
    /// "8 h 20", "4 h 03", "3 h", "45 min": a span in whole minutes (rounded up), the short way.
    public static func shortDuration(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int((interval / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h " + (rest < 10 ? "0\(rest)" : "\(rest)")
    }

    /// Countdowns closer than this count minutes (the timeline has an entry every minute for this
    /// long before leaving, take-off and landing); further off they name the clock time instead.
    public static let flightMinuteWindow: TimeInterval = 6 * 3600

    /// The status chip of the flight card: "Leave in 1 h 55", "Leave by 5:50 PM", "Leave now",
    /// "Departs in 40 min", "Departs 8:50 PM", "Tomorrow", "In 3 days", "Boarding", "In the air",
    /// "Landed". Inside `flightMinuteWindow` it counts minutes; further off it names a clock time
    /// or a day, which stays right between timeline entries.
    public static func flightStatus(_ flight: WidgetFlight, leaveBy: Date?, at now: Date) -> String {
        switch flight.phase(at: now) {
        case .boarding: return "Boarding"
        case .inAir: return "In the air"
        case .landed: return "Landed"
        case .upcoming:
            if let leaveBy, now < leaveBy {
                let until = leaveBy.timeIntervalSince(now)
                if until < flightMinuteWindow { return "Leave in " + shortDuration(until) }
                if days(from: now, to: leaveBy, zone: flight.from.zone) == 0 {
                    return "Leave by " + (LocalTime(instant: leaveBy, zone: flight.from.zone)?.timeText ?? "")
                }
            }
            if let leaveBy, now >= leaveBy, now < leaveBy.addingTimeInterval(10 * 60) { return "Leave now" }
            let until = flight.from.at.timeIntervalSince(now)
            if until < flightMinuteWindow { return "Departs in " + shortDuration(until) }
            switch days(from: now, to: flight.from.at, zone: flight.from.zone) {
            case ...0: return "Departs " + flight.from.timeText
            case 1: return "Tomorrow"
            case let days: return "In \(days) days"
            }
        }
    }

    /// Calendar days from `now` to `date` in `zone`: 0 the same day, 1 the next.
    static func days(from now: Date, to date: Date, zone: String) -> Int {
        guard let start = LocalTime(instant: now, zone: zone)?.day, let end = LocalTime(instant: date, zone: zone)?.day else { return 0 }
        return start.days(until: end)
    }

    /// The small countdown under the card, when the chip does not already say it: "Takes off in
    /// 25 min" while boarding (or once it is time to leave), "Lands in 2 h 5" in the air. Nil
    /// otherwise.
    public static func flightCountdown(_ flight: WidgetFlight, leaveBy: Date?, at now: Date) -> String? {
        switch flight.phase(at: now) {
        case .boarding:
            return "Takes off in " + shortDuration(flight.from.at.timeIntervalSince(now))
        case .inAir:
            let until = flight.to.at.timeIntervalSince(now)
            return until < flightMinuteWindow ? "Lands in " + shortDuration(until) : "Lands " + flight.to.timeText
        case .upcoming:
            // The chip counts down to leaving; this, to take-off.
            guard let leaveBy, now < leaveBy else { return nil }
            let until = flight.from.at.timeIntervalSince(now)
            return until < flightMinuteWindow ? "Takes off in " + shortDuration(until) : nil
        case .landed:
            return nil
        }
    }
}
