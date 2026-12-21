import Foundation

// MARK: - Tolerant string enums

/// A string-backed enum that never fails to decode: an unrecognised string becomes the type's
/// `.unknown(String)` case and is written back unchanged.
public protocol TolerantStringEnum: Codable, Hashable, Sendable {
    init(rawValue: String)
    var rawValue: String { get }
    /// The strings this build understands.
    static var knownRawValues: Set<String> { get }
}

extension TolerantStringEnum {
    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// True for the `.unknown` case (a value this build does not know).
    public var isUnknown: Bool { !Self.knownRawValues.contains(rawValue) }
}

/// What a plan item is. JSON: a string.
public enum ItemKind: TolerantStringEnum {
    case flight, stay, activity, transport, plan, note
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "flight": self = .flight
        case "stay": self = .stay
        case "activity": self = .activity
        case "transport": self = .transport
        case "plan": self = .plan
        case "note": self = .note
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .flight: return "flight"
        case .stay: return "stay"
        case .activity: return "activity"
        case .transport: return "transport"
        case .plan: return "plan"
        case .note: return "note"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["flight", "stay", "activity", "transport", "plan", "note"] }
}

/// How a transit leg or a booked transport moves. JSON: a string.
public enum TransitMode: TolerantStringEnum {
    case walk, metro, rail, bus, mixed
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "walk": self = .walk
        case "metro": self = .metro
        case "rail": self = .rail
        case "bus": self = .bus
        case "mixed": self = .mixed
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .walk: return "walk"
        case .metro: return "metro"
        case .rail: return "rail"
        case .bus: return "bus"
        case .mixed: return "mixed"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["walk", "metro", "rail", "bus", "mixed"] }
}

/// Where a transit leg came from. JSON: a string.
public enum LegSource: TolerantStringEnum {
    case pack, owner, estimate
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "pack": self = .pack
        case "owner": self = .owner
        case "estimate": self = .estimate
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .pack: return "pack"
        case .owner: return "owner"
        case .estimate: return "estimate"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["pack", "owner", "estimate"] }
}

/// One instruction type inside a transit leg. JSON: a string.
public enum StepKind: TolerantStringEnum {
    case walk, board, ride, transfer, exit
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "walk": self = .walk
        case "board": self = .board
        case "ride": self = .ride
        case "transfer": self = .transfer
        case "exit": self = .exit
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .walk: return "walk"
        case .board: return "board"
        case .ride: return "ride"
        case .transfer: return "transfer"
        case .exit: return "exit"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["walk", "board", "ride", "transfer", "exit"] }
}

/// File type of a stored document. JSON: a string.
public enum DocumentKind: TolerantStringEnum {
    case pdf, image
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "pdf": self = .pdf
        case "image": self = .image
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .pdf: return "pdf"
        case .image: return "image"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["pdf", "image"] }
}

// MARK: - Pack

/// One versioned trip pack (schema 1). Decode with `decodePack(from:)` to get per-element issues.
public struct Pack: Codable, Sendable, Hashable {
    public var schema: Int
    public var name: String
    public var version: Int
    /// JSON: ISO 8601 instant, for example `"2027-02-20T09:00:00Z"`.
    public var builtAt: Date
    public var trip: Trip
    public var items: [PlanItem]
    public var bookings: [Booking]
    public var places: [Place]
    public var legs: [TransitLeg]
    public var documents: [Document]

    public static let supportedSchema = 1

    public init(
        schema: Int = Pack.supportedSchema,
        name: String,
        version: Int,
        builtAt: Date,
        trip: Trip,
        items: [PlanItem] = [],
        bookings: [Booking] = [],
        places: [Place] = [],
        legs: [TransitLeg] = [],
        documents: [Document] = []
    ) {
        self.schema = schema
        self.name = name
        self.version = version
        self.builtAt = builtAt
        self.trip = trip
        self.items = items
        self.bookings = bookings
        self.places = places
        self.legs = legs
        self.documents = documents
    }

