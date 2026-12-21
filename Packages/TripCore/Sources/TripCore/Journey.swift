import Foundation

// A journey is how the person gets to a "go somewhere" item: an ordered list of legs (walk, ride,
// other). Each leg's status is set by the person, never by the clock, and at most one leg in the
// whole trip is active. Journeys live in the owner's overlay (`Edits.journeys`, keyed by item id),
// so they survive pack updates.

// MARK: - Enums

/// What a leg is. JSON: a string.
public enum JourneyLegKind: TolerantStringEnum {
    /// On foot from one place to another.
    case walk
    /// On a train, metro or bus, from one station to another.
    case ride
    /// Anything else, as free text ("Taxi", "Immigration and baggage").
    case other
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "walk": self = .walk
        case "ride": self = .ride
        case "other": self = .other
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .walk: return "walk"
        case .ride: return "ride"
        case .other: return "other"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["walk", "ride", "other"] }
}

/// Where a leg stands. Set by the person only. JSON: a string; an unknown value reads as upcoming.
public enum JourneyLegStatus: TolerantStringEnum {
    case upcoming, active, done
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "upcoming": self = .upcoming
        case "active": self = .active
        case "done": self = .done
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .upcoming: return "upcoming"
        case .active: return "active"
        case .done: return "done"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["upcoming", "active", "done"] }
}

/// Who made a leg. JSON: a string.
///
/// - `router`: a public-transport router (filled in automatically, with times and geometry).
/// - `mapkit`: the app's own default (Apple's station search plus walks).
/// - `owner`: the person made or changed it. A re-plan never overwrites a journey with owner legs.
public enum JourneyLegSource: TolerantStringEnum {
    case router, mapkit, owner
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "router": self = .router
        case "mapkit": self = .mapkit
        case "owner": self = .owner
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .router: return "router"
        case .mapkit: return "mapkit"
        case .owner: return "owner"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["router", "mapkit", "owner"] }
}

// MARK: - Stops and legs

