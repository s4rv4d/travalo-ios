import Foundation

// Public toilets and rubbish bins from OpenStreetMap (Overpass API), and konbini (7-Eleven,
// FamilyMart, Lawson) found through Apple Maps. Everything here is pure: the query, reading the
// answer, what the tags mean, the nearest ones and the konbini name rules. Regions, boxes,
// clustering and the stored copy are in MapSpots.swift; the
// network calls and the disk copy live in the app (docs/AMENITIES.md).

/// What a pin on the amenities layer is.
public enum AmenityKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case toilet, bin, konbini

    public var id: String { rawValue }

    /// The chip's label.
    public var chipTitle: String {
        switch self {
        case .toilet: "Toilets"
        case .bin: "Bins"
        case .konbini: "Konbini"
        }
    }

    /// The SF Symbol of the pin.
    public var symbol: String {
        switch self {
        case .toilet: "toilet"
        case .bin: "trash"
        case .konbini: "storefront"
        }
    }
}

// MARK: - Regions to ask for

public enum AmenityRegions {
    /// One Overpass QL request for every region: toilets (nodes, ways and relations, with a centre),
    /// waste baskets and recycling bins (nodes only; recycling centres are left out).
    public static func overpassQuery(_ regions: [GeoBox], timeoutSeconds: Int = 180) -> String {
        var lines = ["[out:json][timeout:\(timeoutSeconds)];", "("]
        for box in regions {
            let b = box.overpassText
            lines.append("  nwr[\"amenity\"=\"toilets\"](\(b));")
            lines.append("  node[\"amenity\"=\"waste_basket\"](\(b));")
            lines.append("  node[\"amenity\"=\"recycling\"][\"recycling_type\"!=\"centre\"](\(b));")
        }
        lines.append(");")
        lines.append("out center tags;")
        return lines.joined(separator: "\n")
    }
}

// MARK: - A toilet or bin

/// One public toilet or bin from OpenStreetMap, with its tags kept as they were. Shaped like a
/// `MapSpot` (id, position, tags), so the server and the stored copy use the same layout.
public struct Amenity: Codable, Sendable, Hashable, Identifiable, MapSpot {
    /// `node/123`, `way/456` or `relation/789`.
    public var id: String
    public var lat: Double
    public var lon: Double
    public var tags: [String: String]

    public init(id: String, lat: Double, lon: Double, tags: [String: String]) {
        self.id = id
        self.lat = lat
        self.lon = lon
        self.tags = tags
    }

    /// True for an `amenity` value this layer shows, leaving out recycling centres and toilets or
    /// bins that are private or closed to the public.
    public static func isWanted(_ tags: [String: String]) -> Bool {
        switch tags["amenity"] {
        case "toilets", "waste_basket": break
        case "recycling": if tags["recycling_type"] == "centre" { return false }
        default: return false
        }
        switch tags["access"]?.lowercased() {
        case "private", "no": return false
        default: return true
        }
    }

    /// `.toilet` for `amenity=toilets`, else `.bin` (waste baskets and recycling bins).
    public var kind: AmenityKind { tags["amenity"] == "toilets" ? .toilet : .bin }

    public var isRecycling: Bool { tags["amenity"] == "recycling" }

