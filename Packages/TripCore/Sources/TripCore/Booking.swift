import Foundation

// MARK: - Status and type

/// JSON: a string. Any string this build does not know decodes as `.unknown`.
public enum BookingStatus: String, Sendable, Hashable, CaseIterable, Codable {
    case confirmed, waitlisted, standby, cancelled, unknown

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = BookingStatus(rawValue: text) ?? .unknown
    }

    /// Waitlisted or standby: the seat is not guaranteed.
    public var isUncertain: Bool { self == .waitlisted || self == .standby }
}

/// JSON: a string in the booking's `type` field.
public enum BookingType: TolerantStringEnum {
    case flight, stay, activity, transport
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "flight": self = .flight
        case "stay": self = .stay
        case "activity": self = .activity
        case "transport": self = .transport
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .flight: return "flight"
        case .stay: return "stay"
        case .activity: return "activity"
        case .transport: return "transport"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["flight", "stay", "activity", "transport"] }
}

// MARK: - Booking

/// A booking plus its one typed payload.
///
/// JSON: the common fields, a `type` string, and the payload under a key with the same name as
/// the type:
/// `{"id": "...", "type": "flight", "provider": "...", "status": "confirmed", "reference": "...",
///   "documentIds": [...], "flight": {...}}`.
/// An unrecognised `type` decodes as `.unknown(type)`; its payload is not kept.
public struct Booking: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var provider: String
    public var status: BookingStatus
    public var reference: String?
    public var documentIds: [String]
    public var details: BookingDetails
    /// Itinerary steps that describe this booking itself (meet, depart, arrive...), kept here
    /// instead of as separate plan items. JSON `steps`; absent when empty.
    public var steps: [BookingStep]
    /// Values read from a document that still need a look (added to the trip straight away,
    /// marked "needs a check"). JSON `review`, absent when nil.
    public var review: BookingReview?

    public var type: BookingType { details.type }

    public init(
        id: String,
        provider: String,
        status: BookingStatus,
        reference: String? = nil,
        documentIds: [String] = [],
        details: BookingDetails,
        steps: [BookingStep] = [],
        review: BookingReview? = nil
    ) {
        self.id = id
        self.provider = provider
        self.status = status
        self.reference = reference
        self.documentIds = documentIds
        self.details = details
        self.steps = steps
        self.review = review
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, provider, status, reference, documentIds, flight, stay, activity, transport, steps, review
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        provider = try container.decode(String.self, forKey: .provider)
        status = try container.decodeIfPresent(BookingStatus.self, forKey: .status) ?? .unknown
        reference = try container.decodeIfPresent(String.self, forKey: .reference)
        documentIds = container.decodeLossyArray(String.self, forKey: .documentIds, decoder: decoder)
        steps = container.decodeLossyArray(BookingStep.self, forKey: .steps, decoder: decoder)
        review = (try? container.decodeIfPresent(BookingReview.self, forKey: .review)) ?? nil
        switch try container.decode(BookingType.self, forKey: .type) {
        case .flight: details = .flight(try container.decode(FlightDetails.self, forKey: .flight))
        case .stay: details = .stay(try container.decode(StayDetails.self, forKey: .stay))
        case .activity: details = .activity(try container.decode(ActivityDetails.self, forKey: .activity))
        case .transport: details = .transport(try container.decode(TransportDetails.self, forKey: .transport))
        case .unknown(let type): details = .unknown(type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(type, forKey: .type)
        try container.encode(provider, forKey: .provider)
        try container.encode(status, forKey: .status)
        try container.encodeIfPresent(reference, forKey: .reference)
        try container.encode(documentIds, forKey: .documentIds)
        if !steps.isEmpty { try container.encode(steps, forKey: .steps) }
        if let review, !review.fields.isEmpty { try container.encode(review, forKey: .review) }
        switch details {
        case .flight(let flight): try container.encode(flight, forKey: .flight)
        case .stay(let stay): try container.encode(stay, forKey: .stay)
        case .activity(let activity): try container.encode(activity, forKey: .activity)
        case .transport(let transport): try container.encode(transport, forKey: .transport)
        case .unknown: break
        }
    }
}

/// One line of an itinerary that belongs to a booking, for example "Depart Shinjuku" at 07:00.
public struct BookingStep: Codable, Sendable, Hashable, Identifiable {
    public var time: LocalTime?
    public var title: String
    public var place: String?

    public var id: String { (time?.local ?? "") + "|" + title }

    public init(time: LocalTime? = nil, title: String, place: String? = nil) {
        self.time = time
        self.title = title
        self.place = place
    }
}

public enum BookingDetails: Sendable, Hashable {
    case flight(FlightDetails)
    case stay(StayDetails)
    case activity(ActivityDetails)
    case transport(TransportDetails)
    /// A booking type this build does not know. Rendered as a generic card.
    case unknown(String)

    public var type: BookingType {
        switch self {
        case .flight: return .flight
        case .stay: return .stay
        case .activity: return .activity
        case .transport: return .transport
        case .unknown(let type): return .unknown(type)
        }
    }
}

// MARK: - Payloads

public struct Airport: Codable, Sendable, Hashable {
    public var iata: String
    public var city: String
    public var terminal: String?

    public init(iata: String, city: String, terminal: String? = nil) {
        self.iata = iata
        self.city = city
        self.terminal = terminal
    }

    /// What to show for this end of a flight: the airport code, or the city when only that is known.
    public var label: String { iata.isEmpty ? city : iata }

    /// The terminal's number or letter ("1" from "Terminal 1" or "T1"); nil when unknown.
    public var terminalNumber: String? {
        guard var text = terminal?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        for prefix in ["terminal", "term.", "term", "t"] where text.hasPrefix(prefix) && text.count > prefix.count && (prefix != "t" || text.count <= 3) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return text.isEmpty ? nil : text
    }
}

public struct FlightDetails: Codable, Sendable, Hashable {
    public var number: String
    public var from: Airport
    public var to: Airport
    public var scheduledDepart: LocalTime
    public var scheduledArrive: LocalTime
    public var estimatedDepart: LocalTime?
    public var estimatedArrive: LocalTime?
    public var seat: String?
    public var cabin: String?
    public var baggage: String?

    public init(
        number: String,
        from: Airport,
        to: Airport,
        scheduledDepart: LocalTime,
        scheduledArrive: LocalTime,
        estimatedDepart: LocalTime? = nil,
        estimatedArrive: LocalTime? = nil,
        seat: String? = nil,
        cabin: String? = nil,
        baggage: String? = nil
    ) {
        self.number = number
        self.from = from
        self.to = to
        self.scheduledDepart = scheduledDepart
        self.scheduledArrive = scheduledArrive
        self.estimatedDepart = estimatedDepart
        self.estimatedArrive = estimatedArrive
        self.seat = seat
        self.cabin = cabin
        self.baggage = baggage
    }
}

public struct StayDetails: Codable, Sendable, Hashable {
    public var name: String
    public var address: String
    public var addressJapanese: String?
    public var checkIn: LocalTime
    public var checkOut: LocalTime
    public var host: String?
    public var guests: Int?
    /// When the host releases arrival details (check-in minus 48 h).
    public var unlockAt: LocalTime?
    /// The title the host printed (an Airbnb listing sentence, say), when `name` is a shorter
    /// display name made from it.
    public var listingTitle: String?

    public init(
        name: String,
        address: String,
        addressJapanese: String? = nil,
        checkIn: LocalTime,
        checkOut: LocalTime,
        host: String? = nil,
        guests: Int? = nil,
        unlockAt: LocalTime? = nil,
        listingTitle: String? = nil
    ) {
        self.name = name
        self.address = address
        self.addressJapanese = addressJapanese
        self.checkIn = checkIn
        self.checkOut = checkOut
        self.host = host
        self.guests = guests
        self.unlockAt = unlockAt
        self.listingTitle = listingTitle
    }
}

public struct ActivityDetails: Codable, Sendable, Hashable {
    /// When to meet. Nil while the time is not known yet (the plan item then reads "Time not
    /// set" until the owner sets it). JSON `meetAt`, absent when nil.
    public var meetAt: LocalTime?
    public var meetingPlaceId: String?
    public var endsAt: LocalTime?
    public var redemption: String?
    public var participants: Int?

    public init(
        meetAt: LocalTime?,
        meetingPlaceId: String? = nil,
        endsAt: LocalTime? = nil,
        redemption: String? = nil,
        participants: Int? = nil
    ) {
        self.meetAt = meetAt
        self.meetingPlaceId = meetingPlaceId
        self.endsAt = endsAt
        self.redemption = redemption
        self.participants = participants
    }
}

/// A booked ride (a Shinkansen or limited express e-ticket, a highway bus). `fromPlaceId` and
/// `toPlaceId` are the boarding and arrival stations, which the app pins on the map so the
/// journey before the ride leads to the departure station and the one after it starts at the
/// arrival station.
///
/// JSON: `mode`, and optionally `fromPlaceId`, `toPlaceId`, `depart`, `arrive`, `seat`,
/// `trainNumber`, `car`, `platform`, `collectTickets` (written only when true) and `ticketNote`.
/// The later fields were added in Nov 2026; data without them reads as before, and a value of
/// the wrong type reads as absent instead of losing the booking.
public struct TransportDetails: Codable, Sendable, Hashable {
    public var mode: TransitMode
    public var fromPlaceId: String?
    public var toPlaceId: String?
    public var depart: LocalTime?
    public var arrive: LocalTime?
    public var seat: String?
    /// The train's name and number as printed ("Fuji Excursion 7", "Nozomi 21").
    public var trainNumber: String?
    /// The car ("7").
    public var car: String?
    /// The platform. Tickets rarely print it, so the person adds it at the station.
    public var platform: String?
    /// The voucher has to be exchanged for a ticket (or the ticket collected) at a ticket machine
    /// or office before the ride: more time is kept before the departure.
    public var collectTickets: Bool
    /// What the booking says about collecting the tickets, as printed.
    public var ticketNote: String?

    public init(
        mode: TransitMode,
        fromPlaceId: String? = nil,
        toPlaceId: String? = nil,
        depart: LocalTime? = nil,
        arrive: LocalTime? = nil,
        seat: String? = nil,
        trainNumber: String? = nil,
        car: String? = nil,
        platform: String? = nil,
        collectTickets: Bool = false,
        ticketNote: String? = nil
    ) {
        self.mode = mode
        self.fromPlaceId = fromPlaceId
        self.toPlaceId = toPlaceId
        self.depart = depart
        self.arrive = arrive
        self.seat = seat
        self.trainNumber = trainNumber
        self.car = car
        self.platform = platform
        self.collectTickets = collectTickets
        self.ticketNote = ticketNote
    }

    private enum CodingKeys: String, CodingKey {
        case mode, fromPlaceId, toPlaceId, depart, arrive, seat, trainNumber, car, platform, collectTickets, ticketNote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(TransitMode.self, forKey: .mode)
        fromPlaceId = try c.decodeIfPresent(String.self, forKey: .fromPlaceId)
        toPlaceId = try c.decodeIfPresent(String.self, forKey: .toPlaceId)
        depart = try c.decodeIfPresent(LocalTime.self, forKey: .depart)
        arrive = try c.decodeIfPresent(LocalTime.self, forKey: .arrive)
        seat = try c.decodeIfPresent(String.self, forKey: .seat)
        // Added later: lenient, so a stored booking never fails over them.
        trainNumber = (try? c.decodeIfPresent(String.self, forKey: .trainNumber)) ?? nil
        car = (try? c.decodeIfPresent(String.self, forKey: .car)) ?? nil
        platform = (try? c.decodeIfPresent(String.self, forKey: .platform)) ?? nil
        collectTickets = ((try? c.decodeIfPresent(Bool.self, forKey: .collectTickets)) ?? nil) ?? false
        ticketNote = (try? c.decodeIfPresent(String.self, forKey: .ticketNote)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(fromPlaceId, forKey: .fromPlaceId)
        try c.encodeIfPresent(toPlaceId, forKey: .toPlaceId)
        try c.encodeIfPresent(depart, forKey: .depart)
        try c.encodeIfPresent(arrive, forKey: .arrive)
        try c.encodeIfPresent(seat, forKey: .seat)
        try c.encodeIfPresent(trainNumber, forKey: .trainNumber)
        try c.encodeIfPresent(car, forKey: .car)
        try c.encodeIfPresent(platform, forKey: .platform)
        if collectTickets { try c.encode(true, forKey: .collectTickets) }
        try c.encodeIfPresent(ticketNote, forKey: .ticketNote)
    }

    /// True for a ride that runs on rails (train, Shinkansen, metro), as opposed to a bus.
    public var isRail: Bool {
        switch mode {
        case .rail, .metro: return true
        default: return false
        }
    }
}

// MARK: - Time fields and anchors

/// The time fields a booking can carry. Raw values are the JSON keys inside the payload.
public enum BookingTimeField: String, Sendable, Hashable, CaseIterable, Codable {
    case scheduledDepart, scheduledArrive, estimatedDepart, estimatedArrive
    case checkIn, checkOut, unlockAt
    case meetAt, endsAt
    case depart, arrive
}

/// Which moment of a booking a fixed plan item stands for.
public enum BookingAnchor: String, Sendable, Hashable, Codable {
    case flightDeparture, flightArrival
    case stayCheckIn, stayCheckOut
    case activityMeeting, activityEnd
    case transportDeparture, transportArrival

    /// Arrivals are reached by riding, so they have no leave-by time and no leave reminders.
    public var isArrival: Bool { self == .flightArrival || self == .transportArrival }
}

extension Booking {
    /// The value of a time field, nil when it is unset or does not belong to this booking type.
    public func time(_ field: BookingTimeField) -> LocalTime? {
        switch (details, field) {
        case (.flight(let f), .scheduledDepart): return f.scheduledDepart
        case (.flight(let f), .scheduledArrive): return f.scheduledArrive
        case (.flight(let f), .estimatedDepart): return f.estimatedDepart
        case (.flight(let f), .estimatedArrive): return f.estimatedArrive
        case (.stay(let s), .checkIn): return s.checkIn
        case (.stay(let s), .checkOut): return s.checkOut
        case (.stay(let s), .unlockAt): return s.unlockAt
        case (.activity(let a), .meetAt): return a.meetAt
        case (.activity(let a), .endsAt): return a.endsAt
        case (.transport(let t), .depart): return t.depart
        case (.transport(let t), .arrive): return t.arrive
        default: return nil
        }
    }

    /// True when this booking type has the field at all.
    public func supports(_ field: BookingTimeField) -> Bool {
        switch (details, field) {
        case (.flight, .scheduledDepart), (.flight, .scheduledArrive),
             (.flight, .estimatedDepart), (.flight, .estimatedArrive),
             (.stay, .checkIn), (.stay, .checkOut), (.stay, .unlockAt),
             (.activity, .meetAt), (.activity, .endsAt),
             (.transport, .depart), (.transport, .arrive):
            return true
        default:
            return false
        }
    }

    /// Sets a time field. Returns false, changing nothing, when the field does not belong to
    /// this booking type.
    @discardableResult
    public mutating func setTime(_ time: LocalTime, for field: BookingTimeField) -> Bool {
        switch (details, field) {
        case (.flight(var f), .scheduledDepart): f.scheduledDepart = time; details = .flight(f)
        case (.flight(var f), .scheduledArrive): f.scheduledArrive = time; details = .flight(f)
        case (.flight(var f), .estimatedDepart): f.estimatedDepart = time; details = .flight(f)
        case (.flight(var f), .estimatedArrive): f.estimatedArrive = time; details = .flight(f)
        case (.stay(var s), .checkIn): s.checkIn = time; details = .stay(s)
        case (.stay(var s), .checkOut): s.checkOut = time; details = .stay(s)
        case (.stay(var s), .unlockAt): s.unlockAt = time; details = .stay(s)
        case (.activity(var a), .meetAt): a.meetAt = time; details = .activity(a)
        case (.activity(var a), .endsAt): a.endsAt = time; details = .activity(a)
        case (.transport(var t), .depart): t.depart = time; details = .transport(t)
        case (.transport(var t), .arrive): t.arrive = time; details = .transport(t)
        default: return false
        }
        return true
    }

    /// The booking's schedule-defining moments, in a fixed order. Estimated times and
    /// `unlockAt` are informational and never anchor an item.
    public var anchors: [(anchor: BookingAnchor, field: BookingTimeField, time: LocalTime)] {
        var result: [(BookingAnchor, BookingTimeField, LocalTime)] = []
        switch details {
        case .flight(let f):
            result.append((.flightDeparture, .scheduledDepart, f.scheduledDepart))
            result.append((.flightArrival, .scheduledArrive, f.scheduledArrive))
        case .stay(let s):
            result.append((.stayCheckIn, .checkIn, s.checkIn))
            result.append((.stayCheckOut, .checkOut, s.checkOut))
        case .activity(let a):
            if let meet = a.meetAt { result.append((.activityMeeting, .meetAt, meet)) }
            if let end = a.endsAt { result.append((.activityEnd, .endsAt, end)) }
        case .transport(let t):
            if let depart = t.depart { result.append((.transportDeparture, .depart, depart)) }
            if let arrive = t.arrive { result.append((.transportArrival, .arrive, arrive)) }
        case .unknown:
            break
        }
        return result
    }

    /// Which of this booking's moments an item starting at `start` stands for: the first anchor
    /// whose instant equals the start. This is how a fixed item is tied to "departure",
    /// "check-in" and so on without an extra field in the pack.
    public func anchor(forStart start: LocalTime) -> BookingAnchor? {
        let instant = start.instant
        return anchors.first { $0.time.instant == instant }?.anchor
    }
}
