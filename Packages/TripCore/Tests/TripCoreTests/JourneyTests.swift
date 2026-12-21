import Foundation
import Testing
@testable import TripCore

/// Journeys: made-up places on one meridian (see `testPlaces`), made-up stations.
@Suite struct JourneyTests {
    let origin = JourneyStop(name: "Origin", lat: 35.0, lon: 135.0, placeId: "A")
    let near = JourneyStop(name: "Near", lat: 35.00719, lon: 135.0, placeId: "B")
    let far = JourneyStop(name: "Far", lat: 35.2, lon: 135.0, placeId: "FAR")
    let stationA = JourneyStop(name: "Alpha Station", lat: 35.002, lon: 135.0, isStation: true)
    let stationB = JourneyStop(name: "Beta Station", lat: 35.198, lon: 135.0, isStation: true)

    let day = Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo",
                  itemIds: ["go-1", "go-2", "note"])
    var pack: Pack {
        makePack(days: [day], items: [
            fixed("go-1", "2027-05-01T10:00", "2027-05-01T11:00", place: "A"),
            flexible("go-2", 60, place: "B"),
            flexible("note", 0, kind: .note),
        ])
    }

    func threeLegs(_ itemId: String = "go-1") -> Journey {
        JourneyRules.defaultJourney(itemId: itemId, origin: origin, destination: far,
                                    departureStation: stationA, arrivalStation: stationB)
    }

    func editsWithJourneys() throws -> Edits {
        var edits = Edits()
        try edits.setJourney(threeLegs("go-1"), forItem: "go-1", base: pack)
        try edits.setJourney(threeLegs("go-2"), forItem: "go-2", base: pack)
        return edits
    }

    func activeIds(_ edits: Edits) -> [String] {
        edits.journeys.values.flatMap(\.legs).filter(\.isActive).map(\.id)
    }

    // MARK: Generation

    @Test func defaultJourneyWalksOnlyWhenClose() {
        let journey = JourneyRules.defaultJourney(itemId: "x", origin: origin, destination: near,
                                                  departureStation: stationA, arrivalStation: stationB)
        #expect(journey.legs.count == 1)
        #expect(journey.legs[0].kind == .walk)
        #expect(journey.legs[0].from == origin && journey.legs[0].to == near)
        #expect(journey.legs[0].title == "Walk to Near")
        #expect(journey.legs[0].source == .mapkit)
        #expect(journey.legs[0].status == .upcoming)
    }

    @Test func defaultJourneyIsWalkRideWalkWhenFar() {
        let journey = threeLegs()
        #expect(journey.legs.map(\.kind) == [.walk, .ride, .walk])
        #expect(journey.legs.map(\.id) == ["go-1#1", "go-1#2", "go-1#3"])
        #expect(journey.legs[0].to == stationA && journey.legs[1].from == stationA)
        #expect(journey.legs[1].to == stationB && journey.legs[2].from == stationB)
        #expect(journey.legs[2].to == far)
        #expect(journey.legs.map(\.title) == ["Walk to Alpha Station", "Ride to Beta Station", "Walk to Far"])
        #expect(journey.legs.allSatisfy { $0.source == .mapkit })
    }

    @Test func defaultJourneyWithoutStationsOrWithOneStationIsAWalk() {
        let none = JourneyRules.defaultJourney(itemId: "x", origin: origin, destination: far,
                                               departureStation: nil, arrivalStation: stationB)
        #expect(none.legs.map(\.kind) == [.walk])
        let same = JourneyRules.defaultJourney(itemId: "x", origin: origin, destination: far,
                                               departureStation: stationA, arrivalStation: stationA)
        #expect(same.legs.map(\.kind) == [.walk])
    }

    @Test func walkMinutesAt80MetresPerMinute() {
        #expect(JourneyRules.walkMinutes(meters: 800) == 10)
        #expect(JourneyRules.walkMinutes(meters: 10) == 1)
        #expect(JourneyRules.walkMinutes(meters: 801) == 11)
    }

    // MARK: Stations

    @Test func stationsRankByWalkingDistance() {
        let place = origin
        let ranked = JourneyRules.rankStations([
            .init(stop: JourneyStop(name: "Far Station", lat: 35.01, lon: 135.0), walkMeters: 1300),
            .init(stop: JourneyStop(name: "Close Station", lat: 35.003, lon: 135.0), walkMeters: 400),
            .init(stop: JourneyStop(name: "Unrouted Station", lat: 35.005, lon: 135.0)),
        ], near: place)
        #expect(ranked.map(\.stop.name) == ["Close Station", "Unrouted Station", "Far Station"])
    }

    @Test func stationsNamedStationBeatBusStops() {
        let ranked = JourneyRules.rankStations([
            .init(stop: JourneyStop(name: "Bus Stop 3", lat: 35.0001, lon: 135.0), walkMeters: 20),
            .init(stop: JourneyStop(name: "Sample駅", lat: 35.003, lon: 135.0), walkMeters: 400),
        ], near: origin)
        #expect(ranked.first?.stop.name == "Sample駅")

        let busLast = JourneyRules.rankStations([
            .init(stop: JourneyStop(name: "Sample Eki Higashiguchi Stop", lat: 35.0001, lon: 135.0), walkMeters: 30),
            .init(stop: JourneyStop(name: "Sample Line Gate", lat: 35.002, lon: 135.0), walkMeters: 300),
            .init(stop: JourneyStop(name: "Sample Station Taxi", lat: 35.0002, lon: 135.0), walkMeters: 40),
            .init(stop: JourneyStop(name: "Sample Station", lat: 35.003, lon: 135.0), walkMeters: 500),
        ], near: origin)
        #expect(busLast.map(\.stop.name) == [
            "Sample Station", "Sample Line Gate", "Sample Eki Higashiguchi Stop", "Sample Station Taxi",
        ])
    }

    @Test func airportStationsArePreferred() {
        let parts = JourneyRules.airportNameParts(airportName: "Sample International Airport", terminal: "1")
        #expect(parts == ["sample", "airport", "terminal 1"])
        #expect(JourneyRules.airportNameParts(airportName: "Sample Airport", terminal: "Terminal 2") ==
                ["sample", "airport", "terminal 2"])
        let ranked = JourneyRules.rankStations([
            .init(stop: JourneyStop(name: "Town Station", lat: 35.0, lon: 135.0), walkMeters: 50),
            .init(stop: JourneyStop(name: "Sample Airport Terminal 2 Station", lat: 35.0, lon: 135.0), walkMeters: 300),
            .init(stop: JourneyStop(name: "Sample Airport Terminal 1 Station", lat: 35.0, lon: 135.01), walkMeters: 900),
        ], near: origin, preferredNameParts: parts)
        #expect(ranked.map(\.stop.name) == [
            "Sample Airport Terminal 1 Station", "Sample Airport Terminal 2 Station", "Town Station",
        ])
    }

    @Test func duplicateStationsAreMerged() {
        let ranked = JourneyRules.rankStations([
            .init(stop: JourneyStop(name: "Alpha Station", lat: 35.002, lon: 135.0), walkMeters: 300),
            .init(stop: JourneyStop(name: "Alpha Station", lat: 35.0021, lon: 135.0), walkMeters: 250),
        ], near: origin)
        #expect(ranked.count == 1)
        #expect(ranked[0].walkMeters == 250)
    }

    // MARK: Which items get a journey

    @Test func itemsAtANewPlaceNeedAJourney() {
        let trip = EffectiveTrip(pack: pack)
        let entries = schedule(trip.days[0], in: trip).entries
        let needs = Dictionary(uniqueKeysWithValues: entries.map { ($0.item.id, JourneyRules.needsJourney($0, in: trip)) })
        #expect(needs["go-1"] == false) // nothing before it
        #expect(needs["go-2"] == true)  // A to B
        #expect(needs["note"] == false) // no place
    }

    @Test func goToStepAfterALandingNeedsAJourney() throws {
        let flight = flightBooking("bk-f", status: .confirmed, depart: "2027-05-01T08:00", arrive: "2027-05-01T10:00")
        let stay = stayBooking("bk-s", checkIn: "2027-05-01T15:00", checkOut: "2027-05-03T11:00")
        let day = Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo", itemIds: ["fl", "go"])
        let items = [
            PlanItem(id: "fl", kind: .flight, title: "Flight", bookingId: "bk-f",
                     timing: .fixed(start: t("2027-05-01T08:00"), end: t("2027-05-01T10:00"))),
            PlanItem(id: "go", kind: .stay, title: "Go to", placeId: "B", bookingId: "bk-s",
                     timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo),
        ]
        let trip = EffectiveTrip(pack: makePack(days: [day], items: items, bookings: [flight, stay]))
        let entry = try #require(schedule(trip.days[0], in: trip).entries.first { $0.item.id == "go" })
        #expect(JourneyRules.needsJourney(entry, in: trip))
        #expect(trip.destinationPlace(of: items[1])?.id == "B")
    }

    // MARK: The single-active rule

    @Test func activatingALegDeactivatesTheOtherAcrossItems() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-1#1", ofItem: "go-1")
        #expect(activeIds(edits) == ["go-1#1"])
        try edits.activateLeg("go-2#3", ofItem: "go-2")
        #expect(activeIds(edits) == ["go-2#3"])
        #expect(edits.journeys["go-1"]?.legs[0].status == .upcoming)
        #expect(edits.activeLeg?.itemId == "go-2" && edits.activeLeg?.legId == "go-2#3")
        try edits.activateLeg("go-2#1", ofItem: "go-2")
        #expect(activeIds(edits) == ["go-2#1"])
    }

    @Test func setJourneyKeepsOnlyOneActiveLeg() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-1#2", ofItem: "go-1")
        var incoming = threeLegs("go-2")
        incoming.legs[0].status = .active
        incoming.legs[2].status = .active
        try edits.setJourney(incoming, forItem: "go-2", base: pack)
        #expect(activeIds(edits) == ["go-2#1"])
    }

    @Test func deactivateLeavesNothingActive() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-1#2", ofItem: "go-1")
        try edits.deactivateLeg("go-1#2", ofItem: "go-1")
        #expect(activeIds(edits).isEmpty)
        #expect(edits.activeLeg == nil)
    }

    @Test func markingDoneOffersAndCanActivateTheNextLeg() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-1#1", ofItem: "go-1")
        let offered = try edits.markLegDone("go-1#1", ofItem: "go-1")
        #expect(offered == "go-1#2")
        #expect(activeIds(edits).isEmpty)
        let next = try edits.markLegDone("go-1#2", ofItem: "go-1", activateNext: true)
        #expect(next == "go-1#3")
        #expect(activeIds(edits) == ["go-1#3"])
        #expect(edits.journeys["go-1"]?.legs.map(\.status) == [.done, .done, .active])
        #expect(try edits.markLegDone("go-1#3", ofItem: "go-1", activateNext: true) == nil)
        #expect(edits.journeys["go-1"]?.isFinished == true)
    }

    @Test func markingDoneSkipsLegsAlreadyDone() throws {
        var edits = try editsWithJourneys()
        try edits.markLegDone("go-1#2", ofItem: "go-1")
        #expect(try edits.markLegDone("go-1#1", ofItem: "go-1") == "go-1#3")
    }

    @Test func resetSetsEveryLegBackToUpcoming() throws {
        var edits = try editsWithJourneys()
        try edits.markLegDone("go-1#1", ofItem: "go-1", activateNext: true)
        try edits.resetJourney(ofItem: "go-1")
        #expect(edits.journeys["go-1"]?.legs.allSatisfy { $0.status == .upcoming } == true)
        #expect(throws: EditError.journeyNotFound("note")) { try edits.resetJourney(ofItem: "note") }
    }

    // MARK: Editing legs

    @Test func changingAStationMovesTheSharedEnd() throws {
        var edits = try editsWithJourneys()
        let other = JourneyStop(name: "Gamma Station", lat: 35.003, lon: 135.001, isStation: true)
        try edits.setLegStop(other, end: .from, ofLeg: "go-1#2", ofItem: "go-1")
        let legs = try #require(edits.journeys["go-1"]?.legs)
        #expect(legs[1].from == other)
        #expect(legs[0].to == other)
        #expect(legs[0].title == "Walk to Gamma Station")
        #expect(legs[0].source == .owner && legs[1].source == .owner && legs[2].source == .mapkit)

        let end = JourneyStop(name: "Delta Station", lat: 35.19, lon: 135.0, isStation: true)
        try edits.setLegStop(end, end: .to, ofLeg: "go-1#2", ofItem: "go-1")
        #expect(edits.journeys["go-1"]?.legs[2].from == end)
    }

    @Test func addLegFillsItsEnds() throws {
        var edits = try editsWithJourneys()
        try edits.addLeg(JourneyLeg(id: "extra", kind: .walk, source: .mapkit), at: 1, toItem: "go-1")
        let legs = try #require(edits.journeys["go-1"]?.legs)
        #expect(legs.map(\.id) == ["go-1#1", "extra", "go-1#2", "go-1#3"])
        #expect(legs[1].from == stationA && legs[1].to == stationA)
        #expect(legs[1].source == .owner)

        try edits.addLeg(JourneyLeg(id: "taxi", kind: .other, text: "Taxi"), toItem: "go-1")
        #expect(edits.journeys["go-1"]?.legs.last?.title == "Taxi")
        #expect(edits.journeys["go-1"]?.legs.last?.from == nil)

        try edits.addLeg(JourneyLeg(id: "first", kind: .ride), at: 0, toItem: "go-1")
        #expect(edits.journeys["go-1"]?.legs.first?.from == origin)
    }

    @Test func addLegRefusesDuplicatesAndBadPositions() throws {
        var edits = try editsWithJourneys()
        #expect(throws: EditError.duplicateId("go-2#1")) {
            try edits.addLeg(JourneyLeg(id: "go-2#1", kind: .walk), toItem: "go-1")
        }
        #expect(throws: EditError.indexOutOfRange(9)) {
            try edits.addLeg(JourneyLeg(id: "new", kind: .walk), at: 9, toItem: "go-1")
        }
        #expect(throws: EditError.journeyNotFound("note")) {
            try edits.addLeg(JourneyLeg(id: "new", kind: .walk), toItem: "note")
        }
    }

    @Test func addingAnActiveLegFollowsTheRule() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-2#1", ofItem: "go-2")
        try edits.addLeg(JourneyLeg(id: "now", kind: .other, status: .active, text: "Immigration"), at: 0, toItem: "go-1")
        #expect(activeIds(edits) == ["now"])
    }

    @Test func deleteAndReorderLegs() throws {
        var edits = try editsWithJourneys()
        try edits.deleteLeg("go-1#2", ofItem: "go-1")
        #expect(edits.journeys["go-1"]?.legs.map(\.id) == ["go-1#1", "go-1#3"])
        #expect(edits.journeys["go-1"]?.hasOwnerLegs == true)
        #expect(throws: EditError.legNotFound("go-1#2")) { try edits.deleteLeg("go-1#2", ofItem: "go-1") }

        try edits.moveLeg("go-2#3", toIndex: 0, ofItem: "go-2")
        #expect(edits.journeys["go-2"]?.legs.map(\.id) == ["go-2#3", "go-2#1", "go-2#2"])
        #expect(throws: EditError.indexOutOfRange(3)) { try edits.moveLeg("go-2#3", toIndex: 3, ofItem: "go-2") }

        try edits.setLegOrder(["go-2#1", "go-2#2", "go-2#3"], ofItem: "go-2")
        #expect(edits.journeys["go-2"]?.legs.map(\.id) == ["go-2#1", "go-2#2", "go-2#3"])
        #expect(throws: EditError.self) { try edits.setLegOrder(["go-2#1"], ofItem: "go-2") }
    }

    @Test func rideDetailsAreTheOwners() throws {
        var edits = try editsWithJourneys()
        try edits.setLegDetails(JourneyLegDetails(
            line: "Sample Line", lineColor: "#FF9500", direction: "for Somewhere", stops: 6, minutes: 22,
            notes: "Front car", text: "  "), ofLeg: "go-1#2", ofItem: "go-1")
        let leg = try #require(edits.journeys["go-1"]?.legs[1])
        #expect(leg.line == "Sample Line" && leg.lineColor == "#FF9500" && leg.direction == "for Somewhere")
        #expect(leg.stops == 6 && leg.minutes == 22 && leg.notes == "Front car")
        #expect(leg.text == nil)
        #expect(leg.source == .owner)
        #expect(JourneyLegDetails(leg: leg).stops == 6)

        try edits.setLegDetails(JourneyLegDetails(stops: -2), ofLeg: "go-1#2", ofItem: "go-1")
        #expect(edits.journeys["go-1"]?.legs[1].stops == nil)
        #expect(edits.journeys["go-1"]?.legs[1].line == nil)
    }

    @Test func journeysNeedAnItem() {
        var edits = Edits()
        #expect(throws: EditError.itemNotFound("missing")) {
            try edits.setJourney(threeLegs("missing"), forItem: "missing", base: pack)
        }
        #expect(throws: EditError.journeyNotFound("go-1")) { try edits.activateLeg("x", ofItem: "go-1") }
    }

    // MARK: Re-planning

    @Test func aPlanReplacesOnlyAJourneyWithoutOwnerLegs() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-1#1", ofItem: "go-1")
        let routed = [
            JourneyLeg(id: "go-1#1", kind: .walk, source: .router, from: origin, to: stationA, minutes: 4),
            JourneyLeg(id: "go-1#r", kind: .ride, source: .router, from: stationA, to: stationB, line: "A",
                       lineColor: "#00AA00", direction: "for B", stops: 5, minutes: 20,
                       departs: t("2027-05-01T10:05"), arrives: t("2027-05-01T10:25"), polyline: "_p~iF~ps|U_ulLnnqC"),
        ]
        let replaced = try edits.applyPlan(routed, origin: origin, destination: far, forItem: "go-1", base: pack)
        #expect(replaced)
        #expect(edits.journeys["go-1"]?.legs.map(\.id) == ["go-1#1", "go-1#r"])
        #expect(edits.journeys["go-1"]?.legs[0].status == .active) // carried over by id
        #expect(edits.journeys["go-1"]?.legs[1].routeCoordinates.count == 2)

        try edits.setLegDetails(JourneyLegDetails(line: "Mine"), ofLeg: "go-2#2", ofItem: "go-2")
        let before = edits.journeys["go-2"]
        let refused = try edits.applyPlan(routed, origin: origin, destination: far, forItem: "go-2", base: pack)
        #expect(!refused)
        #expect(edits.journeys["go-2"] == before)

        edits.removeJourney(ofItem: "go-2")
        #expect(edits.journeys["go-2"] == nil)
    }

    // MARK: Storage

    @Test func journeysRoundTripAndSurviveAPackUpdate() throws {
        var edits = try editsWithJourneys()
        try edits.activateLeg("go-2#2", ofItem: "go-2")
        let data = try JSONEncoder().encode(edits)
        let decoded = try JSONDecoder().decode(Edits.self, from: data)
        #expect(decoded == edits)

        var newer = pack
        newer.version = 2
        newer.items[1].title = "Renamed by the pack"
        let trip = apply(decoded, to: newer)
        #expect(trip.journeys.count == 2)
        #expect(trip.activeLeg?.itemId == "go-2")
        #expect(trip.activeLeg?.leg.id == "go-2#2")
        #expect(trip.activeLeg?.index == 1)
        #expect(trip.journey(for: "go-1")?.legs.count == 3)

        // A journey whose item is gone is not shown (but stays in the overlay).
        newer.items.removeAll { $0.id == "go-1" }
        newer.trip.days[0].itemIds.removeAll { $0 == "go-1" }
        #expect(apply(decoded, to: newer).journeys.keys.sorted() == ["go-2"])
    }

    @Test func decodingIsTolerant() throws {
        let json = """
        {"journeys": {
          "go-1": {"origin": {"name": "O", "lat": 35, "lon": 135}, "destination": {"name": "D"},
                   "legs": [
                     {"id": "a", "kind": "walk", "status": "active", "source": "mapkit", "to": {"name": "S", "station": true}},
                     {"id": "b", "kind": "hoverboard", "status": "flying", "stops": "six", "minutes": -4,
                      "departs": {"local": "nonsense"}, "extra": 1},
                     {"kind": "walk"},
                     {"id": "c"}
                   ]},
          "go-2": {"legs": "not a journey"},
          "go-3": 42
        }}
        """
        let edits = try JSONDecoder().decode(Edits.self, from: Data(json.utf8))
        #expect(edits.journeys.keys.sorted() == ["go-1"])
        let legs = try #require(edits.journeys["go-1"]?.legs)
        #expect(legs.map(\.id) == ["a", "b", "c"])
        #expect(legs[0].to?.isStation == true && legs[0].status == .active && legs[0].source == .mapkit)
        #expect(legs[1].kind == .unknown("hoverboard"))
        #expect(legs[1].status == .upcoming)
        #expect(legs[1].stops == nil && legs[1].minutes == nil && legs[1].departs == nil)
        #expect(legs[1].title == "Other step")
        #expect(legs[2].kind == .other && legs[2].source == .owner)

        let reencoded = try JSONDecoder().decode(Edits.self, from: JSONEncoder().encode(edits))
        #expect(reencoded.journeys["go-1"]?.legs[1].kind == .unknown("hoverboard"))

        let old = try JSONDecoder().decode(Edits.self, from: Data("{}".utf8))
        #expect(old.journeys.isEmpty)
    }

    @Test func polylinesDecode() {
        // Google's documented example.
        let points = decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        #expect(points.count == 3)
        #expect(abs(points[0].lat - 38.5) < 1e-6 && abs(points[0].lon + 120.2) < 1e-6)
        #expect(abs(points[1].lat - 40.7) < 1e-6 && abs(points[1].lon + 120.95) < 1e-6)
        #expect(abs(points[2].lat - 43.252) < 1e-6 && abs(points[2].lon + 126.453) < 1e-6)
        #expect(decodePolyline("").isEmpty)
        #expect(decodePolyline("_p~iF~ps|U_ulL").count == 1) // truncated pair is dropped
        let precise = decodePolyline("_p~iF~ps|U", precision: 6)
        #expect(abs(precise[0].lat - 3.85) < 1e-6)
    }
}