    private enum CodingKeys: String, CodingKey {
        case schema, name, version, builtAt, trip, items, bookings, places, legs, documents
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        guard schema == Pack.supportedSchema else {
            throw PackDecodingError.unsupportedSchema(schema)
        }
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(Int.self, forKey: .version)
        let builtAtText = try container.decode(String.self, forKey: .builtAt)
        guard let builtAt = Pack.parseInstant(builtAtText) else {
            throw DecodingError.dataCorruptedError(
                forKey: .builtAt, in: container, debugDescription: "'\(builtAtText)' is not an ISO 8601 instant")
        }
        self.builtAt = builtAt
        trip = try container.decode(Trip.self, forKey: .trip)
        items = container.decodeLossyArray(PlanItem.self, forKey: .items, decoder: decoder)
        bookings = container.decodeLossyArray(Booking.self, forKey: .bookings, decoder: decoder)
        places = container.decodeLossyArray(Place.self, forKey: .places, decoder: decoder)
        legs = container.decodeLossyArray(TransitLeg.self, forKey: .legs, decoder: decoder)
        documents = container.decodeLossyArray(Document.self, forKey: .documents, decoder: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schema, forKey: .schema)
        try container.encode(name, forKey: .name)
        try container.encode(version, forKey: .version)
        try container.encode(Pack.formatInstant(builtAt), forKey: .builtAt)
        try container.encode(trip, forKey: .trip)
        try container.encode(items, forKey: .items)
        try container.encode(bookings, forKey: .bookings)
        try container.encode(places, forKey: .places)
        try container.encode(legs, forKey: .legs)
        try container.encode(documents, forKey: .documents)
    }

    static func parseInstant(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    static func formatInstant(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

// MARK: - Trip and Day

public struct Trip: Codable, Sendable, Hashable {
    public var title: String
    public var days: [Day]

    public init(title: String, days: [Day] = []) {
        self.title = title
        self.days = days
    }

    private enum CodingKeys: String, CodingKey { case title, days }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        days = container.decodeLossyArray(Day.self, forKey: .days, decoder: decoder)
    }
}

public struct Day: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var date: CalendarDate
    public var city: String
    /// IANA zone the day is planned in. Flexible items without a place are shown in this zone.
    public var zone: String
    /// Item ids in display order.
    public var itemIds: [String]

    public init(id: String, date: CalendarDate, city: String, zone: String, itemIds: [String] = []) {
        self.id = id
        self.date = date
        self.city = city
        self.zone = zone
        self.itemIds = itemIds
    }

    private enum CodingKeys: String, CodingKey { case id, date, city, zone, itemIds }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        date = try container.decode(CalendarDate.self, forKey: .date)
        city = try container.decode(String.self, forKey: .city)
        zone = try container.decode(String.self, forKey: .zone)
        itemIds = container.decodeLossyArray(String.self, forKey: .itemIds, decoder: decoder)
    }

    /// A wall time on this day in the day's zone (UTC when the zone is not a known identifier).
    public func time(hour: Int, minute: Int = 0) -> LocalTime {
        if let time = LocalTime(day: date, hour: hour, minute: minute, zone: zone) { return time }
        return LocalTime(day: date, hour: min(max(hour, 0), 23), minute: min(max(minute, 0), 59), zone: "UTC")
            ?? LocalTime(instant: Date(timeIntervalSince1970: 0), zone: TimeZone(secondsFromGMT: 0)!)
    }
}

// MARK: - PlanItem and Timing

public struct PlanItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: ItemKind
    public var title: String
    public var placeId: String?
    public var bookingId: String?
    public var notes: String?
    public var timing: Timing
    /// Set on the untimed steps that stand for a stay: "Go to" on the first night and "Leave" on
    /// the departure day. Such a step takes no time on the clock (see `StayRole`). JSON
    /// `stayRole`, absent when nil.
    public var stayRole: StayRole?
    /// A plan whose day is known but whose time is not yet (a train to be booked later). It is
    /// listed on its day in order, takes no time, and gets no countdown, leave-by or reminder
    /// until a time is set. Only counts while the timing is flexible: once the item is given a
    /// fixed time it is an ordinary timed step (see `awaitsTime`). JSON `timeNotSet`, absent
    /// when nil.
    public var timeNotSet: Bool?

    public init(
        id: String,
        kind: ItemKind,
        title: String,
        placeId: String? = nil,
        bookingId: String? = nil,
        notes: String? = nil,
        timing: Timing,
        stayRole: StayRole? = nil,
        timeNotSet: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.placeId = placeId
        self.bookingId = bookingId
        self.notes = notes
        self.timing = timing
        self.stayRole = stayRole
        self.timeNotSet = timeNotSet
    }

    /// True for a plan on a known day whose time is not set yet (see `timeNotSet`).
    public var awaitsTime: Bool {
        timeNotSet == true && !timing.isFixed && stayRole == nil
    }
}

