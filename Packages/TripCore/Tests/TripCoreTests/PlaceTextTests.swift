import Foundation
import Testing
@testable import TripCore

// Meeting points named by a station, an exit and a landmark; addresses with hyphenated towns;
// the pin check against the named station; owner pins; old headsigns. Coordinates are public
// places in Shinjuku, as Apple's search answered them on 16 Nov 2026.

private let meetingPoint = "Shinjuku station - West exit (in front of Kogakuin University, Shinjuku Campus)"
private let meetingAddress = "1-24-2 Nishi-Shinjuku, Shinjuku-ku, Tokyo"
/// "Shinjuku Station" as Apple's search places it.
private let shinjukuStation = NamedStation(name: "Shinjuku", coordinate: JourneyCoordinate(lat: 35.68993, lon: 139.70053))
/// The bus stop at the West Exit (1-24-2 Nishishinjuku).
private let westExitBusStop = JourneyCoordinate(lat: 35.69061, lon: 139.69541)
/// What the address search gave for the hyphenated address: 24-2 Shinjuku 1-chōme, near Akebonobashi.
private let wrongTown = JourneyCoordinate(lat: 35.68980, lon: 139.71415)
/// "West Exit of Shinjuku Station", a point of interest.
private let westExitPOI = JourneyCoordinate(lat: 35.68998, lon: 139.69872)
/// Kogakuin University's other campus, in Hachioji.
private let hachiojiCampus = JourneyCoordinate(lat: 35.68496, lon: 139.31920)

@Suite struct PlaceTextReadingTests {
    @Test func readsTheStation() {
        #expect(PlaceText.stationName(in: meetingPoint) == "Shinjuku")
        #expect(PlaceText.stationName(in: "Meet Fuji-Q Liner at Shinjuku Station West exit") == "Shinjuku")
        #expect(PlaceText.stationName(in: "Shin-Osaka Station, central exit") == "Shin-Osaka")
        #expect(PlaceText.stationName(in: "新宿駅西口") == "新宿")
        #expect(PlaceText.stationName(in: "Fuji-Q Highland") == nil)
        #expect(PlaceText.stationName(in: "the station") == nil)
    }

    @Test func readsTheExit() {
        #expect(PlaceText.exitName(in: meetingPoint) == "West Exit")
        #expect(PlaceText.exitName(in: "Exit A2, Omotesando") == "Exit A2")
        #expect(PlaceText.exitName(in: "新宿駅西口") == "West Exit")
        #expect(PlaceText.exitName(in: "Fuji-Q Highland") == nil)
    }

    @Test func readsTheLandmark() {
        #expect(PlaceText.landmark(in: meetingPoint) == "Kogakuin University, Shinjuku Campus")
        #expect(PlaceText.landmark(in: "In front of the Fujiyama Shop. Arrive early.") == "the Fujiyama Shop")
        #expect(PlaceText.landmark(in: "Shinjuku station - West exit") == nil)
    }

    @Test func writesHyphenatedTownsTheWayTheSearchReadsThem() {
        #expect(PlaceText.searchableAddress(meetingAddress) == "1-24-2 Nishishinjuku, Shinjuku, Tokyo")
        #expect(PlaceText.searchableAddress("3-1 Higashi-Ikebukuro, Toshima-ku, Tokyo (2F)") == "3-1 Higashiikebukuro, Toshima, Tokyo")
        #expect(PlaceText.searchableAddress("1-24-2 Nishishinjuku, Shinjuku, Tokyo") == nil)
    }

    @Test func findsTheTownOfAnAddress() {
        #expect(PlaceText.town(of: meetingAddress) == "Nishi Shinjuku")
        #expect(PlaceText.town(of: "Nishishinjuku 1-Chome 24-2, Shinjuku, Tokyo") == "Nishishinjuku")
        #expect(PlaceText.town(of: "東京都新宿区西新宿1-24-2") == "西新宿")
        #expect(PlaceText.town(of: "Shibuya, Tokyo") == nil)
    }