/// Turn-by-turn guidance on a made-up straight route north, 500 m with a turn at 200 m.
@Suite struct WalkGuidanceTests {
    // 0.0009 degrees of latitude is about 100 m.
    let route = (0...5).map { JourneyCoordinate(lat: 35.0 + Double($0) * 0.0009, lon: 135.0) }
    let steps = [
        WalkStep(instructions: "", distanceMeters: 200),
        WalkStep(instructions: "Turn right onto Sample Street", distanceMeters: 200),
        WalkStep(instructions: "Turn left", distanceMeters: 100),
        WalkStep(instructions: "Arrive at the destination", distanceMeters: 0),
    ]

    @Test func upcomingInstructionChangesAsYouWalk() {
        let start = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.0, lon: 135.0), route: route, steps: steps)
        #expect(start.upcomingStepIndex == 1)
        #expect(abs((start.metersToUpcoming ?? 0) - 200) < 3)
        #expect(start.metersOffRoute < 1)
        #expect(WalkGuidance.bannerText(start, steps: steps) == "In 200 m, turn right onto Sample Street")

        let later = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.0027, lon: 135.0001), route: route, steps: steps)
        #expect(later.upcomingStepIndex == 2)
        #expect(WalkGuidance.bannerText(later, steps: steps) == "In 100 m, turn left")
        #expect(!WalkGuidance.isOffRoute(later))

        let end = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.0045, lon: 135.0), route: route, steps: steps)
        #expect(WalkGuidance.bannerText(end, steps: steps) == "You have arrived")
    }

    @Test func offRouteIsMoreThan60Metres() {
        let away = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.001, lon: 135.001), route: route, steps: steps)
        #expect(away.metersOffRoute > 60)
        #expect(WalkGuidance.isOffRoute(away))
        let close = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.001, lon: 135.0005), route: route, steps: steps)
        #expect(!WalkGuidance.isOffRoute(close))
        #expect(WalkGuidance.shouldRecalculate(away))
        #expect(!WalkGuidance.shouldRecalculate(close))
    }

    @Test func farFromTheWalkGivesNoGuidance() {
        // About 1.1 km east of the end: still on the train, say.
        let far = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.0045, lon: 135.012), route: route, steps: steps)
        #expect(WalkGuidance.isFarAway(far))
        #expect(!WalkGuidance.shouldRecalculate(far))
        #expect(WalkGuidance.bannerText(far, steps: steps) == nil)
        // Off the route near the end is not "arrived".
        let beside = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.0045, lon: 135.002), route: route, steps: steps)
        #expect(WalkGuidance.bannerText(beside, steps: steps) != "You have arrived")
    }

    @Test func shortRoutesAndDistances() {
        let one = WalkGuidance.progress(at: JourneyCoordinate(lat: 35.0, lon: 135.0),
                                        route: [JourneyCoordinate(lat: 35.0009, lon: 135.0)], steps: [])
        #expect(one.upcomingStepIndex == nil && one.metersRemaining > 90)
        #expect(abs(WalkGuidance.length(of: route) - 500) < 2)
        #expect(WalkGuidance.distanceText(123) == "120 m")
        #expect(WalkGuidance.distanceText(4) == "10 m")
        #expect(WalkGuidance.distanceText(1234) == "1.2 km")
        #expect(WalkGuidance.distanceText(2000) == "2 km")
        #expect(WalkGuidance.stepStarts(steps, routeLength: 1000) == [0, 400, 800, 1000])
    }
}