/// What an untimed stay step means. JSON: a string.
///
/// A stay is a place, not an appointment: its check-in and check-out times are information on
/// the booking and never drive the schedule. On the timeline a stay is two untimed steps:
/// `goTo` ("Go to <stay>") after the last timed item of the arrival day, and `leave`
/// ("Leave <stay>") at the start of the departure day.
public enum StayRole: TolerantStringEnum {
    case goTo, leave
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "goTo": self = .goTo
        case "leave": self = .leave
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .goTo: return "goTo"
        case .leave: return "leave"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["goTo", "leave"] }
}

/// When an item happens.
///
/// JSON keeps the contract's shape, one key naming the case:
/// `{"fixed": {"start": T, "end": T?}}` or `{"flexible": {"minutes": n, "preferredStart": T?}}`.
public enum Timing: Sendable, Hashable, Codable {
    /// Pinned to the clock. The scheduler never moves it.
    case fixed(start: LocalTime, end: LocalTime?)
    /// Takes `minutes`; the scheduler derives the start from the item's position in the day.
    case flexible(minutes: Int, preferredStart: LocalTime?)

    public var isFixed: Bool {
        if case .fixed = self { return true }
        return false
    }

    /// The pinned start, when fixed.
    public var fixedStart: LocalTime? {
        if case .fixed(let start, _) = self { return start }
        return nil
    }

    /// The pinned end, when fixed and given.
    public var fixedEnd: LocalTime? {
        if case .fixed(_, let end) = self { return end }
        return nil
    }

    private enum CodingKeys: String, CodingKey { case fixed, flexible }
    private enum FixedKeys: String, CodingKey { case start, end }
    private enum FlexibleKeys: String, CodingKey { case minutes, preferredStart }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.fixed) {
            let fixed = try container.nestedContainer(keyedBy: FixedKeys.self, forKey: .fixed)
            self = .fixed(
                start: try fixed.decode(LocalTime.self, forKey: .start),
                end: try fixed.decodeIfPresent(LocalTime.self, forKey: .end))
        } else if container.contains(.flexible) {
            let flexible = try container.nestedContainer(keyedBy: FlexibleKeys.self, forKey: .flexible)
            let minutes = try flexible.decode(Int.self, forKey: .minutes)
            guard minutes >= 0 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .minutes, in: flexible, debugDescription: "minutes must not be negative")
            }
            self = .flexible(
                minutes: minutes,
                preferredStart: try flexible.decodeIfPresent(LocalTime.self, forKey: .preferredStart))
        } else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: container.codingPath,
                debugDescription: "timing must contain 'fixed' or 'flexible'"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .fixed(let start, let end):
            var fixed = container.nestedContainer(keyedBy: FixedKeys.self, forKey: .fixed)
            try fixed.encode(start, forKey: .start)
            try fixed.encodeIfPresent(end, forKey: .end)
        case .flexible(let minutes, let preferredStart):
            var flexible = container.nestedContainer(keyedBy: FlexibleKeys.self, forKey: .flexible)
            try flexible.encode(minutes, forKey: .minutes)
            try flexible.encodeIfPresent(preferredStart, forKey: .preferredStart)
        }
    }
}

// MARK: - Place

