import Foundation

// Shared pieces of the map layers that show OpenStreetMap places (toilets, bins; Amenities.swift):
// boxes, the regions to ask for, clustering for the map, and the stored copy. Everything here is
// pure; the network call and the disk cache live in the app (docs/AMENITIES.md).

// MARK: - Boxes

/// Anything with an id and a position that the map can cluster (toilets, bins).
public protocol MapSpot: Sendable {
    var id: String { get }
    var lat: Double { get }
    var lon: Double { get }
}

extension MapSpot {
    public var coordinate: JourneyCoordinate { JourneyCoordinate(lat: lat, lon: lon) }
}

/// A latitude/longitude box (south, west, north, east), the shape Overpass takes.
public struct GeoBox: Codable, Sendable, Hashable {
    public var south: Double
    public var west: Double
    public var north: Double
    public var east: Double

    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south
        self.west = west
        self.north = north
        self.east = east
    }

    /// The smallest box holding every point; nil for none.
    public init?(around points: [JourneyCoordinate]) {
        guard let first = points.first else { return nil }
        var box = GeoBox(south: first.lat, west: first.lon, north: first.lat, east: first.lon)
        for p in points.dropFirst() {
            box.south = min(box.south, p.lat)
            box.north = max(box.north, p.lat)
            box.west = min(box.west, p.lon)
            box.east = max(box.east, p.lon)
        }
        self = box
    }

    public var center: JourneyCoordinate { JourneyCoordinate(lat: (south + north) / 2, lon: (west + east) / 2) }

    public func contains(_ c: JourneyCoordinate) -> Bool {
        c.lat >= south && c.lat <= north && c.lon >= west && c.lon <= east
    }

    public func contains(_ other: GeoBox, tolerance: Double = 0) -> Bool {
        other.south >= south - tolerance && other.north <= north + tolerance
            && other.west >= west - tolerance && other.east <= east + tolerance
    }

    public func intersects(_ other: GeoBox) -> Bool {
        !(other.west > east || other.east < west || other.south > north || other.north < south)
    }

    /// Grown by `meters` on every side.
    public func padded(meters: Double) -> GeoBox {
        let dLat = meters / 111_320
        let dLon = meters / (111_320 * max(cos(center.lat * .pi / 180), 0.01))
        return GeoBox(south: south - dLat, west: west - dLon, north: north + dLat, east: east + dLon)
    }

    /// Rounded outwards to `step` degrees, so small moves of a pin give the same box.
    public func roundedOut(step: Double = 0.01) -> GeoBox {
        GeoBox(south: (south / step).rounded(.down) * step, west: (west / step).rounded(.down) * step,
               north: (north / step).rounded(.up) * step, east: (east / step).rounded(.up) * step)
    }

    /// `south,west,north,east` with five decimals, as Overpass reads a bounding box.
    public var overpassText: String {
        String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east)
    }
}

// MARK: - Regions to ask for

public enum MapRegions {
    /// Trip places closer together than this belong to one region (one city).
    public static let clusterMeters = 15_000.0
    /// Margin around a region's places.
    public static let paddingMeters = 3_000.0
    /// Only places in Japan are asked about (the layers are for the Japan trip).
    public static let japan = GeoBox(south: 20, west: 122, north: 46, east: 154)

    /// The places the trip uses: every trip place with coordinates (stays, activities, plans) and
    /// both ends of every journey leg (airports, stations).
    public static func points(in trip: EffectiveTrip) -> [JourneyCoordinate] {
        var result: [JourneyCoordinate] = []
        for place in trip.places.values.sorted(by: { $0.id < $1.id }) {
            if let lat = place.lat, let lon = place.lon { result.append(JourneyCoordinate(lat: lat, lon: lon)) }
        }
        for id in trip.journeys.keys.sorted() {
            guard let journey = trip.journeys[id] else { continue }
            for stop in [journey.origin, journey.destination] + journey.legs.flatMap({ [$0.from, $0.to] }).compactMap({ $0 }) {
                if let c = stop.coordinate { result.append(c) }
            }
        }
        return result
    }