    private func tag(_ keys: String...) -> String? {
        for key in keys {
            if let value = tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return nil
    }

    private func yes(_ key: String) -> Bool? {
        switch tags[key]?.lowercased() {
        case "yes", "true", "1": return true
        case "no", "false", "0": return false
        default: return nil
        }
    }

    /// Names that only say "toilet" or "bin" in some language: not a real name.
    static let genericNames: Set<String> = [
        "トイレ", "お手洗い", "おてあらい", "公衆トイレ", "公衆便所", "便所", "化粧室", "多目的トイレ", "wc",
        "toilet", "toilets", "public toilet", "public toilets", "restroom", "restrooms",
        "ごみ箱", "くず入れ", "ゴミ箱", "リサイクルボックス", "waste basket", "trash can", "rubbish bin", "recycling",
    ]

    /// The English name when mapped, else the name; nil when the name only says "toilet".
    public var name: String? {
        guard let value = tag("name:en", "name", "name:ja"), !Self.genericNames.contains(value.lowercased()) else {
            return nil
        }
        return value
    }

    /// The local name as written when it is not what `title` shows (for matching a sign).
    public var localName: String? {
        guard let local = tag("name", "name:ja"), local != name, !Self.genericNames.contains(local.lowercased()) else {
            return nil
        }
        return local
    }

    public var title: String {
        if let name { return name }
        switch kind {
        case .toilet: return "Public toilet"
        case .bin: return isRecycling ? "Recycling bin" : "Rubbish bin"
        case .konbini: return "Konbini"
        }
    }

    /// `opening_hours` as written, `24/7` read out.
    public var hoursText: String? {
        guard let hours = tag("opening_hours") else { return nil }
        return hours == "24/7" ? "Open 24 hours" : hours
    }

    /// `fee=yes` / `no`; nil when not mapped.
    public var fee: Bool? { yes("fee") }

    /// "Free", "Fee: 100 JPY" or "Fee to use"; nil when not mapped.
    public var feeText: String? {
        switch fee {
        case true?: return tag("charge").map { "Fee: \($0)" } ?? "Fee to use"
        case false?: return "Free"
        case nil: return nil
        }
    }

    public enum Wheelchair: String, Sendable, Hashable {
        case yes, limited, no
    }

    /// From `wheelchair` (or `toilets:wheelchair`); nil when not mapped.
    public var wheelchair: Wheelchair? {
        switch tag("wheelchair", "toilets:wheelchair")?.lowercased() {
        case "yes", "designated": return .yes
        case "limited": return .limited
        case "no": return .no
        default: return nil
        }
    }

    public var wheelchairText: String? {
        switch wheelchair {
        case .yes: return "Wheelchair accessible"
        case .limited: return "Partly wheelchair accessible"
        case .no: return "Not wheelchair accessible"
        case nil: return nil
        }
    }

    /// Who may use it, when it is not everyone (`access=customers`).
    public var accessText: String? {
        switch tags["access"]?.lowercased() {
        case "customers": return "Customers only"
        case "permit": return "Permit needed"
        default: return nil
        }
    }

    /// "Unisex", "Men and women" and so on, from `unisex`, `male`, `female`.
    public var genderText: String? {
        if yes("unisex") == true { return "Unisex" }
        switch (yes("male"), yes("female")) {
        case (true?, true?): return "Men and women"
        case (true?, _): return "Men"
        case (_, true?): return "Women"
        default: return nil
        }
    }

    public var hasChangingTable: Bool { yes("changing_table") == true }

    /// How it flushes, from `toilets:disposal` (`flush`, `pitlatrine`, `chemical`...).
    public var disposalText: String? {
        switch tags["toilets:disposal"]?.lowercased() {
        case "flush": return "Flush toilet"
        case "pitlatrine": return "Pit latrine"
        case "chemical": return "Chemical toilet"
        case "bucket": return "Bucket"
        default: return nil
        }
    }

    public var operatorName: String? { tag("operator:en", "operator") }
    public var notes: String? { tag("description:en", "description", "note:en", "note") }
    public var level: String? { tag("level", "level:ref") }

    /// Floor in words: `0` is ground, `1` the first floor up, `-1` the first basement.
    public var levelText: String? {
        guard let level else { return nil }
        guard let n = Int(level) else { return "Level \(level)" }
        if n == 0 { return "Ground level" }
        return n > 0 ? "Floor \(n) above ground" : "Basement \(-n)"
    }

    /// Indoors (inside a building or station) when tagged so.
    public var isIndoor: Bool { yes("indoor") == true || tags["location"] == "indoor" }

    /// The last time a mapper checked it, `YYYY-MM-DD` (or `YYYY-MM`, `YYYY`) as tagged.
    public var checkDate: String? { tag("check_date", "survey:date", "survey_date") }

    public var openStreetMapURL: URL? { URL(string: "https://www.openstreetmap.org/\(id)") }

    /// A short summary line for lists: "Free · Wheelchair accessible · Open 24 hours".
    public var summary: String? {
        let parts = [feeText, kind == .toilet ? wheelchairText : nil, hoursText, accessText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Labelled facts for the detail sheet, in reading order.
    public var facts: [(label: String, value: String)] {
        var result: [(String, String)] = []
        if kind == .toilet {
            result.append(("Fee", feeText ?? "Not mapped"))
            result.append(("Accessible", wheelchairText ?? "Not mapped"))
            if let genderText { result.append(("For", genderText)) }
            if hasChangingTable { result.append(("Baby changing", "Changing table")) }
            if let disposalText { result.append(("Type", disposalText)) }
        } else if isRecycling {
            result.append(("Type", "Recycling bin"))
        }
        if let hoursText { result.append(("Hours", hoursText)) }
        else if kind == .toilet { result.append(("Hours", "Not mapped")) }
        if let accessText { result.append(("Access", accessText)) }
        if isIndoor { result.append(("Where", "Indoors")) }
        if let levelText { result.append(("Level", levelText)) }
        if let operatorName { result.append(("Run by", operatorName)) }
        if let localName { result.append(("Local name", localName)) }
        return result
    }
}

// MARK: - Reading an Overpass answer

public enum OverpassAmenities {
    public enum ReadError: Error, Equatable {
        case notOverpassJSON
    }

    private struct Response: Decodable {
        var elements: [Element]
        var osm3s: Meta?
        var remark: String?
    }

    private struct Meta: Decodable {
        var timestamp_osm_base: String?
    }

    private struct Element: Decodable {
        var type: String
        var id: Int64
        var lat: Double?
        var lon: Double?
        var center: Center?
        var tags: [String: String]?
    }

    private struct Center: Decodable {
        var lat: Double
        var lon: Double
    }

    public struct Result: Sendable, Equatable {
        public var amenities: [Amenity]
        public var dataTimestamp: String?
        public var remark: String?
    }

    /// Toilets and bins from an `out center tags;` answer. Nodes use their position, ways and
    /// relations their centre; elements without either, without tags, private ones, recycling
    /// centres and duplicates are skipped.
    public static func read(_ data: Data) throws -> Result {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw ReadError.notOverpassJSON }
        var seen: Set<String> = []
        var found: [Amenity] = []
        for element in response.elements {
            let id = "\(element.type)/\(element.id)"
            guard !seen.contains(id), let tags = element.tags, Amenity.isWanted(tags) else { continue }
            guard let lat = element.lat ?? element.center?.lat, let lon = element.lon ?? element.center?.lon else { continue }
            seen.insert(id)
            found.append(Amenity(id: id, lat: lat, lon: lon, tags: tags))
        }
        return Result(amenities: found, dataTimestamp: response.osm3s?.timestamp_osm_base, remark: response.remark)
    }
}

// MARK: - The Travalo server's copy

public typealias AmenityCache = SpotCache<Amenity>

/// `GET /v1/amenities` on the Travalo server, and the snapshot bundled with the app (the same
/// JSON): the server asks Overpass once a week per city and keeps the answers.
public enum AmenityServerCopy {
    public enum ReadError: Error, Equatable {
        case notServerJSON
        /// The server has not fetched any city yet.
        case empty
    }

    private struct Response: Decodable {
        struct Region: Decodable {
            var id: String
            var bbox: [Double]
            var fetchedAt: String?
        }
        struct Item: Decodable {
            var id: String
            var lat: Double
            var lon: Double
            var tags: [String: String]?
        }
        var regions: [Region]
        var spots: [Item]
    }

    /// The copy as the app stores it: the cities fetched so far, dated by the oldest of them.
    public static func read(_ data: Data, source: String, checkedAt: Date? = nil, etag: String? = nil) throws -> AmenityCache {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw ReadError.notServerJSON }
        var boxes: [GeoBox] = []
        var dates: [Date] = []
        for region in response.regions {
            guard region.bbox.count == 4, let text = region.fetchedAt, let date = MapSpots.parseDate(text) else { continue }
            boxes.append(GeoBox(south: region.bbox[0], west: region.bbox[1], north: region.bbox[2], east: region.bbox[3]))
            dates.append(date)
        }
        guard let oldest = dates.min() else { throw ReadError.empty }
        var seen: Set<String> = []
        let items = response.spots.compactMap { s -> Amenity? in
            guard let tags = s.tags, Amenity.isWanted(tags), seen.insert(s.id).inserted else { return nil }
            return Amenity(id: s.id, lat: s.lat, lon: s.lon, tags: tags)
        }
        return AmenityCache(fetchedAt: oldest, regions: boxes, spots: items, source: source, checkedAt: checkedAt, etag: etag)
    }
}

// MARK: - Nearest

public enum Amenities {
    public struct Nearby<Spot: MapSpot>: Sendable {
        public var spot: Spot
        /// Straight-line metres.
        public var meters: Double
        /// Compass bearing from the point asked about, degrees clockwise from north.
        public var bearing: Double
        public var direction: String { MapSpots.compassWord(bearing) }
        /// Walking estimate: the straight line plus a quarter, at the scheduler's 80 m a minute.
        public var walkMinutes: Int { JourneyRules.walkMinutes(meters: meters * 1.25) }
    }