    @Test func anAnswerInAnotherTownDisagrees() {
        #expect(!PlaceText.townAgrees(query: meetingAddress, matched: "24-2, Shinjuku 1-Chōme, Shinjuku, Tokyo, Japan 160-0022"))
        #expect(PlaceText.townAgrees(query: meetingAddress, matched: "24-2, Nishishinjuku 1-Chōme, Shinjuku, Tokyo, Japan 160-0023"))
        // Different scripts: cannot tell, so no objection.
        #expect(PlaceText.townAgrees(query: meetingAddress, matched: "〒160-0023 東京都新宿区西新宿1丁目24-2"))
        #expect(PlaceText.townAgrees(query: "Shibuya, Tokyo", matched: "Anything"))
    }

    @Test func findsAnAddressWrittenInsideTheMeetingPoint() {
        let text = meetingPoint + ", " + meetingAddress + ". Meet up time: 06:45; Departure time: 07:00."
        #expect(PlaceText.embeddedAddress(in: text) == meetingAddress)
        #expect(PlaceText.embeddedAddress(in: meetingPoint) == nil)
        #expect(PlaceText.queries(name: text, address: nil, city: "Tokyo").first?.text == "1-24-2 Nishishinjuku, Shinjuku, Tokyo")
    }

    @Test func asksForTheAddressThenTheExitThenTheLandmark() {
        let queries = PlaceText.queries(name: meetingPoint, address: meetingAddress, city: "Tokyo / Fuji-Q Highland")
        #expect(queries.map(\.kind) == [.address, .address, .stationExit, .stationExit, .landmark, .name, .station])
        #expect(queries[0].text == "1-24-2 Nishishinjuku, Shinjuku, Tokyo")
        #expect(queries[2].text == "Shinjuku Station West Exit")
        #expect(queries[4].text == "Kogakuin University, Shinjuku Campus Tokyo")
        #expect(queries.last?.text == "Shinjuku Station")
    }
}

@Suite struct PlacePickTests {
    private func candidate(_ kind: PlaceQuery.Kind, _ text: String, name: String, address: String? = nil,
                           _ c: JourneyCoordinate) -> PlacePick.Candidate {
        .init(query: PlaceQuery(text: text, kind: kind), name: name, formattedAddress: address, coordinate: c)
    }

    @Test func theHyphenatedAddressAnswerIsRejectedAndTheRightOneTaken() {
        let raw = candidate(.address, meetingAddress, name: "24-2, Shinjuku 1-Chōme",
                            address: "24-2, Shinjuku 1-Chōme, Shinjuku, Tokyo, Japan 160-0022", wrongTown)
        let fixed = candidate(.address, "1-24-2 Nishishinjuku, Shinjuku, Tokyo", name: "24-2, Nishishinjuku 1-Chōme",
                              address: "24-2, Nishishinjuku 1-Chōme, Shinjuku, Tokyo, Japan 160-0023", westExitBusStop)
        #expect(PlacePick.rejection(raw, station: shinjukuStation, expectedAreas: ["Tokyo"]) == "another town")
        #expect(PlacePick.rejection(fixed, station: shinjukuStation, expectedAreas: ["Tokyo"]) == nil)
        #expect(PlacePick.choose([raw, fixed], station: shinjukuStation, expectedAreas: ["Tokyo"]) == fixed)
    }

    @Test func withoutTheTownCheckTheStationRuleStillCatchesIt() {
        // The answer says the right town but is far from the named station.
        let far = candidate(.name, meetingPoint, name: "Somewhere", wrongTown)
        #expect(PlacePick.rejection(far, station: shinjukuStation, expectedAreas: []) == "far from the station")
    }

    @Test func anotherCampusIsRejectedAndTheExitTaken() {
        let campus = candidate(.landmark, "Kogakuin University, Shinjuku Campus Tokyo",
                               name: "Kogakuin University Tokyo Big West Innovation Campus", hachiojiCampus)
        let exit = candidate(.stationExit, "Shinjuku Station West Exit", name: "West Exit of Shinjuku Station", westExitPOI)
        #expect(PlacePick.rejection(campus, station: nil, expectedAreas: ["Tokyo"]) == "far from the area")
        #expect(PlacePick.rejection(campus, station: nil, expectedAreas: []) == "another branch")
        #expect(PlacePick.choose([campus, exit], station: shinjukuStation, expectedAreas: ["Tokyo"]) == exit)
    }