    /// One padded box per group of nearby points (single-link: a point joins a group when it is
    /// within `clusterMeters` of any member), rounded outwards and sorted. Points outside
    /// `within` are ignored; boxes that end up overlapping are merged.
    public static func regions(
        around points: [JourneyCoordinate], clusterMeters: Double = clusterMeters,
        paddingMeters: Double = paddingMeters, within: GeoBox? = japan
    ) -> [GeoBox] {
        let usable = points.filter { within?.contains($0) ?? true }
        var groups: [[JourneyCoordinate]] = []
        for point in usable {
            let near = groups.indices.filter { i in groups[i].contains { $0.distance(to: point) <= clusterMeters } }
            if near.isEmpty {
                groups.append([point])
            } else {
                var merged = [point]
                for i in near.reversed() { merged += groups.remove(at: i) }
                groups.append(merged)
            }
        }
        var boxes = groups.compactMap { GeoBox(around: $0)?.padded(meters: paddingMeters).roundedOut() }
        // Merge boxes that overlap after padding, until none do.
        var changed = true
        while changed {
            changed = false
            outer: for i in boxes.indices {
                for j in boxes.indices where j > i && boxes[i].intersects(boxes[j]) {
                    let a = boxes[i], b = boxes[j]
                    boxes[i] = GeoBox(south: min(a.south, b.south), west: min(a.west, b.west),
                                      north: max(a.north, b.north), east: max(a.east, b.east))
                    boxes.remove(at: j)
                    changed = true
                    break outer
                }
            }
        }
        return boxes.sorted { ($0.south, $0.west) < ($1.south, $1.west) }
    }

    /// True when every wanted region lies inside a region already fetched (to 0.005°).
    public static func covers(_ fetched: [GeoBox], _ wanted: [GeoBox]) -> Bool {
        wanted.allSatisfy { w in fetched.contains { $0.contains(w, tolerance: 0.005) } }
    }
}

// MARK: - Clusters

public enum MapSpots {
    /// The eight-point compass word for a bearing in degrees.
    public static func compassWord(_ degrees: Double) -> String {
        let words = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        let normalised = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return words[Int((normalised / 45).rounded()) % 8]
    }

    /// A marker on the map: one spot, or several close together on screen.
    public struct Cluster: Sendable, Hashable, Identifiable {
        public var id: String
        public var center: JourneyCoordinate
        public var spotIds: [String]
        public var count: Int { spotIds.count }

        public init(id: String, center: JourneyCoordinate, spotIds: [String]) {
            self.id = id
            self.center = center
            self.spotIds = spotIds
        }
    }