public struct JourneyCoordinate: Codable, Sendable, Hashable {
    public var lat: Double
    public var lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    /// Great-circle distance in metres.
    public func distance(to other: JourneyCoordinate) -> Double {
        let r = 6_371_000.0
        let p1 = lat * .pi / 180, p2 = other.lat * .pi / 180
        let dp = (other.lat - lat) * .pi / 180, dl = (other.lon - lon) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// One end of a leg: a trip place, an airport, or a station.
public struct JourneyStop: Codable, Sendable, Hashable {
    public var name: String
    public var nameJapanese: String?
    public var lat: Double?
    public var lon: Double?
    /// The trip place it stands for, or a key such as `airport:NRT`. Nil for a station.
    public var placeId: String?
    /// A public-transport station. JSON `station`, written only when true.
    public var isStation: Bool
    /// When the train is due here, for a stop along a ride (a router's scheduled arrival).
    public var arrives: LocalTime?

    public init(
        name: String, nameJapanese: String? = nil, lat: Double? = nil, lon: Double? = nil,
        placeId: String? = nil, isStation: Bool = false, arrives: LocalTime? = nil
    ) {
        self.arrives = arrives
        self.name = name
        self.nameJapanese = nameJapanese
        self.lat = lat
        self.lon = lon
        self.placeId = placeId
        self.isStation = isStation
    }

    /// A stop for a trip place.
    public init(place: Place) {
        self.init(name: place.name, nameJapanese: place.nameJapanese, lat: place.lat, lon: place.lon, placeId: place.id)
    }

    public var coordinate: JourneyCoordinate? {
        guard let lat, let lon else { return nil }
        return JourneyCoordinate(lat: lat, lon: lon)
    }

    /// Great-circle metres to another stop, when both have coordinates.
    public func distance(to other: JourneyStop) -> Double? {
        guard let a = coordinate, let b = other.coordinate else { return nil }
        return a.distance(to: b)
    }

    private enum CodingKeys: String, CodingKey {
        case name, nameJapanese, lat, lon, placeId, arrives
        case isStation = "station"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        nameJapanese = try? c.decodeIfPresent(String.self, forKey: .nameJapanese)
        lat = try? c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try? c.decodeIfPresent(Double.self, forKey: .lon)
        placeId = try? c.decodeIfPresent(String.self, forKey: .placeId)
        isStation = (try? c.decodeIfPresent(Bool.self, forKey: .isStation)) ?? false
        arrives = try? c.decodeIfPresent(LocalTime.self, forKey: .arrives)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(nameJapanese, forKey: .nameJapanese)
        try c.encodeIfPresent(lat, forKey: .lat)
        try c.encodeIfPresent(lon, forKey: .lon)
        try c.encodeIfPresent(placeId, forKey: .placeId)
        if isStation { try c.encode(true, forKey: .isStation) }
        try c.encodeIfPresent(arrives, forKey: .arrives)
    }
}

/// How a ride was joined to the ride before it, as the router wrote it. Kept for the route check:
/// the display names are tidied (so "SHINJUKU" and "Shinjuku" read the same), the raw spellings
/// and the short change walk that was folded into the ride are not otherwise known afterwards.
public struct TransferHint: Codable, Sendable, Hashable {
    /// Where the ride before ended, as the router spelled it.
    public var arrivalName: String
    /// Where this ride starts, as the router spelled it.
    public var departureName: String
    /// The change walk between the two (metres, seconds), when the router listed one.
    public var walkMeters: Double?
    public var walkSeconds: Double?

    public init(arrivalName: String, departureName: String, walkMeters: Double? = nil, walkSeconds: Double? = nil) {
        self.arrivalName = arrivalName
        self.departureName = departureName
        self.walkMeters = walkMeters
        self.walkSeconds = walkSeconds
    }

    private enum CodingKeys: String, CodingKey { case arrivalName, departureName, walkMeters, walkSeconds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        arrivalName = (try? c.decodeIfPresent(String.self, forKey: .arrivalName)) ?? ""
        departureName = (try? c.decodeIfPresent(String.self, forKey: .departureName)) ?? ""
        walkMeters = try? c.decodeIfPresent(Double.self, forKey: .walkMeters)
        walkSeconds = try? c.decodeIfPresent(Double.self, forKey: .walkSeconds)
    }
}

/// One leg of a journey.
///
/// JSON keys: `id`, `kind`, `status`, `source`, `from?`, `to?`, and for a ride the optional
/// `line`, `lineColor` (hex), `direction` (headsign), `stops` (intermediate stop count),
/// `minutes`, `departs`, `arrives` (times), `polyline` (encoded, Google's format) with
/// `polylinePrecision` (5 when absent); `notes`; `text` for an `other` leg. Every key but `id`
/// may be missing or of the wrong type and then reads as empty.
public struct JourneyLeg: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: JourneyLegKind
    public var status: JourneyLegStatus
    public var source: JourneyLegSource
    public var from: JourneyStop?
    public var to: JourneyStop?
    /// Line short name ("Keisei Access Express", "G").
    public var line: String?
    /// Line colour as hex, for example `"#FF9500"`.
    public var lineColor: String?
    /// Colour of text drawn on the line colour (a router's `routeTextColor`), hex.
    public var lineTextColor: String?
    /// Who runs the line ("JR East"), when a router said.
    public var operatorName: String?
    /// Direction or headsign ("for Haneda Airport").
    public var direction: String?
    /// Number of stops to ride.
    public var stops: Int?
    /// The stations the train calls at between `from` and `to`, with their scheduled times, when
    /// a router gave them. JSON `intermediateStops`, written only when there are some.
    public var intermediateStops: [JourneyStop]
    /// Minutes the leg takes (entered by the person, or from a router).
    public var minutes: Int?
    public var departs: LocalTime?
    public var arrives: LocalTime?
    /// The ride's geometry as an encoded polyline, when a router gave one.
    public var polyline: String?
    public var polylinePrecision: Int?
    public var notes: String?
    /// The text of an `other` leg.
    public var text: String?
    /// For a ride that follows another ride: how the router joined them (see `TransferHint`).
    public var transfer: TransferHint?

    public init(
        id: String, kind: JourneyLegKind, status: JourneyLegStatus = .upcoming, source: JourneyLegSource = .owner,
        from: JourneyStop? = nil, to: JourneyStop? = nil, line: String? = nil, lineColor: String? = nil,
        direction: String? = nil, stops: Int? = nil, minutes: Int? = nil, departs: LocalTime? = nil,
        arrives: LocalTime? = nil, polyline: String? = nil, polylinePrecision: Int? = nil,
        notes: String? = nil, text: String? = nil, lineTextColor: String? = nil, operatorName: String? = nil,
        intermediateStops: [JourneyStop] = [], transfer: TransferHint? = nil
    ) {
        self.transfer = transfer
        self.intermediateStops = intermediateStops
        self.lineTextColor = lineTextColor
        self.operatorName = operatorName
        self.id = id
        self.kind = kind
        self.status = status
        self.source = source
        self.from = from
        self.to = to
        self.line = line
        self.lineColor = lineColor
        self.direction = direction
        self.stops = stops
        self.minutes = minutes
        self.departs = departs
        self.arrives = arrives
        self.polyline = polyline
        self.polylinePrecision = polylinePrecision
        self.notes = notes
        self.text = text
    }

    /// "Walk to Shinjuku Station", "Ride to Chofu", or the text of an `other` leg.
    public var title: String {
        switch kind {
        case .walk: return "Walk to " + (to?.name.nonBlank ?? "the next stop")
        case .ride: return "Ride to " + (to?.name.nonBlank ?? "your stop")
        case .other, .unknown: return text?.nonBlank ?? "Other step"
        }
    }

    public var isActive: Bool { status == .active }
    public var isDone: Bool { status == .done }

    /// Straight-line metres between the ends, when both are known.
    public var straightMeters: Double? {
        guard let from, let to else { return nil }
        return from.distance(to: to)
    }

    /// The ride geometry from `polyline`, empty when there is none or it cannot be read.
    public var routeCoordinates: [JourneyCoordinate] {
        guard let polyline, !polyline.isEmpty else { return [] }
        return decodePolyline(polyline, precision: polylinePrecision ?? 5)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, status, source, from, to, line, lineColor, direction, stops, minutes, departs, arrives
        case polyline, polylinePrecision, notes, text, lineTextColor, intermediateStops, transfer
        case operatorName = "operator"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        func lenient<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            try? c.decodeIfPresent(type, forKey: key)
        }
        kind = lenient(JourneyLegKind.self, .kind) ?? .other
        status = lenient(JourneyLegStatus.self, .status) ?? .upcoming
        if status.isUnknown { status = .upcoming }
        source = lenient(JourneyLegSource.self, .source) ?? .owner
        from = lenient(JourneyStop.self, .from)
        to = lenient(JourneyStop.self, .to)
        line = lenient(String.self, .line)
        lineColor = lenient(String.self, .lineColor)
        direction = lenient(String.self, .direction)
        stops = lenient(Int.self, .stops)
        minutes = lenient(Int.self, .minutes).flatMap { $0 >= 0 ? $0 : nil }
        departs = lenient(LocalTime.self, .departs)
        arrives = lenient(LocalTime.self, .arrives)
        polyline = lenient(String.self, .polyline)
        polylinePrecision = lenient(Int.self, .polylinePrecision)
        notes = lenient(String.self, .notes)
        text = lenient(String.self, .text)
        lineTextColor = lenient(String.self, .lineTextColor)
        operatorName = lenient(String.self, .operatorName)
        transfer = lenient(TransferHint.self, .transfer)
        intermediateStops = c.decodeLossyArray(JourneyStop.self, forKey: .intermediateStops, decoder: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(status, forKey: .status)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(from, forKey: .from)
        try c.encodeIfPresent(to, forKey: .to)
        try c.encodeIfPresent(line, forKey: .line)
        try c.encodeIfPresent(lineColor, forKey: .lineColor)
        try c.encodeIfPresent(direction, forKey: .direction)
        try c.encodeIfPresent(stops, forKey: .stops)
        try c.encodeIfPresent(minutes, forKey: .minutes)
        try c.encodeIfPresent(departs, forKey: .departs)
        try c.encodeIfPresent(arrives, forKey: .arrives)
        try c.encodeIfPresent(polyline, forKey: .polyline)
        try c.encodeIfPresent(polylinePrecision, forKey: .polylinePrecision)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(lineTextColor, forKey: .lineTextColor)
        try c.encodeIfPresent(operatorName, forKey: .operatorName)
        try c.encodeIfPresent(transfer, forKey: .transfer)
        if !intermediateStops.isEmpty { try c.encode(intermediateStops, forKey: .intermediateStops) }
    }
}

/// The person's editable ride (or other) details. Every field replaces the leg's value; nil clears.
public struct JourneyLegDetails: Sendable, Hashable {
    public var line: String?
    public var lineColor: String?
    public var direction: String?
    public var stops: Int?
    public var minutes: Int?
    public var notes: String?
    public var text: String?