    /// The `limit` closest spots to `point`, nearest first, within `maxMeters` when given.
    public static func nearest<Spot: MapSpot>(
        _ spots: [Spot], to point: JourneyCoordinate, limit: Int = 5, maxMeters: Double? = nil
    ) -> [Nearby<Spot>] {
        spots.map { spot in
            let target = JourneyCoordinate(lat: spot.lat, lon: spot.lon)
            return Nearby(spot: spot, meters: point.distance(to: target), bearing: WalkWaypoints.bearing(from: point, to: target))
        }
        .filter { maxMeters == nil || $0.meters <= maxMeters! }
        .sorted { ($0.meters, $0.spot.id) < ($1.meters, $1.spot.id) }
        .prefix(max(0, limit)).map { $0 }
    }

    /// The amenities of the chosen kinds (`.konbini` never matches an OpenStreetMap amenity).
    public static func filter(_ amenities: [Amenity], kinds: Set<AmenityKind>) -> [Amenity] {
        amenities.filter { kinds.contains($0.kind) }
    }
}

// MARK: - Konbini

/// The three big konbini chains, recognised by name in Apple Maps results. A konbini usually has a
/// toilet and a bin for customers: buy something first.
public enum Konbini {
    public enum Chain: String, CaseIterable, Sendable, Hashable {
        case sevenEleven, familyMart, lawson