    /// Groups the spots inside `visible` on a grid about `cellsAcross` cells wide (cells are
    /// square on the ground). A cell with one spot gives that spot (id = the spot's id); a cell
    /// with more gives a cluster at their mean position. At most `limit` markers, biggest first.
    public static func clusters<Spot: MapSpot>(
        _ spots: [Spot], in visible: GeoBox, cellsAcross: Int = 7, limit: Int = 80
    ) -> [Cluster] {
        let width = max(visible.east - visible.west, 1e-6)
        let cellLon = width / Double(max(cellsAcross, 1))
        let cellLat = cellLon * max(cos(visible.center.lat * .pi / 180), 0.01)
        var cells: [String: [Spot]] = [:]
        for spot in spots where visible.contains(JourneyCoordinate(lat: spot.lat, lon: spot.lon)) {
            let x = Int(((spot.lon - visible.west) / cellLon).rounded(.down))
            let y = Int(((spot.lat - visible.south) / cellLat).rounded(.down))
            cells["\(x):\(y)", default: []].append(spot)
        }
        // Groups as lists of spots; then neighbours on either side of a cell edge that would draw
        // on top of each other (closer than three quarters of a cell) are joined.
        var groups = cells.keys.sorted().compactMap { cells[$0] }
        func centre(_ members: [Spot]) -> JourneyCoordinate {
            JourneyCoordinate(lat: members.map(\.lat).reduce(0, +) / Double(members.count),
                              lon: members.map(\.lon).reduce(0, +) / Double(members.count))
        }
        var merged = true
        while merged {
            merged = false
            search: for i in groups.indices {
                let a = centre(groups[i])
                for j in groups.indices where j > i {
                    let b = centre(groups[j])
                    let dx = (a.lon - b.lon) / cellLon, dy = (a.lat - b.lat) / cellLat
                    if (dx * dx + dy * dy).squareRoot() < 0.75 {
                        groups[i] += groups.remove(at: j)
                        merged = true
                        break search
                    }
                }
            }
        }
        let result = groups.map { members -> Cluster in
            if members.count == 1 {
                return Cluster(id: members[0].id, center: JourneyCoordinate(lat: members[0].lat, lon: members[0].lon), spotIds: [members[0].id])
            }
            let ids = members.map(\.id).sorted()
            return Cluster(id: "cluster:" + ids[0], center: centre(members), spotIds: ids)
        }
        return result.sorted { ($1.count, $0.id) < ($0.count, $1.id) }.prefix(max(0, limit)).map { $0 }
    }
}

// MARK: - The stored copy

/// What the app keeps on disk: the spots, the regions they cover and when they were fetched.
/// Toilets and bins use it as `AmenityCache`.
public struct SpotCache<Spot: MapSpot & Codable & Hashable & Sendable>: Codable, Sendable, Hashable {
    public static var maxAge: TimeInterval { 7 * 86_400 }

    public var fetchedAt: Date
    public var regions: [GeoBox]
    public var spots: [Spot]
    /// Where the copy came from: `travalo-server`, `bundled`, or the Overpass host that answered.
    public var source: String?
    /// When the Travalo server was last asked (it may have answered "nothing new").
    public var checkedAt: Date?
    /// The server's entity tag for this copy, sent back as `If-None-Match`.
    public var etag: String?

    public init(fetchedAt: Date, regions: [GeoBox], spots: [Spot], source: String? = nil,
                checkedAt: Date? = nil, etag: String? = nil) {
        self.fetchedAt = fetchedAt
        self.regions = regions
        self.spots = spots
        self.source = source
        self.checkedAt = checkedAt
        self.etag = etag
    }

    /// This copy laid over an older one: the older spots and regions outside this copy's regions
    /// are kept (a city the server does not cover but Overpass once answered for), the rest replaced.
    public func merged(over older: SpotCache<Spot>?) -> SpotCache<Spot> {
        guard let older else { return self }
        var result = self
        let ids = Set(spots.map(\.id))
        result.spots += older.spots.filter { spot in
            !ids.contains(spot.id) && !regions.contains { $0.contains(spot.coordinate) }
        }
        result.regions += older.regions.filter { old in !regions.contains { $0.contains(old, tolerance: 0.005) } }
        return result
    }

    /// True when the copy is older than seven days or does not cover every wanted region.
    public func needsRefresh(for wanted: [GeoBox], now: Date, maxAge: TimeInterval = maxAge) -> Bool {
        if now.timeIntervalSince(fetchedAt) >= maxAge { return true }
        return !MapRegions.covers(regions, wanted)
    }

    /// "Updated today", "Updated yesterday", "Updated 3 days ago".
    public func ageText(now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: fetchedAt),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Updated today"
        case 1: return "Updated yesterday"
        default: return "Updated \(days) days ago"
        }
    }
}

extension MapSpots {
    /// ISO 8601 with or without fractional seconds (`2026-11-16T10:00:00.000Z`).
    static func parseDate(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