    public init(
        line: String? = nil, lineColor: String? = nil, direction: String? = nil, stops: Int? = nil,
        minutes: Int? = nil, notes: String? = nil, text: String? = nil
    ) {
        self.line = line
        self.lineColor = lineColor
        self.direction = direction
        self.stops = stops
        self.minutes = minutes
        self.notes = notes
        self.text = text
    }

    /// The details a leg carries now.
    public init(leg: JourneyLeg) {
        self.init(line: leg.line, lineColor: leg.lineColor, direction: leg.direction, stops: leg.stops,
                  minutes: leg.minutes, notes: leg.notes, text: leg.text)
    }
}

/// How the person gets to one item.
public struct Journey: Codable, Sendable, Hashable {
    /// Where the journey starts (the place before, or the airport landed at).
    public var origin: JourneyStop
    /// The item's place.
    public var destination: JourneyStop
    public var legs: [JourneyLeg]
    /// Other ways to make the same journey, as a router found them ("Other routes"). Each is a
    /// full list of legs; `Edits.useOtherRoute` swaps one in. JSON `otherRoutes`, written only
    /// when there are some.
    public var otherRoutes: [[JourneyLeg]]
    /// What the route check found when the journey was planned (see `RouteCheck`). Optional, so
    /// older journeys and other builds read it as "not checked". JSON `check`.
    public var check: JourneyCheck?
    /// The timing rules the plan was made with (`JourneyRules.planVersion`); absent for a plan
    /// made before arrive-by planning, which left at the destination's start. JSON `planVersion`.
    public var planVersion: Int?