    @Test func theExitBeatsAShopNamedAfterIt() {
        let names = ["BOOKOFF Shinjuku Station West Exit Store", "West Exit of Shinjuku Station",
                     "JOYSOUND Shinjuku West Exit-Shop"]
        let best = names.enumerated().max { a, b in
            let sa = PlacePick.exitScore(name: a.element, station: "Shinjuku", exit: "West Exit")
            let sb = PlacePick.exitScore(name: b.element, station: "Shinjuku", exit: "West Exit")
            return sa != sb ? sa < sb : a.offset > b.offset
        }
        #expect(best?.element == "West Exit of Shinjuku Station")
        #expect(PlacePick.exitScore(name: "Exit A2", station: "Omotesando", exit: "Exit A2") == 1)
    }

    @Test func theStationItselfIsNeverTooFarFromItself() {
        let station = candidate(.station, "Shinjuku Station", name: "Shinjuku Station", shinjukuStation.coordinate)
        #expect(PlacePick.choose([station], station: shinjukuStation, expectedAreas: ["Tokyo"]) == station)
    }
}

@Suite struct PinCheckTests {
    private func place(_ c: JourneyCoordinate, ownerSet: Bool = false) -> RoutePlaceCheck {
        RoutePlaceCheck(label: "destination", name: meetingPoint, coordinate: c, query: meetingPoint,
                        matchedName: nil, expectedAreas: ["Shinjuku, Tokyo"], station: shinjukuStation, isOwnerSet: ownerSet)
    }

    @Test func aPinFarFromTheNamedStationIsFlagged() {
        let findings = RouteCheck.pinFindings(place(wrongTown))
        // The ward check alone does not catch it: Shinjuku ward is big.
        #expect(findings.map(\.code) == [RouteFindingCode.placeFarFromStation])
        #expect(findings[0].isWarning)
        #expect(findings[0].message.hasPrefix("Check this pin."))
        #expect(findings[0].message.contains("1.2 km from the station"))
        #expect(!RouteCheck.pinLooksRight(place(wrongTown)))
    }

    @Test func thePinAtTheExitIsFine() {
        #expect(RouteCheck.pinFindings(place(westExitBusStop)).isEmpty)
        #expect(RouteCheck.pinFindings(place(westExitPOI)).isEmpty)
    }

    @Test func anOwnerPinIsNeverFlagged() {
        #expect(RouteCheck.pinFindings(place(wrongTown, ownerSet: true)).isEmpty)
    }

    @Test func aSmallStationGetsTheSmallerLimit() {
        let chofu = NamedStation(name: "Chofu", coordinate: JourneyCoordinate(lat: 35.6522, lon: 139.5440))
        // About 700 m north.
        let pin = JourneyCoordinate(lat: 35.6585, lon: 139.5440)
        let check = RoutePlaceCheck(label: "destination", name: "Chofu Station east exit", coordinate: pin, station: chofu)
        #expect(RouteCheck.pinFindings(check).map(\.code) == [RouteFindingCode.placeFarFromStation])
        #expect(RouteCheck.stationLimit(for: "Chofu") == 600)
        #expect(RouteCheck.stationLimit(for: "Shinjuku") == 800)
    }

    @Test func theWholeRouteCheckCarriesTheFinding() {
        let input = RouteCheckInput(
            origin: JourneyStop(name: "Stay", lat: 35.652, lon: 139.544),
            destination: JourneyStop(name: "Meeting point", lat: wrongTown.lat, lon: wrongTown.lon),
            legs: [], places: [place(wrongTown)])
        #expect(RouteCheck.check(input).findings.map(\.code) == [RouteFindingCode.placeFarFromStation])
    }
}

