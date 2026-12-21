import Foundation
import Testing
@testable import TripCore

/// A hand-written Overpass answer in the shape `out center tags;` returns (made-up ids and
/// positions around Shibuya station).
let overpassAmenityFixture = """
{
  "version": 0.6,
  "osm3s": { "timestamp_osm_base": "2026-11-15T09:00:00Z" },
  "elements": [
    { "type": "node", "id": 1, "lat": 35.6590, "lon": 139.7010,
      "tags": { "amenity": "toilets", "name": "ハチ公前トイレ", "name:en": "Hachiko Toilets", "fee": "no",
                "wheelchair": "yes", "opening_hours": "24/7", "unisex": "yes", "changing_table": "yes",
                "toilets:disposal": "flush", "operator": "Shibuya City", "level": "0" } },
    { "type": "way", "id": 2, "center": { "lat": 35.6600, "lon": 139.7020 },
      "tags": { "amenity": "toilets", "name": "公衆トイレ", "fee": "yes", "charge": "100 JPY",
                "wheelchair": "limited", "opening_hours": "Mo-Su 06:00-22:00", "indoor": "yes", "level": "-1" } },
    { "type": "node", "id": 3, "lat": 35.6595, "lon": 139.7005, "tags": { "amenity": "waste_basket" } },
    { "type": "node", "id": 4, "lat": 35.6597, "lon": 139.7007,
      "tags": { "amenity": "recycling", "recycling_type": "container", "recycling:cans": "yes" } },
    { "type": "node", "id": 5, "lat": 35.6610, "lon": 139.7030,
      "tags": { "amenity": "recycling", "recycling_type": "centre" } },
    { "type": "node", "id": 6, "lat": 35.6611, "lon": 139.7031,
      "tags": { "amenity": "toilets", "access": "private" } },
    { "type": "node", "id": 7, "lat": 35.6612, "lon": 139.7032,
      "tags": { "amenity": "toilets", "access": "customers", "name": "toilet" } },
    { "type": "node", "id": 1, "lat": 35.6590, "lon": 139.7010, "tags": { "amenity": "toilets" } },
    { "type": "node", "id": 8, "lat": 35.6613, "lon": 139.7033, "tags": { "amenity": "bench" } },
    { "type": "way", "id": 9, "tags": { "amenity": "toilets" } },
    { "type": "node", "id": 10, "lat": 35.70, "lon": 139.71 }
  ]
}
"""

@Suite struct AmenitiesTests {
    func amenities() throws -> [Amenity] {
        try OverpassAmenities.read(Data(overpassAmenityFixture.utf8)).amenities
    }

    func amenity(_ id: String) throws -> Amenity {
        try #require(try amenities().first { $0.id == id })
    }

    // MARK: Reading and filtering

    @Test func readsAndFiltersAnAnswer() throws {
        let result = try OverpassAmenities.read(Data(overpassAmenityFixture.utf8))
        // Dropped: the recycling centre, the private toilet, the bench, the duplicate, the way
        // without a centre and the untagged node. Kept: customers-only toilets.
        #expect(result.amenities.map(\.id) == ["node/1", "way/2", "node/3", "node/4", "node/7"])
        #expect(result.dataTimestamp == "2026-11-15T09:00:00Z")
        #expect(try amenity("way/2").lat == 35.6600)
    }