    public init(origin: JourneyStop, destination: JourneyStop, legs: [JourneyLeg], otherRoutes: [[JourneyLeg]] = [],
                check: JourneyCheck? = nil, planVersion: Int? = nil) {
        self.planVersion = planVersion
        self.check = check
        self.origin = origin
        self.destination = destination
        self.legs = legs
        self.otherRoutes = otherRoutes
    }

    public var activeLeg: JourneyLeg? { legs.first { $0.isActive } }
    public var isFinished: Bool { !legs.isEmpty && legs.allSatisfy(\.isDone) }
    public var hasOwnerLegs: Bool { legs.contains { $0.source == .owner } }

    /// True when a router could improve this journey: the person has changed nothing, no leg
    /// came from a router (it is Apple Maps' walk, station, walk, or nothing), and the ends are
    /// too far apart for one walk. A router that already answered "no route" (after the longer
    /// retry) is not asked again by itself. Used to upgrade a poor cached plan once.
    public var needsTransitUpgrade: Bool {
        guard !legs.isEmpty, !hasOwnerLegs, !legs.contains(where: { $0.source == .router }),
              origin.distance(to: destination).map({ $0 > JourneyRules.walkOnlyMeters }) ?? false else { return false }
        if let check, check.retriedNoRoute, check.findings.contains(where: { $0.code == RouteFindingCode.noRoute }) { return false }
        return true
    }

    public func index(of legId: String) -> Int? { legs.firstIndex { $0.id == legId } }

    /// The first leg after `legId` that is not done.
    public func nextLeg(after legId: String) -> JourneyLeg? {
        guard let index = index(of: legId) else { return nil }
        return legs[(index + 1)...].first { !$0.isDone }
    }

    /// The leg to start with: the active one, else the first that is not done.
    public var currentLeg: JourneyLeg? { activeLeg ?? legs.first { !$0.isDone } }

    private enum CodingKeys: String, CodingKey { case origin, destination, legs, otherRoutes, check, planVersion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origin = try c.decode(JourneyStop.self, forKey: .origin)
        destination = try c.decode(JourneyStop.self, forKey: .destination)
        legs = c.decodeLossyArray(JourneyLeg.self, forKey: .legs, decoder: decoder)
        let others = (try? c.decodeIfPresent([Failable<[JourneyLeg]>].self, forKey: .otherRoutes)) ?? nil
        otherRoutes = (others ?? []).compactMap(\.value).filter { !$0.isEmpty }
        check = (try? c.decodeIfPresent(JourneyCheck.self, forKey: .check)) ?? nil
        planVersion = (try? c.decodeIfPresent(Int.self, forKey: .planVersion)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(origin, forKey: .origin)
        try c.encode(destination, forKey: .destination)
        try c.encode(legs, forKey: .legs)
        if !otherRoutes.isEmpty { try c.encode(otherRoutes, forKey: .otherRoutes) }
        try c.encodeIfPresent(check, forKey: .check)
        try c.encodeIfPresent(planVersion, forKey: .planVersion)
    }
}

/// The leg that is active in the trip, with where it belongs.
public struct ActiveJourneyLeg: Sendable, Hashable {
    public var itemId: String
    public var journey: Journey
    public var leg: JourneyLeg
    public var index: Int

    public init(itemId: String, journey: Journey, leg: JourneyLeg, index: Int) {
        self.itemId = itemId
        self.journey = journey
        self.leg = leg
        self.index = index
    }
}

// MARK: - Rules

public enum JourneyRules {
    /// Origin and destination closer than this get a single walk leg.
    public static let walkOnlyMeters = 1500.0
    /// Minutes between a flight's scheduled landing and leaving the airport (immigration, baggage,
    /// customs): the time a journey from the airport is planned for, so the router offers trains
    /// that can be caught.
    public static let airportArrivalBufferMinutes = 70

    /// When to plan a journey that starts at `start`: an airport start waits out the arrival buffer.
    public static func transitDeparture(start: Date, fromAirport: Bool) -> Date {
        fromAirport ? start.addingTimeInterval(Double(airportArrivalBufferMinutes) * 60) : start
    }

    /// Walking pace used for estimates (the scheduler's 80 m per minute).
    public static let walkMetersPerMinute = 80.0

    public static func walkMinutes(meters: Double) -> Int {
        max(1, Int((meters / walkMetersPerMinute).rounded(.up)))
    }