        public var displayName: String {
            switch self {
            case .sevenEleven: "7-Eleven"
            case .familyMart: "FamilyMart"
            case .lawson: "Lawson"
            }
        }

        /// What to type into Apple Maps search: the English and the Japanese name.
        public var searchTerms: [String] {
            switch self {
            case .sevenEleven: ["7-Eleven", "セブン-イレブン"]
            case .familyMart: ["FamilyMart", "ファミリーマート"]
            case .lawson: ["Lawson", "ローソン"]
            }
        }

        /// Spellings, lower-cased with spaces and hyphens removed.
        fileprivate var needles: [String] {
            switch self {
            case .sevenEleven: ["7eleven", "seveneleven", "セブンイレブン", "セブンーイレブン"]
            case .familyMart: ["familymart", "ファミリーマート", "ファミマ"]
            case .lawson: ["lawson", "ローソン"]
            }
        }
    }

    /// Every query to send for the layer (three chains, two languages each).
    public static var searchTerms: [String] { Chain.allCases.flatMap(\.searchTerms) }

    /// The chain a place name belongs to; nil for anything else (a shop that only has a konbini
    /// brand in a longer name such as "Lawson Station Hotel" still matches, which is rare).
    public static func chain(forName name: String) -> Chain? {
        let folded = name.lowercased().filter { !$0.isWhitespace && !"-‐‑–—－·・.".contains($0) }
        // Hyphens are stripped, so `セブン-イレブン` and `セブンイレブン` fold alike; the long vowel mark `ー` stays.
        for chain in Chain.allCases where chain.needles.contains(where: { folded.contains($0) }) { return chain }
        return nil
    }

    /// The line shown with a konbini.
    public static let hint = "Usually has a toilet and a bin for customers. Buy something first."
}