public struct Place: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var nameJapanese: String?
    /// Optional in this package (see README): a place without coordinates never gets an estimated leg.
    public var lat: Double?
    public var lon: Double?
    public var zone: String
    public var address: String?
    public var addressJapanese: String?
    public var summary: String?
    public var tips: [String]
    public var exits: [String]
    /// The coordinates are only roughly right, for example looked up from an address that names
    /// just a ward and a city. JSON `approximate`, written only when true.
    public var isApproximate: Bool
    /// The owner confirmed or moved the pin (on the Confirm screen, or with "Move pin"). A new
    /// lookup never replaces it. JSON `ownerSet`, written only when true. In the effective trip it
    /// is also true when the overlay holds an owner pin for the place (`Edits.placePins`).
    public var isOwnerSet: Bool

    public init(
        id: String,
        name: String,
        nameJapanese: String? = nil,
        lat: Double? = nil,
        lon: Double? = nil,
        zone: String,
        address: String? = nil,
        addressJapanese: String? = nil,
        summary: String? = nil,
        tips: [String] = [],
        exits: [String] = [],
        isApproximate: Bool = false,
        isOwnerSet: Bool = false
    ) {
        self.isOwnerSet = isOwnerSet
        self.id = id
        self.name = name
        self.nameJapanese = nameJapanese
        self.lat = lat
        self.lon = lon
        self.zone = zone
        self.address = address
        self.addressJapanese = addressJapanese
        self.summary = summary
        self.tips = tips
        self.exits = exits
        self.isApproximate = isApproximate
    }

    /// True when both coordinates are known.
    public var hasCoordinates: Bool { lat != nil && lon != nil }

    private enum CodingKeys: String, CodingKey {
        case id, name, nameJapanese, lat, lon, zone, address, addressJapanese, summary, tips, exits
        case isApproximate = "approximate"
        case isOwnerSet = "ownerSet"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(nameJapanese, forKey: .nameJapanese)
        try container.encodeIfPresent(lat, forKey: .lat)
        try container.encodeIfPresent(lon, forKey: .lon)
        try container.encode(zone, forKey: .zone)
        try container.encodeIfPresent(address, forKey: .address)
        try container.encodeIfPresent(addressJapanese, forKey: .addressJapanese)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encode(tips, forKey: .tips)
        try container.encode(exits, forKey: .exits)
        if isApproximate { try container.encode(true, forKey: .isApproximate) }
        if isOwnerSet { try container.encode(true, forKey: .isOwnerSet) }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        nameJapanese = try container.decodeIfPresent(String.self, forKey: .nameJapanese)
        lat = try container.decodeIfPresent(Double.self, forKey: .lat)
        lon = try container.decodeIfPresent(Double.self, forKey: .lon)
        zone = try container.decode(String.self, forKey: .zone)
        address = try container.decodeIfPresent(String.self, forKey: .address)
        addressJapanese = try container.decodeIfPresent(String.self, forKey: .addressJapanese)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        tips = container.decodeLossyArray(String.self, forKey: .tips, decoder: decoder)
        exits = container.decodeLossyArray(String.self, forKey: .exits, decoder: decoder)
        isApproximate = (try? container.decodeIfPresent(Bool.self, forKey: .isApproximate)) ?? false
        isOwnerSet = (try? container.decodeIfPresent(Bool.self, forKey: .isOwnerSet)) ?? false
    }
}

// MARK: - TransitLeg

public struct TransitLeg: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var fromPlaceId: String
    public var toPlaceId: String
    public var mode: TransitMode
    public var minutes: Int
    public var source: LegSource
    public var verifiedOn: CalendarDate?
    public var steps: [TransitStep]

    public init(
        id: String,
        fromPlaceId: String,
        toPlaceId: String,
        mode: TransitMode,
        minutes: Int,
        source: LegSource = .pack,
        verifiedOn: CalendarDate? = nil,
        steps: [TransitStep] = []
    ) {
        self.id = id
        self.fromPlaceId = fromPlaceId
        self.toPlaceId = toPlaceId
        self.mode = mode
        self.minutes = minutes
        self.source = source
        self.verifiedOn = verifiedOn
        self.steps = steps
    }

    private enum CodingKeys: String, CodingKey {
        case id, fromPlaceId, toPlaceId, mode, minutes, source, verifiedOn, steps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        fromPlaceId = try container.decode(String.self, forKey: .fromPlaceId)
        toPlaceId = try container.decode(String.self, forKey: .toPlaceId)
        mode = try container.decode(TransitMode.self, forKey: .mode)
        minutes = try container.decode(Int.self, forKey: .minutes)
        guard minutes >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .minutes, in: container, debugDescription: "minutes must not be negative")
        }
        source = try container.decodeIfPresent(LegSource.self, forKey: .source) ?? .pack
        verifiedOn = try container.decodeIfPresent(CalendarDate.self, forKey: .verifiedOn)
        steps = container.decodeLossyArray(TransitStep.self, forKey: .steps, decoder: decoder)
    }
}

public struct TransitStep: Codable, Sendable, Hashable {
    public var kind: StepKind
    public var text: String
    public var line: String?
    /// Hex colour of the line, for example `"#FF9500"`.
    public var lineColor: String?
    public var direction: String?
    public var platform: String?
    public var car: String?
    public var stops: Int?
    public var exit: String?
    public var minutes: Int?

    public init(
        kind: StepKind,
        text: String,
        line: String? = nil,
        lineColor: String? = nil,
        direction: String? = nil,
        platform: String? = nil,
        car: String? = nil,
        stops: Int? = nil,
        exit: String? = nil,
        minutes: Int? = nil
    ) {
        self.kind = kind
        self.text = text
        self.line = line
        self.lineColor = lineColor
        self.direction = direction
        self.platform = platform
        self.car = car
        self.stops = stops
        self.exit = exit
        self.minutes = minutes
    }
}

// MARK: - Document

public struct Document: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: DocumentKind
    public var title: String
    /// Path relative to the pack's asset folder.
    public var file: String
    public var bookingId: String?

    public init(id: String, kind: DocumentKind, title: String, file: String, bookingId: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.file = file
        self.bookingId = bookingId
    }
}