    @Test func rejectsSomethingElse() {
        #expect(throws: OverpassAmenities.ReadError.notOverpassJSON) {
            try OverpassAmenities.read(Data("<html>504 Gateway Timeout</html>".utf8))
        }
    }

    @Test func wantedRules() {
        #expect(Amenity.isWanted(["amenity": "toilets"]))
        #expect(Amenity.isWanted(["amenity": "waste_basket"]))
        #expect(Amenity.isWanted(["amenity": "recycling"]))
        #expect(!Amenity.isWanted(["amenity": "recycling", "recycling_type": "centre"]))
        #expect(!Amenity.isWanted(["amenity": "toilets", "access": "no"]))
        #expect(!Amenity.isWanted(["amenity": "toilets", "access": "private"]))
        #expect(Amenity.isWanted(["amenity": "toilets", "access": "customers"]))
        #expect(!Amenity.isWanted(["amenity": "cafe"]))
        #expect(!Amenity.isWanted([:]))
    }

    @Test func filtersByKind() throws {
        let all = try amenities()
        #expect(Amenities.filter(all, kinds: [.toilet]).map(\.id) == ["node/1", "way/2", "node/7"])
        #expect(Amenities.filter(all, kinds: [.bin]).map(\.id) == ["node/3", "node/4"])
        #expect(Amenities.filter(all, kinds: [.toilet, .bin]).count == 5)
        #expect(Amenities.filter(all, kinds: [.konbini]).isEmpty)
        #expect(Amenities.filter(all, kinds: []).isEmpty)
    }

    // MARK: Tags

    @Test func interpretsAFreeAccessibleToilet() throws {
        let t = try amenity("node/1")
        #expect(t.kind == .toilet)
        #expect(t.title == "Hachiko Toilets")
        #expect(t.localName == "ハチ公前トイレ")
        #expect(t.feeText == "Free")
        #expect(t.fee == false)
        #expect(t.wheelchair == .yes)
        #expect(t.wheelchairText == "Wheelchair accessible")
        #expect(t.hoursText == "Open 24 hours")
        #expect(t.genderText == "Unisex")
        #expect(t.hasChangingTable)
        #expect(t.disposalText == "Flush toilet")
        #expect(t.operatorName == "Shibuya City")
        #expect(t.levelText == "Ground level")
        #expect(t.summary == "Free · Wheelchair accessible · Open 24 hours")
    }

    @Test func interpretsAPaidToiletInABasement() throws {
        let t = try amenity("way/2")
        #expect(t.feeText == "Fee: 100 JPY")
        #expect(t.fee == true)
        #expect(t.wheelchair == .limited)
        #expect(t.wheelchairText == "Partly wheelchair accessible")
        #expect(t.isIndoor)
        #expect(t.levelText == "Basement 1")
        // 公衆トイレ only says "public toilet": not a name.
        #expect(t.name == nil)
        #expect(t.title == "Public toilet")
        #expect(t.localName == nil)
    }

    @Test func unmappedDetailsReadAsNotMapped() throws {
        let t = Amenity(id: "node/99", lat: 0, lon: 0, tags: ["amenity": "toilets"])
        #expect(t.fee == nil && t.feeText == nil && t.wheelchair == nil && t.summary == nil)
        let facts = Dictionary(uniqueKeysWithValues: t.facts.map { ($0.label, $0.value) })
        #expect(facts["Fee"] == "Not mapped")
        #expect(facts["Accessible"] == "Not mapped")
        #expect(facts["Hours"] == "Not mapped")
    }

    @Test func customersOnlyToiletIsFlagged() throws {
        let t = try amenity("node/7")
        #expect(t.accessText == "Customers only")
        #expect(t.title == "Public toilet")  // `toilet` is no name
        #expect(t.summary == "Customers only")
    }

    @Test func binsAreNamedByType() throws {
        let basket = try amenity("node/3")
        #expect(basket.kind == .bin)
        #expect(basket.title == "Rubbish bin")
        #expect(!basket.isRecycling)
        let recycling = try amenity("node/4")
        #expect(recycling.kind == .bin)
        #expect(recycling.title == "Recycling bin")
        #expect(recycling.isRecycling)
        #expect(recycling.facts.first?.value == "Recycling bin")
        #expect(basket.facts.isEmpty)
    }

    @Test func kindMetadata() {
        #expect(AmenityKind.toilet.symbol == "toilet")
        #expect(AmenityKind.bin.symbol == "trash")
        #expect(AmenityKind.allCases.map(\.chipTitle) == ["Toilets", "Bins", "Konbini"])
    }

    // MARK: Query

    @Test func buildsTheQueryForEveryRegion() {
        let a = GeoBox(south: 35.52, west: 139.56, north: 35.83, east: 139.93)
        let b = GeoBox(south: 34.88, west: 135.65, north: 35.10, east: 135.85)
        let query = AmenityRegions.overpassQuery([a, b])
        #expect(query.hasPrefix("[out:json][timeout:180];\n("))
        #expect(query.hasSuffix(");\nout center tags;"))
        #expect(query.contains("nwr[\"amenity\"=\"toilets\"](35.52000,139.56000,35.83000,139.93000);"))
        #expect(query.contains("node[\"amenity\"=\"waste_basket\"](34.88000,135.65000,35.10000,135.85000);"))
        #expect(query.contains("node[\"amenity\"=\"recycling\"][\"recycling_type\"!=\"centre\"](35.52000,139.56000,35.83000,139.93000);"))
        #expect(query.components(separatedBy: "waste_basket").count - 1 == 2)
        #expect(AmenityRegions.overpassQuery([a], timeoutSeconds: 90).hasPrefix("[out:json][timeout:90];"))
    }

    // MARK: Nearest

    @Test func nearestToiletsComeNearestFirstWithWalkTimes() throws {
        let toilets = Amenities.filter(try amenities(), kinds: [.toilet])
        let here = JourneyCoordinate(lat: 35.6590, lon: 139.7012)
        let near = Amenities.nearest(toilets, to: here, limit: 2)
        #expect(near.map(\.spot.id) == ["node/1", "way/2"])
        #expect(near[0].meters < near[1].meters)
        #expect(near[0].meters < 50)
        #expect(near[0].walkMinutes >= 1)
        #expect(near[1].direction == "north-east" || near[1].direction == "north")
        #expect(Amenities.nearest(toilets, to: here, limit: 0).isEmpty)
        #expect(Amenities.nearest(toilets, to: here, limit: 5, maxMeters: 50).map(\.spot.id) == ["node/1"])
    }

    @Test func nearestBreaksTiesById() {
        let spots = [Amenity(id: "node/2", lat: 1, lon: 1, tags: ["amenity": "toilets"]),
                     Amenity(id: "node/1", lat: 1, lon: 1, tags: ["amenity": "toilets"])]
        let near = Amenities.nearest(spots, to: JourneyCoordinate(lat: 1.001, lon: 1), limit: 5)
        #expect(near.map(\.spot.id) == ["node/1", "node/2"])
    }

    // MARK: Clusters (shared MapSpots code)

    @Test func closeAmenitiesClusterAndFarOnesStayApart() throws {
        let all = try amenities()
        let view = GeoBox(south: 35.655, west: 139.695, north: 35.665, east: 139.705).padded(meters: 0)
        let wide = GeoBox(south: 35.60, west: 139.65, north: 35.72, east: 139.78)
        let tight = MapSpots.clusters(all, in: wide, cellsAcross: 2)
        #expect(tight.reduce(0) { $0 + $1.count } == all.count)
        #expect(tight.contains { $0.count > 1 })
        let zoomed = MapSpots.clusters(all, in: view, cellsAcross: 7)
        #expect(zoomed.allSatisfy { $0.count >= 1 })
        #expect(zoomed.reduce(0) { $0 + $1.count } == all.filter { view.contains($0.coordinate) }.count)
    }

    // MARK: The server's copy and the stored copy

    @Test func readsTheServerCopyAndFiltersPrivateOnes() throws {
        let json = """
        {"attribution": {"text": "x", "license": "ODbL-1.0", "url": "https://www.openstreetmap.org/copyright"},
         "regions": [{"id": "tokyo", "name": "Tokyo", "bbox": [35.52, 139.56, 35.83, 139.93], "fetchedAt": "2026-11-16T10:00:00.000Z", "count": 3},
                     {"id": "kyoto", "name": "Kyoto", "bbox": [34.88, 135.65, 35.1, 135.85], "fetchedAt": null, "count": 0}],
         "spots": [{"id": "node/1", "lat": 35.6, "lon": 139.7, "region": "tokyo", "tags": {"amenity": "toilets", "fee": "no"}},
                   {"id": "node/2", "lat": 35.6, "lon": 139.7, "region": "tokyo", "tags": {"amenity": "toilets", "access": "private"}},
                   {"id": "node/3", "lat": 35.6, "lon": 139.7, "region": "tokyo", "tags": {"amenity": "waste_basket"}},
                   {"id": "node/3", "lat": 35.6, "lon": 139.7, "region": "tokyo", "tags": {"amenity": "waste_basket"}},
                   {"id": "node/4", "lat": 35.6, "lon": 139.7, "region": "tokyo"}]}
        """
        let cache = try AmenityServerCopy.read(Data(json.utf8), source: "travalo-server", etag: "\"abc\"")
        #expect(cache.spots.map(\.id) == ["node/1", "node/3"])
        #expect(cache.regions.count == 1)  // the unfetched city is not a covered region
        #expect(cache.etag == "\"abc\"" && cache.source == "travalo-server")
        #expect(throws: AmenityServerCopy.ReadError.notServerJSON) { try AmenityServerCopy.read(Data("nope".utf8), source: "x") }
        let none = #"{"regions": [{"id": "tokyo", "bbox": [1,2,3,4], "fetchedAt": null}], "spots": []}"#
        #expect(throws: AmenityServerCopy.ReadError.empty) { try AmenityServerCopy.read(Data(none.utf8), source: "x") }
    }

    @Test func aNewCopyReplacesItsCitiesAndKeepsOlderOnesElsewhere() {
        let tokyo = GeoBox(south: 35.52, west: 139.56, north: 35.83, east: 139.93)
        let narita = GeoBox(south: 35.7, west: 140.3, north: 35.8, east: 140.4)
        let old = AmenityCache(
            fetchedAt: Date(timeIntervalSince1970: 0), regions: [tokyo, narita],
            spots: [Amenity(id: "node/1", lat: 35.6, lon: 139.7, tags: ["amenity": "toilets"]),
                    Amenity(id: "node/9", lat: 35.75, lon: 140.35, tags: ["amenity": "toilets"])])
        let fresh = AmenityCache(
            fetchedAt: Date(timeIntervalSince1970: 100), regions: [tokyo],
            spots: [Amenity(id: "node/2", lat: 35.6, lon: 139.7, tags: ["amenity": "toilets"])])
        let merged = fresh.merged(over: old)
        #expect(Set(merged.spots.map(\.id)) == ["node/2", "node/9"])
        #expect(merged.regions.count == 2)
        #expect(merged.needsRefresh(for: [tokyo], now: Date(timeIntervalSince1970: 200)) == false)
        #expect(merged.needsRefresh(for: [tokyo], now: Date(timeIntervalSince1970: 100 + 8 * 86_400)))
    }

    // MARK: Konbini

    @Test func recognisesTheThreeChainsInEitherLanguage() {
        #expect(Konbini.chain(forName: "7-Eleven") == .sevenEleven)
        #expect(Konbini.chain(forName: "7-ELEVEN Shibuya Station") == .sevenEleven)
        #expect(Konbini.chain(forName: "セブン-イレブン 渋谷駅前店") == .sevenEleven)
        #expect(Konbini.chain(forName: "セブンイレブン") == .sevenEleven)
        #expect(Konbini.chain(forName: "Seven Eleven") == .sevenEleven)
        #expect(Konbini.chain(forName: "FamilyMart") == .familyMart)
        #expect(Konbini.chain(forName: "Family Mart Dogenzaka") == .familyMart)
        #expect(Konbini.chain(forName: "ファミリーマート 道玄坂店") == .familyMart)
        #expect(Konbini.chain(forName: "ファミマ") == .familyMart)
        #expect(Konbini.chain(forName: "Lawson") == .lawson)
        #expect(Konbini.chain(forName: "ローソン 渋谷") == .lawson)
        #expect(Konbini.chain(forName: "ローソンストア100") == .lawson)
    }

    @Test func ignoresOtherShops() {
        #expect(Konbini.chain(forName: "Ministop") == nil)
        #expect(Konbini.chain(forName: "ミニストップ") == nil)
        #expect(Konbini.chain(forName: "Seven Bank ATM") == nil)
        #expect(Konbini.chain(forName: "Ramen Ichiran") == nil)
        #expect(Konbini.chain(forName: "") == nil)
    }

    @Test func searchesBothLanguages() {
        #expect(Konbini.searchTerms == ["7-Eleven", "セブン-イレブン", "FamilyMart", "ファミリーマート", "Lawson", "ローソン"])
        #expect(Konbini.Chain.allCases.map(\.displayName) == ["7-Eleven", "FamilyMart", "Lawson"])
        // Every search term maps back to its own chain.
        for chain in Konbini.Chain.allCases {
            for term in chain.searchTerms { #expect(Konbini.chain(forName: term) == chain) }
        }
    }
}
