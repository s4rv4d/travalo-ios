import Foundation
import Testing
@testable import TripCore

/// The shared map-layer pieces: clusters, regions to ask for and the stored copy.
@Suite struct MapSpotsTests {
    /// Four places around Shinjuku station (made-up ids).
    static let sample: [Amenity] = [
        Amenity(id: "node/101", lat: 35.6903, lon: 139.7000, tags: ["amenity": "toilets"]),
        Amenity(id: "node/102", lat: 35.6904, lon: 139.7001, tags: ["amenity": "toilets"]),
        Amenity(id: "way/201", lat: 35.6915, lon: 139.7022, tags: ["amenity": "toilets"]),
        Amenity(id: "node/301", lat: 35.6890, lon: 139.6990, tags: ["amenity": "toilets"]),
    ]

    @Test func compassWordsCoverTheEightPoints() {
        #expect(MapSpots.compassWord(0) == "north")
        #expect(MapSpots.compassWord(359) == "north")
        #expect(MapSpots.compassWord(-90) == "west")
        #expect(MapSpots.compassWord(100) == "east")
        #expect(MapSpots.compassWord(225) == "south-west")
    }

    // MARK: Clusters

    @Test func clustersGroupCloseSpotsAndKeepLoneOnes() throws {
        let all = Self.sample
        // A wide view: everything near Shinjuku falls into a few cells.
        let wide = GeoBox(south: 35.60, west: 139.62, north: 35.80, east: 139.82)
        let coarse = MapSpots.clusters(all, in: wide, cellsAcross: 4)
        #expect(coarse.map(\.count).reduce(0, +) == 4)
        #expect(coarse.count == 1)
        #expect(coarse[0].id.hasPrefix("cluster:"))
        // Zoomed right in: every spot is its own marker, with the spot's id.
        let close = GeoBox(south: 35.688, west: 139.698, north: 35.696, east: 139.706)
        let fine = MapSpots.clusters(all, in: close, cellsAcross: 40)
        #expect(Set(fine.map(\.id)) == ["node/101", "node/102", "way/201", "node/301"])
        // Outside the view: nothing.
        #expect(MapSpots.clusters(all, in: GeoBox(south: 34, west: 135, north: 34.1, east: 135.1)).isEmpty)
        // A cap keeps the biggest.
        #expect(MapSpots.clusters(all, in: close, cellsAcross: 40, limit: 2).count == 2)
    }

    @Test func neighboursAcrossACellEdgeAreJoined() {
        // Two spots 20 m apart on either side of a grid line (cells about 1 km wide): one marker.
        let box = GeoBox(south: 35.0, west: 135.0, north: 35.05, east: 135.077)
        let edge = 135.0 + 0.011
        let a = Amenity(id: "node/1", lat: 35.02, lon: edge - 0.0001, tags: [:])
        let b = Amenity(id: "node/2", lat: 35.02, lon: edge + 0.0001, tags: [:])
        let far = Amenity(id: "node/3", lat: 35.04, lon: 135.07, tags: [:])
        let result = MapSpots.clusters([a, b, far], in: box, cellsAcross: 7)
        #expect(result.count == 2)
        #expect(result[0].spotIds == ["node/1", "node/2"])
        #expect(result[0].id == "cluster:node/1")
        #expect(result[1].id == "node/3")
    }

    // MARK: Regions

    let shinjuku = JourneyCoordinate(lat: 35.6905, lon: 139.7003)
    let shibuya = JourneyCoordinate(lat: 35.6580, lon: 139.7016)
    let kyoto = JourneyCoordinate(lat: 34.9858, lon: 135.7588)
    let osakaNamba = JourneyCoordinate(lat: 34.6659, lon: 135.5013)
    let fujiQ = JourneyCoordinate(lat: 35.4872, lon: 138.7800)
    let london = JourneyCoordinate(lat: 51.47, lon: -0.45)

    @Test func regionsFollowTheTripsCities() {
        let regions = MapRegions.regions(around: [shinjuku, shibuya, kyoto, osakaNamba, fujiQ, london])
        // Tokyo (Shinjuku + Shibuya), Fuji-Q, Kyoto, Osaka; London is outside Japan.
        #expect(regions.count == 4)
        for point in [shinjuku, shibuya, kyoto, osakaNamba, fujiQ] {
            #expect(regions.contains { $0.contains(point) })
        }
        #expect(!regions.contains { $0.contains(london) })
        // Padded by about 3 km and rounded outwards to 0.01°.
        let tokyo = regions.first { $0.contains(shinjuku) }!
        #expect(tokyo.contains(shibuya))
        #expect(tokyo.north >= shinjuku.lat + 0.027 && tokyo.north <= shinjuku.lat + 0.04)
        #expect(abs(tokyo.north * 100 - (tokyo.north * 100).rounded()) < 1e-6)
    }

