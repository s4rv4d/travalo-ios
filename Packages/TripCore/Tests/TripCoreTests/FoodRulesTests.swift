import Foundation
import Testing
@testable import TripCore

@Suite struct FoodRulesTests {
    @Test func radiusFollowsZoomAndIsCapped() {
        #expect(FoodRules.radius(latitudeSpan: 0.002) == 800)
        #expect(FoodRules.radius(latitudeSpan: 0.02) == 1_113.2)
        #expect(FoodRules.radius(latitudeSpan: 0.5) == 1_500)
        #expect(FoodRules.radius(latitudeSpan: 0) == 800)
        #expect(FoodRules.radius(latitudeSpan: .nan) == 800)
    }

    @Test func searchThisAreaNeedsARealMove() {
        let here = JourneyCoordinate(lat: 35.6595, lon: 139.7005)
        let tiny = JourneyCoordinate(lat: 35.6600, lon: 139.7005)   // about 55 m
        let far = JourneyCoordinate(lat: 35.6700, lon: 139.7005)    // about 1.2 km
        #expect(!FoodRules.shouldOfferSearch(lastCentre: here, lastRadius: 1000, centre: tiny, radius: 1000))
        #expect(FoodRules.shouldOfferSearch(lastCentre: here, lastRadius: 1000, centre: far, radius: 1000))
        #expect(FoodRules.shouldOfferSearch(lastCentre: here, lastRadius: 800, centre: here, radius: 1500))
        #expect(!FoodRules.shouldOfferSearch(lastCentre: here, lastRadius: 1000, centre: here, radius: 1300))
        #expect(FoodRules.shouldOfferSearch(lastCentre: nil, lastRadius: 0, centre: here, radius: 800))
    }

    @Test func walkFallbackIsEightyMetresAMinute() {
        #expect(FoodRules.fallbackWalkMinutes(meters: 0) == 1)
        #expect(FoodRules.fallbackWalkMinutes(meters: 400) == 5)
        #expect(FoodRules.fallbackWalkMinutes(meters: 401) == 6)
        #expect(FoodRules.distanceText(143) == "140 m")
        #expect(FoodRules.distanceText(1234) == "1.2 km")
    }

    @Test func tabelogLinkEncodesNames() {
        #expect(FoodRules.tabelogURL(name: "Ichiran")?.absoluteString == "https://tabelog.com/en/rstLst/?sw=Ichiran")
        #expect(FoodRules.tabelogURL(name: "Afuri Harajuku")?.absoluteString == "https://tabelog.com/en/rstLst/?sw=Afuri%20Harajuku")
        #expect(FoodRules.tabelogURL(name: "一蘭 渋谷店")?.absoluteString
                == "https://tabelog.com/en/rstLst/?sw=%E4%B8%80%E8%98%AD%20%E6%B8%8B%E8%B0%B7%E5%BA%97")
        #expect(FoodRules.tabelogURL(name: "Tom & Jerry's #1")?.absoluteString
                == "https://tabelog.com/en/rstLst/?sw=Tom%20%26%20Jerry%27s%20%231")
        #expect(FoodRules.tabelogURL(name: "   ") == nil)
    }

    @Test func chipsHaveQueriesExceptAll() {
        #expect(FoodFilter.all.query == nil)
        #expect(FoodFilter.allCases.dropFirst().allSatisfy { $0.query != nil })
    }

    @Test func closePlacesShareACluster() {
        // A 390 x 700 pt view over about 2 km: 52 pt is roughly 120 m across.
        func group(_ points: [FoodClustering.Point]) -> [FoodClustering.Cluster] {
            FoodClustering.group(points, centreLat: 35.66, centreLon: 139.70, latSpan: 0.018, lonSpan: 0.0225,
                                 width: 390, height: 700)
        }
        let a = FoodClustering.Point(id: "a", lat: 35.6600, lon: 139.7000)
        let b = FoodClustering.Point(id: "b", lat: 35.6601, lon: 139.7001)   // about 14 m away
        let c = FoodClustering.Point(id: "c", lat: 35.6650, lon: 139.7050)   // far
        let clusters = group([a, b, c])
        #expect(clusters.count == 2)
        #expect(clusters[0].memberIds == ["a", "b"])
        #expect(clusters[0].count == 2 && clusters[0].spreadMeters < 30)
        #expect(clusters[1].id == "c" && clusters[1].count == 1)
        #expect(group([a, c]).count == 2)
        // Zoomed in far enough, the same two places separate.
        let zoomed = FoodClustering.group([a, b], centreLat: 35.6600, centreLon: 139.7000, latSpan: 0.0004,
                                          lonSpan: 0.0005, width: 390, height: 700)
        #expect(zoomed.count == 2)
        #expect(group([]).isEmpty)
    }
}