@Suite struct OwnerPinTests {
    let pack = makePack(days: [Day(id: "d1", date: date("2027-05-01"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["a"])],
                        items: [fixed("a", "2027-05-01T06:45", place: "A")])

    @Test func anOwnerPinWinsOverTheLookedUpOne() throws {
        var edits = Edits()
        try edits.setPlacePin(PlacePin(lat: 35.6906, lon: 139.6954, label: "West Exit"), forPlace: "A", base: pack)
        let trip = apply(edits, to: pack)
        #expect(trip.places["A"]?.lat == 35.6906)
        #expect(trip.places["A"]?.lon == 139.6954)
        #expect(trip.places["A"]?.isOwnerSet == true)
        #expect(trip.places["B"]?.isOwnerSet == false)
        // Cleared: the pack's coordinates again.
        try edits.setPlacePin(nil, forPlace: "A", base: pack)
        #expect(apply(edits, to: pack).places["A"]?.lat == 35.0)
        #expect(throws: EditError.placeNotFound("nope")) { try edits.setPlacePin(PlacePin(lat: 1, lon: 1), forPlace: "nope", base: pack) }
    }

    @Test func pinsSurviveEncodingAndAreOptional() throws {
        var edits = Edits()
        try edits.setPlacePin(PlacePin(lat: 35.69, lon: 139.69), forPlace: "A", base: pack)
        let data = try JSONEncoder().encode(edits)
        #expect(String(decoding: data, as: UTF8.self).contains("placePins"))
        #expect(try JSONDecoder().decode(Edits.self, from: data) == edits)
        let empty = try JSONEncoder().encode(Edits())
        #expect(!String(decoding: empty, as: UTF8.self).contains("placePins"))
        // A place written by the owner reads back as owner-set; older places read as not.
        var place = Place(id: "x", name: "X", lat: 1, lon: 2, zone: "Asia/Tokyo", isOwnerSet: true)
        #expect(try JSONDecoder().decode(Place.self, from: JSONEncoder().encode(place)).isOwnerSet)
        place.isOwnerSet = false
        #expect(!String(decoding: try JSONEncoder().encode(place), as: UTF8.self).contains("ownerSet"))
    }

    @Test func syncKeepsAPinMadeOnEitherPhone() throws {
        var local = Edits()
        try local.setPlacePin(PlacePin(lat: 35.69, lon: 139.69), forPlace: "A", base: pack)
        var remote = Edits()
        try remote.setPlacePin(PlacePin(lat: 35.1, lon: 135.1), forPlace: "B", base: pack)
        let merged = try OverlayMerge.merge(base: Edits(), local: local, remote: remote)
        #expect(merged.placePins.keys.sorted() == ["A", "B"])
    }

    @Test func journeysTouchingAPlaceAreFound() {
        var edits = Edits()
        edits.journeys["a"] = Journey(origin: JourneyStop(name: "Stay", placeId: "B"),
                                      destination: JourneyStop(name: "A", placeId: "A"), legs: [])
        let trip = apply(edits, to: pack)
        #expect(trip.journeyItemIds(touching: "A") == ["a"])
        #expect(trip.journeyItemIds(touching: "B") == ["a"])
        #expect(trip.journeyItemIds(touching: "N").isEmpty)
    }
}

@Suite struct StoredHeadsignTests {
    @Test func oldHeadsignsReadTheNewWay() {
        let pack = makePack(days: [Day(id: "d1", date: date("2027-05-01"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["a"])],
                            items: [fixed("a", "2027-05-01T06:45", place: "A")])
        var edits = Edits()
        let router = JourneyLeg(id: "a#1", kind: .ride, source: .router, line: "KO", direction: "(Local) Motoyawata")
        let owner = JourneyLeg(id: "a#2", kind: .ride, source: .owner, direction: "(my note) somewhere")
        let tidy = JourneyLeg(id: "a#3", kind: .ride, source: .router, direction: "Shinjuku [Local]")
        edits.journeys["a"] = Journey(origin: JourneyStop(name: "S"), destination: JourneyStop(name: "A", placeId: "A"),
                                      legs: [router, owner, tidy], otherRoutes: [[router]])
        let journey = apply(edits, to: pack).journeys["a"]
        #expect(journey?.legs.map(\.direction) == ["Motoyawata [Local]", "(my note) somewhere", "Shinjuku [Local]"])
        #expect(journey?.otherRoutes.first?.first?.direction == "Motoyawata [Local]")
        // The overlay itself is unchanged.
        #expect(edits.journeys["a"]?.legs.first?.direction == "(Local) Motoyawata")
    }
}