    @Test func overlappingRegionsMerge() {
        // 5.5 km apart: two groups at 5 km, but their padded boxes overlap, so one box.
        let a = JourneyCoordinate(lat: 35.0, lon: 135.0)
        let b = JourneyCoordinate(lat: 35.0, lon: 135.06)
        #expect(MapRegions.regions(around: [a, b], clusterMeters: 5_000, paddingMeters: 3_000).count == 1)
        #expect(MapRegions.regions(around: [a, b], clusterMeters: 5_000, paddingMeters: 500).count == 2)
    }

    @Test func pointsComeFromPlacesAndJourneyStops() {
        let place = Place(id: "stay", name: "Stay", lat: shinjuku.lat, lon: shinjuku.lon, zone: "Asia/Tokyo")
        let noCoordinates = Place(id: "x", name: "X", zone: "Asia/Tokyo")
        let journey = Journey(
            origin: JourneyStop(name: "Stay", lat: shinjuku.lat, lon: shinjuku.lon),
            destination: JourneyStop(name: "Fuji-Q", lat: fujiQ.lat, lon: fujiQ.lon),
            legs: [JourneyLeg(id: "j#1", kind: .walk, from: JourneyStop(name: "Kawaguchiko", lat: 35.498, lon: 138.769),
                              to: JourneyStop(name: "Fuji-Q", lat: fujiQ.lat, lon: fujiQ.lon))])
        let trip = EffectiveTrip(name: "t", packVersion: 1, title: "t", days: [], items: [:],
                                 places: ["stay": place, "x": noCoordinates], journeys: ["item": journey])
        let points = MapRegions.points(in: trip)
        #expect(points.count == 5)
        #expect(MapRegions.regions(around: points).count == 2)
    }

    // MARK: Cache

    @Test func cacheRefreshesWhenOldOrWhenANewCityAppears() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tokyo = GeoBox(south: 35.6, west: 139.6, north: 35.8, east: 139.8)
        let kyoto = GeoBox(south: 34.9, west: 135.7, north: 35.1, east: 135.8)
        let cache = AmenityCache(fetchedAt: now.addingTimeInterval(-2 * 86_400), regions: [tokyo], spots: [])
        #expect(!cache.needsRefresh(for: [tokyo], now: now))
        // A slightly smaller box inside the fetched one is covered.
        #expect(!cache.needsRefresh(for: [GeoBox(south: 35.61, west: 139.61, north: 35.79, east: 139.79)], now: now))
        #expect(cache.needsRefresh(for: [tokyo, kyoto], now: now))
        let old = AmenityCache(fetchedAt: now.addingTimeInterval(-7 * 86_400), regions: [tokyo], spots: [])
        #expect(old.needsRefresh(for: [tokyo], now: now))
    }

    @Test func ageReadsInDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 10))!
        func cache(daysAgo: Int) -> AmenityCache {
            AmenityCache(fetchedAt: calendar.date(byAdding: .day, value: -daysAgo, to: now)!, regions: [], spots: [])
        }
        #expect(cache(daysAgo: 0).ageText(now: now, calendar: calendar) == "Updated today")
        #expect(cache(daysAgo: 1).ageText(now: now, calendar: calendar) == "Updated yesterday")
        #expect(cache(daysAgo: 4).ageText(now: now, calendar: calendar) == "Updated 4 days ago")
    }

    @Test func cacheRoundTripsThroughJSON() throws {
        let cache = AmenityCache(fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                     regions: [GeoBox(south: 1, west: 2, north: 3, east: 4)], spots: Self.sample,
                                     source: "overpass-api.de")
        let data = try JSONEncoder().encode(cache)
        #expect(try JSONDecoder().decode(AmenityCache.self, from: data) == cache)
    }

    @Test func aCopyStoredBeforeTheServerFieldsStillReads() throws {
        let json = #"{"fetchedAt":800000000,"regions":[{"south":1,"west":2,"north":3,"east":4}],"spots":[],"source":"overpass-api.de"}"#
        let cache = try JSONDecoder().decode(AmenityCache.self, from: Data(json.utf8))
        #expect(cache.checkedAt == nil && cache.etag == nil && cache.regions.count == 1)
    }
}