    /// The default journey: one walk when origin and destination are within `walkOnlyMeters`
    /// (or when no stations are given); else walk to the departure station, ride to the arrival
    /// station, walk to the destination. Leg ids are `<itemId>#1`, `#2`, ...; source `mapkit`.
    public static func defaultJourney(
        itemId: String, origin: JourneyStop, destination: JourneyStop,
        departureStation: JourneyStop?, arrivalStation: JourneyStop?
    ) -> Journey {
        func id(_ n: Int) -> String { "\(itemId)#\(n)" }
        let close = origin.distance(to: destination).map { $0 <= walkOnlyMeters } ?? false
        guard !close, var departure = departureStation, var arrival = arrivalStation,
              departure.distance(to: arrival).map({ $0 > 1 }) ?? (departure.name != arrival.name) else {
            return Journey(origin: origin, destination: destination, legs: [
                JourneyLeg(id: id(1), kind: .walk, source: .mapkit, from: origin, to: destination),
            ])
        }
        departure.isStation = true
        arrival.isStation = true
        return Journey(origin: origin, destination: destination, legs: [
            JourneyLeg(id: id(1), kind: .walk, source: .mapkit, from: origin, to: departure),
            JourneyLeg(id: id(2), kind: .ride, source: .mapkit, from: departure, to: arrival),
            JourneyLeg(id: id(3), kind: .walk, source: .mapkit, from: arrival, to: destination),
        ])
    }

    /// A station found near one end of a journey.
    public struct StationCandidate: Sendable, Hashable {
        public var stop: JourneyStop
        /// Walking distance by route, when it could be worked out.
        public var walkMeters: Double?

        public init(stop: JourneyStop, walkMeters: Double? = nil) {
            self.stop = stop
            self.walkMeters = walkMeters
        }
    }

