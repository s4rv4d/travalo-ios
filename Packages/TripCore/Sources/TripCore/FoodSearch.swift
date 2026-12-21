import Foundation

/// The pure rules behind the map's "Food" layer: the search radius for a zoom, when to offer
/// "Search this area", the walking-time fallback and the Tabelog search link. The searching
/// itself is Apple MapKit on the phone; no restaurant data is fetched or kept here.
public enum FoodRules {
    /// A search never looks closer or further than this, so results stay relevant.
    public static let minRadius = 800.0
    public static let maxRadius = 1_500.0
    /// At most this many places are drawn.
    public static let maxResults = 40
    static let metersPerDegreeLatitude = 111_320.0

    /// Half the height of the visible map, kept between 800 m and 1.5 km.
    public static func radius(latitudeSpan degrees: Double) -> Double {
        guard degrees.isFinite, degrees > 0 else { return minRadius }
        return min(maxRadius, max(minRadius, degrees * metersPerDegreeLatitude / 2))
    }

    /// True when the map has moved far enough from the last search, or been zoomed enough, that
    /// "Search this area" is worth offering: more than 60% of the last radius away, or a radius
    /// 1.6 times larger or smaller. Tiny moves never offer it.
    public static func shouldOfferSearch(lastCentre: JourneyCoordinate?, lastRadius: Double,
                                         centre: JourneyCoordinate, radius: Double) -> Bool {
        guard let lastCentre, lastRadius > 0 else { return true }
        if lastCentre.distance(to: centre) > lastRadius * 0.6 { return true }
        let ratio = radius / lastRadius
        return ratio > 1.6 || ratio < 1 / 1.6
    }

    /// Straight-line walking time at 80 m a minute (the app's own walking pace), at least a minute.
    public static func fallbackWalkMinutes(meters: Double) -> Int {
        JourneyRules.walkMinutes(meters: max(0, meters))
    }

    /// "140 m" under a kilometre (to the nearest 10 m), else "1.2 km".
    public static func distanceText(_ meters: Double) -> String {
        meters < 1000 ? "\(max(10, Int((meters / 10).rounded()) * 10)) m" : String(format: "%.1f km", meters / 1000)
    }

    /// Tabelog's own English search page for a place name, to open in Safari or the Tabelog app.
    /// Nothing is read from Tabelog. Nil for an empty name.
    public static func tabelogURL(name: String) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?/;:,$@!'()*[]")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://tabelog.com/en/rstLst/?sw=" + encoded)
    }
}

/// The filter chips of the Food layer.
public enum FoodFilter: String, CaseIterable, Sendable, Identifiable {
    case all, ramen, sushi, izakaya, cafe, cheap, sweets

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .ramen: "Ramen"
        case .sushi: "Sushi"
        case .izakaya: "Izakaya"
        case .cafe: "Café"
        case .cheap: "Cheap eats"
        case .sweets: "Sweets"
        }
    }

    /// The words searched for; nil for All (a points-of-interest search instead).
    public var query: String? {
        switch self {
        case .all: nil
        case .ramen: "ramen"
        case .sushi: "sushi"
        case .izakaya: "izakaya"
        case .cafe: "cafe"
        case .cheap: "gyudon udon soba"
        case .sweets: "sweets dessert"
        }
    }

    /// What to call a result of this search when Apple gives no better category.
    public var cuisineLabel: String? {
        switch self {
        case .all, .cafe: nil
        case .cheap: "Cheap eats"
        default: title
        }
    }
}

/// Declutters the Food layer's pins: places that would land in the same square of the screen
/// (about a finger's width) become one cluster.
public enum FoodClustering {
    public struct Point: Sendable, Equatable {
        public var id: String
        public var lat: Double
        public var lon: Double
        public init(id: String, lat: Double, lon: Double) {
            self.id = id
            self.lat = lat
            self.lon = lon
        }
    }

    public struct Cluster: Sendable, Equatable, Identifiable {
        /// A single place's id, or the first member's id with a `+` for several.
        public var id: String
        public var memberIds: [String]
        public var lat: Double
        public var lon: Double
        /// The longest side of the box around the members, in metres.
        public var spreadMeters: Double
        public var count: Int { memberIds.count }

        public init(id: String, memberIds: [String], lat: Double, lon: Double, spreadMeters: Double) {
            self.id = id
            self.memberIds = memberIds
            self.lat = lat
            self.lon = lon
            self.spreadMeters = spreadMeters
        }
    }

    /// Groups `points` on a grid of `cell`-point squares laid over a map showing `span` degrees
    /// around `centre` in a view `width` by `height` points. Order follows the input; a cluster
    /// sits at the middle of its square, so badges never crowd each other.
    public static func group(_ points: [Point], centreLat: Double, centreLon: Double,
                             latSpan: Double, lonSpan: Double, width: Double, height: Double,
                             cell: Double = 52) -> [Cluster] {
        guard latSpan > 0, lonSpan > 0, width > 0, height > 0, cell > 0 else {
            return points.map { Cluster(id: $0.id, memberIds: [$0.id], lat: $0.lat, lon: $0.lon, spreadMeters: 0) }
        }
        struct Key: Hashable { var x: Int; var y: Int }
        var order: [Key] = []
        var cells: [Key: [Point]] = [:]
        for point in points {
            let x = (point.lon - (centreLon - lonSpan / 2)) / lonSpan * width
            let y = ((centreLat + latSpan / 2) - point.lat) / latSpan * height
            let key = Key(x: Int((x / cell).rounded(.down)), y: Int((y / cell).rounded(.down)))
            if cells[key] == nil { order.append(key) }
            cells[key, default: []].append(point)
        }
        return order.compactMap { key in
            guard let members = cells[key], let first = members.first else { return nil }
            let lats = members.map(\.lat), lons = members.map(\.lon)
            let spread = JourneyCoordinate(lat: lats.min()!, lon: lons.min()!)
                .distance(to: JourneyCoordinate(lat: lats.max()!, lon: lons.max()!))
            return Cluster(id: members.count == 1 ? first.id : first.id + "+\(members.count)",
                           memberIds: members.map(\.id),
                           lat: members.count == 1 ? first.lat : (centreLat + latSpan / 2) - (Double(key.y) + 0.5) * cell / height * latSpan,
                           lon: members.count == 1 ? first.lon : (centreLon - lonSpan / 2) + (Double(key.x) + 0.5) * cell / width * lonSpan,
                           spreadMeters: spread)
        }
    }
}