    /// Stations in order of preference near `place`: names containing more of `preferredNameParts`
    /// first (for an airport: the airport's name and the terminal), then names that say they are
    /// a station, then names that say nothing, then bus stops, taxi ranks and bike or car hire, then by walking distance (straight-line distance times 1.3 when no route is
    /// known). Duplicates (same name within 150 m) are dropped.
    public static func rankStations(
        _ candidates: [StationCandidate], near place: JourneyStop, preferredNameParts: [String] = []
    ) -> [StationCandidate] {
        let parts = preferredNameParts.map { $0.lowercased() }.filter { !$0.isEmpty }
        func matched(_ c: StationCandidate) -> Int {
            let name = c.stop.name.lowercased()
            return parts.filter { name.contains($0) }.count
        }
        /// 0: a rail or metro station by its name; 1: no telling; 2: a bus stop.
        func tier(_ c: StationCandidate) -> Int {
            let name = c.stop.name.lowercased()
            // Bus stops, taxi ranks, bike and car hire: public transport, but not a train.
            let notRail = ["stop", "bus", "taxi", "タクシー", "バス", "停留所", "のりば", "乗り場", "parking", "rent",
                           "bicycle", "cycle", "share"]
            if notRail.contains(where: { name.contains($0) }) { return 2 }
            return name.contains("station") || name.contains("駅") || name.contains("eki") ? 0 : 1
        }
        func meters(_ c: StationCandidate) -> Double {
            c.walkMeters ?? c.stop.distance(to: place).map { $0 * 1.3 } ?? .greatestFiniteMagnitude
        }
        var unique: [StationCandidate] = []
        for candidate in candidates {
            if let index = unique.firstIndex(where: {
                $0.stop.name == candidate.stop.name && ($0.stop.distance(to: candidate.stop) ?? 0) < 150
            }) {
                if meters(candidate) < meters(unique[index]) { unique[index] = candidate }
            } else {
                unique.append(candidate)
            }
        }
        return unique.enumerated().sorted { a, b in
            let ma = matched(a.element), mb = matched(b.element)
            if ma != mb { return ma > mb }
            let ta = tier(a.element), tb = tier(b.element)
            if ta != tb { return ta < tb }
            let da = meters(a.element), db = meters(b.element)
            if da != db { return da < db }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Name parts that pick an airport's own station: the airport's distinctive name
    /// ("Narita International Airport" gives "narita"), "airport", and "terminal <n>" when the
    /// terminal is known ("1" or "Terminal 1").
    public static func airportNameParts(airportName: String, terminal: String?) -> [String] {
        let generic: Set<String> = ["international", "airport", "intl", "intl.", "tokyo"]
        var parts: [String] = []
        if let word = airportName.split(separator: " ").map({ String($0).lowercased() })
            .first(where: { !generic.contains($0) }) {
            parts.append(word)
        }
        parts.append("airport")
        if let terminal = terminal?.trimmingCharacters(in: .whitespaces), !terminal.isEmpty {
            let number = terminal.lowercased().replacingOccurrences(of: "terminal", with: "")
                .trimmingCharacters(in: .whitespaces)
            parts.append("terminal " + number)
        }
        return parts
    }

    /// True when an item is a "go somewhere" step that can own a journey: it has a place with
    /// coordinates, it is not a "Leave" step or cancelled, the traveller is not already there,
    /// and the place before it is a different place or an airport.
    public static func needsJourney(_ entry: ScheduledItem, in trip: EffectiveTrip) -> Bool {
        guard !entry.isCancelled, !entry.isAlreadyThere, entry.stayRole != .leave,
              let place = trip.destinationPlace(of: entry.item), place.hasCoordinates else { return false }
        switch entry.origin {
        case .place(let id)?: return id != place.id && trip.places[id]?.hasCoordinates == true
        case .airport?: return true
        case nil: return false
        }
    }
}

extension EffectiveTrip {
    /// Where an item leads: its place, an activity's meeting place, a booked ride's boarding
    /// station (for its departure), or a stay's place.
    public func destinationPlace(of item: PlanItem) -> Place? {
        if let place = place(for: item) { return place }
        if case .activity(let activity)? = booking(for: item)?.details, let id = activity.meetingPlaceId {
            return places[id]
        }
        if case .transport(let ride)? = booking(for: item)?.details, ride.mode != .walk,
           anchor(of: item) != .transportArrival, let id = ride.fromPlaceId {
            return places[id]
        }
        if let bookingId = item.bookingId, case .stay? = bookings[bookingId]?.details {
            return stayPlace(forBooking: bookingId)
        }
        return nil
    }

    /// The journey of an item, if one has been made.
    public func journey(for itemId: String) -> Journey? { journeys[itemId] }

    /// The one active leg in the trip (the first found, by item id, should stored data hold more).
    public var activeLeg: ActiveJourneyLeg? {
        for itemId in journeys.keys.sorted() {
            guard let journey = journeys[itemId], let index = journey.legs.firstIndex(where: \.isActive) else { continue }
            return ActiveJourneyLeg(itemId: itemId, journey: journey, leg: journey.legs[index], index: index)
        }
        return nil
    }
}

// MARK: - Edits

extension Edits {
    /// Which end of a leg to change.
    public enum LegEnd: Sendable, Hashable { case from, to }

    /// The one active leg in the overlay.
    public var activeLeg: (itemId: String, legId: String)? {
        for itemId in journeys.keys.sorted() {
            if let leg = journeys[itemId]?.activeLeg { return (itemId, leg.id) }
        }
        return nil
    }

    /// Stores a journey for an item (a generated default, say). Keeps the single-active rule:
    /// only the first active leg of `journey` stays active, and if it has one every other leg in
    /// the trip is set back to upcoming.
    public mutating func setJourney(_ journey: Journey, forItem itemId: String, base: Pack) throws(EditError) {
        try requireItem(itemId, base: base)
        var journey = journey
        var seenActive = false
        for index in journey.legs.indices where journey.legs[index].isActive {
            if seenActive { journey.legs[index].status = .upcoming }
            seenActive = true
        }
        if seenActive { deactivateAllLegs() }
        journeys[itemId] = journey
    }

    /// Replaces an item's journey with a planner's result, unless the person has made or changed
    /// any leg of the current one (owner edits are never overwritten). Statuses carry over for
    /// legs with the same id. The journey is stamped with the current `JourneyRules.planVersion`.
    /// Returns true when the journey was replaced.
    @discardableResult
    public mutating func applyPlan(
        _ legs: [JourneyLeg], origin: JourneyStop, destination: JourneyStop, forItem itemId: String, base: Pack,
        otherRoutes: [[JourneyLeg]] = [], check: JourneyCheck? = nil
    ) throws(EditError) -> Bool {
        try requireItem(itemId, base: base)
        if let existing = journeys[itemId], existing.hasOwnerLegs { return false }
        let old = journeys[itemId]
        var planned = legs
        for index in planned.indices {
            planned[index].status = old?.legs.first { $0.id == planned[index].id }?.status ?? .upcoming
        }
        journeys[itemId] = nil
        try setJourney(Journey(origin: origin, destination: destination, legs: planned, otherRoutes: otherRoutes, check: check,
                               planVersion: JourneyRules.planVersion),
                       forItem: itemId, base: base)
        return true
    }

    /// Swaps the journey's legs for one of its other routes; the route that was shown takes the
    /// other's place in the list. Every leg of the new route starts as upcoming. Refused (returns
    /// false) when the person has made or changed any leg of the current route, or the index is
    /// unknown.
    @discardableResult
    public mutating func useOtherRoute(at index: Int, ofItem itemId: String) throws(EditError) -> Bool {
        guard let journey = journeys[itemId] else { throw .journeyNotFound(itemId) }
        guard journey.otherRoutes.indices.contains(index), !journey.hasOwnerLegs else { return false }
        var updated = journey
        let chosen = updated.otherRoutes[index]
        updated.otherRoutes[index] = journey.legs
        updated.legs = chosen
        updated.check = nil  // the findings belonged to the route that was shown before
        for position in updated.legs.indices { updated.legs[position].status = .upcoming }
        journeys[itemId] = nil
        journeys[itemId] = updated
        return true
    }

    /// Stores the route check's result for a journey (a re-check keeps what the person already
    /// dismissed while the same findings stand; see `JourneyCheck.updated`).
    public mutating func setJourneyCheck(_ check: JourneyCheck?, ofItem itemId: String) {
        guard journeys[itemId] != nil else { return }
        journeys[itemId]!.check = check.map { journeys[itemId]!.check?.carryingDismissals(into: $0) ?? $0 }
    }

    /// "Looks right": hides the journey's badge until it is planned again.
    public mutating func dismissJourneyCheck(ofItem itemId: String) {
        guard var check = journeys[itemId]?.check else { return }
        check.dismissAllWarnings()
        journeys[itemId]!.check = check
    }

    /// Forgets an item's journey; the app makes a new default one.
    public mutating func removeJourney(ofItem itemId: String) {
        journeys[itemId] = nil
    }

    /// Makes a leg the active one; any other active leg in the trip goes back to upcoming.
    public mutating func activateLeg(_ legId: String, ofItem itemId: String) throws(EditError) {
        let index = try requireLeg(legId, ofItem: itemId)
        deactivateAllLegs()
        journeys[itemId]!.legs[index].status = .active
    }

    /// Sets an active leg back to upcoming (nothing is active afterwards).
    public mutating func deactivateLeg(_ legId: String, ofItem itemId: String) throws(EditError) {
        let index = try requireLeg(legId, ofItem: itemId)
        if journeys[itemId]!.legs[index].isActive { journeys[itemId]!.legs[index].status = .upcoming }
    }

    /// Sets a done (or active) leg back to upcoming.
    public mutating func reopenLeg(_ legId: String, ofItem itemId: String) throws(EditError) {
        let index = try requireLeg(legId, ofItem: itemId)
        journeys[itemId]!.legs[index].status = .upcoming
    }

    /// Marks a leg done. Returns the next leg that is not done (to offer it), and makes it active
    /// when `activateNext` is true.
    @discardableResult
    public mutating func markLegDone(
        _ legId: String, ofItem itemId: String, activateNext: Bool = false
    ) throws(EditError) -> String? {
        let index = try requireLeg(legId, ofItem: itemId)
        journeys[itemId]!.legs[index].status = .done
        guard let next = journeys[itemId]!.nextLeg(after: legId) else { return nil }
        if activateNext { try activateLeg(next.id, ofItem: itemId) }
        return next.id
    }

    /// Sets every leg of an item's journey back to upcoming.
    public mutating func resetJourney(ofItem itemId: String) throws(EditError) {
        guard journeys[itemId] != nil else { throw .journeyNotFound(itemId) }
        for index in journeys[itemId]!.legs.indices { journeys[itemId]!.legs[index].status = .upcoming }
    }

    /// Changes one end of a leg (another station, another place). The neighbouring leg that
    /// shared that end follows: the previous leg's `to` for a `from`, the next leg's `from` for
    /// a `to`. Both become the person's (`owner`).
    public mutating func setLegStop(
        _ stop: JourneyStop?, end: LegEnd, ofLeg legId: String, ofItem itemId: String
    ) throws(EditError) {
        let index = try requireLeg(legId, ofItem: itemId)
        var legs = journeys[itemId]!.legs
        switch end {
        case .from:
            let old = legs[index].from
            legs[index].from = stop
            if index > 0, legs[index - 1].to == old {
                legs[index - 1].to = stop
                legs[index - 1].source = .owner
            }
        case .to:
            let old = legs[index].to
            legs[index].to = stop
            if index + 1 < legs.count, legs[index + 1].from == old {
                legs[index + 1].from = stop
                legs[index + 1].source = .owner
            }
        }
        legs[index].source = .owner
        journeys[itemId]!.legs = legs
    }

    /// Adds a leg at `index` (appended when nil). The caller supplies a fresh id. A walk or ride
    /// without ends starts where the leg before ends and ends where the leg after starts. The
    /// leg is the person's; an `active` status follows the single-active rule.
    public mutating func addLeg(_ leg: JourneyLeg, at index: Int? = nil, toItem itemId: String) throws(EditError) {
        guard var journey = journeys[itemId] else { throw .journeyNotFound(itemId) }
        guard !journeys.values.contains(where: { $0.legs.contains { $0.id == leg.id } }) else {
            throw .duplicateId(leg.id)
        }
        let position = index ?? journey.legs.count
        guard position >= 0, position <= journey.legs.count else { throw .indexOutOfRange(position) }
        var leg = leg
        leg.source = .owner
        if leg.kind == .walk || leg.kind == .ride {
            if leg.from == nil { leg.from = position > 0 ? journey.legs[position - 1].to : journey.origin }
            if leg.to == nil {
                leg.to = position < journey.legs.count ? journey.legs[position].from : journey.destination
            }
        }
        let activate = leg.isActive
        if activate { leg.status = .upcoming }
        journey.legs.insert(leg, at: position)
        journeys[itemId] = journey
        if activate { try activateLeg(leg.id, ofItem: itemId) }
    }

    /// Removes a leg.
    public mutating func deleteLeg(_ legId: String, ofItem itemId: String) throws(EditError) {
        let index = try requireLeg(legId, ofItem: itemId)
        journeys[itemId]!.legs.remove(at: index)
        markOwner(itemId)
    }

    /// Moves a leg to position `index` (its final index).
    public mutating func moveLeg(_ legId: String, toIndex index: Int, ofItem itemId: String) throws(EditError) {
        let from = try requireLeg(legId, ofItem: itemId)
        guard journeys[itemId]!.legs.indices.contains(index) else { throw .indexOutOfRange(index) }
        let leg = journeys[itemId]!.legs.remove(at: from)
        journeys[itemId]!.legs.insert(leg, at: index)
        journeys[itemId]!.legs[index].source = .owner
    }

    /// Replaces a whole order of legs; `legIds` must be exactly the journey's legs.
    public mutating func setLegOrder(_ legIds: [String], ofItem itemId: String) throws(EditError) {
        guard let journey = journeys[itemId] else { throw .journeyNotFound(itemId) }
        guard legIds.count == journey.legs.count, Set(legIds) == Set(journey.legs.map(\.id)) else {
            throw .orderMismatch(dayId: itemId)
        }
        journeys[itemId]!.legs = legIds.compactMap { id in journey.legs.first { $0.id == id } }
        markOwner(itemId)
    }

    /// Sets a leg's ride (or other) details: line, colour, direction, stops, minutes, notes, text.
    public mutating func setLegDetails(
        _ details: JourneyLegDetails, ofLeg legId: String, ofItem itemId: String
    ) throws(EditError) {
        let index = try requireLeg(legId, ofItem: itemId)
        var leg = journeys[itemId]!.legs[index]
        leg.line = details.line?.nonBlank
        leg.lineColor = details.lineColor?.nonBlank
        leg.direction = details.direction?.nonBlank
        leg.stops = details.stops.flatMap { $0 >= 0 ? $0 : nil }
        leg.minutes = details.minutes.flatMap { $0 >= 0 ? $0 : nil }
        leg.notes = details.notes?.nonBlank
        leg.text = details.text?.nonBlank
        leg.source = .owner
        journeys[itemId]!.legs[index] = leg
    }

    // MARK: Internals

    private func requireItem(_ itemId: String, base: Pack) throws(EditError) {
        guard apply(self, to: base).items[itemId] != nil else { throw .itemNotFound(itemId) }
    }

    private func requireLeg(_ legId: String, ofItem itemId: String) throws(EditError) -> Int {
        guard let journey = journeys[itemId] else { throw .journeyNotFound(itemId) }
        guard let index = journey.index(of: legId) else { throw .legNotFound(legId) }
        return index
    }

    mutating func deactivateAllLegs() {
        // One active step in the whole trip: an active item step (see `stepStatuses`) goes too.
        for id in stepStatuses.keys where stepStatuses[id] == .active { stepStatuses[id] = nil }
        for itemId in journeys.keys {
            for index in journeys[itemId]!.legs.indices where journeys[itemId]!.legs[index].isActive {
                journeys[itemId]!.legs[index].status = .upcoming
            }
        }
    }

    /// After a structural change, the journey is the person's: a re-plan leaves it alone.
    private mutating func markOwner(_ itemId: String) {
        guard let legs = journeys[itemId]?.legs, !legs.isEmpty, !legs.contains(where: { $0.source == .owner }) else { return }
        for index in legs.indices { journeys[itemId]!.legs[index].source = .owner }
    }
}

// MARK: - Encoded polylines

/// Decodes an encoded polyline (Google's format; precision 5, or 6 or 7 for some routers).
/// Returns what was read before any malformed part.
public func decodePolyline(_ encoded: String, precision: Int = 5) -> [JourneyCoordinate] {
    let bytes = Array(encoded.utf8)
    let factor = pow(10.0, Double(precision))
    var index = 0, lat = 0, lon = 0
    var result: [JourneyCoordinate] = []

    func next() -> Int? {
        var shift = 0, value = 0
        while index < bytes.count {
            let byte = Int(bytes[index]) - 63
            index += 1
            guard byte >= 0, shift < 60 else { return nil }
            value |= (byte & 0x1F) << shift
            shift += 5
            if byte < 0x20 { return (value & 1) != 0 ? ~(value >> 1) : (value >> 1) }
        }
        return nil
    }

    while index < bytes.count {
        guard let dLat = next(), let dLon = next() else { break }
        lat += dLat
        lon += dLon
        result.append(JourneyCoordinate(lat: Double(lat) / factor, lon: Double(lon) / factor))
    }
    return result
}

extension String {
    /// Nil when only whitespace.
    var nonBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
