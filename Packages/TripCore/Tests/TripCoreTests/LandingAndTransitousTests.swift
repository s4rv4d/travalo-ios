import Foundation
import Testing
@testable import TripCore

/// The derived "Land at" row on the arrival day.
@Suite struct LandingRowTests {
    // An overnight flight: leaves Seoul on 1 April, lands in Tokyo on 2 April.
    let flight = Booking(
        id: "bk-fl", provider: "Test Air", status: .confirmed,
        details: .flight(FlightDetails(
            number: "TA 9", from: Airport(iata: "AAA", city: "Alpha"), to: Airport(iata: "BBB", city: "Beta"),
            scheduledDepart: t("2030-04-01T22:00"), scheduledArrive: t("2030-04-02T11:55"))))
    let stay = stayBooking("bk-s", checkIn: "2030-04-02T15:00", checkOut: "2030-04-04T11:00")

    func trip(extra: [PlanItem] = [], flightItem: Bool = true, status: BookingStatus = .confirmed) -> EffectiveTrip {
        var items: [PlanItem] = []
        if flightItem {
            items.append(PlanItem(id: "fl", kind: .flight, title: "TA 9", bookingId: "bk-fl",
                                  timing: .fixed(start: t("2030-04-01T22:00"), end: t("2030-04-02T11:55"))))
        }
        items.append(PlanItem(id: "in", kind: .stay, title: "Go to Stay bk-s", placeId: "A", bookingId: "bk-s",
                              timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo))
        items += extra
        var f = flight
        f.status = status
        let days = [
            Day(id: "d1", date: date("2030-04-01"), city: "Home", zone: "Asia/Tokyo", itemIds: flightItem ? ["fl"] : []),
            Day(id: "d2", date: date("2030-04-02"), city: "Tokyo", zone: "Asia/Tokyo",
                itemIds: ["in"] + extra.map(\.id)),
        ]
        return EffectiveTrip(pack: makePack(days: days, items: items, bookings: [f, stay]))
    }

    @Test func arrivalDayStartsWithTheLandingBeforeGoTo() throws {
        let trip = trip()
        let plan = schedule(trip.days[1], in: trip)
        #expect(plan.entries.map(\.item.id) == [LandingRow.itemId(forBooking: "bk-fl"), "in"])
        let landing = plan.entries[0]
        #expect(landing.isLanding && landing.landingBookingId == "bk-fl")
        #expect(landing.item.title == "Land at BBB · 11:55 AM")
        #expect(landing.start == t("2030-04-02T11:55") && landing.end == landing.start)
        #expect(landing.anchor == .flightArrival)
        #expect(landing.leaveBy == nil && landing.conflict == nil && landing.isFixed)
        #expect(plan.entries[1].origin == .airport(Airport(iata: "BBB", city: "Beta")))
        // The departure day is unchanged and shows no landing.
        #expect(schedule(trip.days[0], in: trip).entries.map(\.item.id) == ["fl"])
    }

    @Test func nothingIsStoredAndTheOrderIsUntouched() throws {
        let trip = trip()
        #expect(trip.items[LandingRow.itemId(forBooking: "bk-fl")] == nil)
        #expect(trip.days[1].itemIds == ["in"])
        #expect(trip.bookings.count == 2)
    }

    @Test func landingIsTheStepBeforeGoToInTheNowEngine() throws {
        let trip = trip()
        let landingId = LandingRow.itemId(forBooking: "bk-fl")
        // In the air: landing is next, with a countdown to it.
        let flying = try #require(timeline(trip: trip, now: t("2030-04-02T03:00").instant).first)
        #expect(flying.current?.id == "fl")
        #expect(flying.next?.id == landingId)
        #expect(flying.next?.leaveBy == nil)
        // The countdown runs to the end of the flight, which is the landing.
        #expect(flying.countdown == .end)
        #expect(flying.countdownTarget == t("2030-04-02T11:55").instant)
        // After landing: "Go to" is next, and the landing never is.
        let landed = try #require(timeline(trip: trip, now: t("2030-04-02T12:10").instant).first)
        #expect(landed.next?.id == "in" && landed.next?.stayRole == .goTo)
        #expect(landed.current == nil)
        let ids = timeline(trip: trip, now: t("2030-04-01T20:00").instant).compactMap { $0.next?.id }
        let landingAt = try #require(ids.firstIndex(of: landingId))
        let goToAt = try #require(ids.firstIndex(of: "in"))
        #expect(landingAt < goToAt)
    }

    @Test func noReminderForTheLanding() {
        let reminders = notifications(for: trip(), now: t("2030-04-01T00:00").instant)
        #expect(!reminders.contains { $0.itemId == LandingRow.itemId(forBooking: "bk-fl") })
        #expect(reminders.contains { $0.itemId == "fl" })
    }

    @Test func noLandingForCancelledDeletedOrSameDayOrAlreadyListedArrivals() throws {
        #expect(schedule(trip(status: .cancelled).days[1], in: trip(status: .cancelled)).entries.map(\.item.id) == ["in"])
        let noFlightItem = trip(flightItem: false)
        #expect(schedule(noFlightItem.days[1], in: noFlightItem).entries.map(\.item.id) == ["in"])

        // A pack that already lists the arrival (an "Arrive" item at the booking's arrival time).
        let arrive = fixed("arrive", "2030-04-02T11:55", booking: "bk-fl", kind: .flight)
        let listed = trip(extra: [arrive])
        #expect(!schedule(listed.days[1], in: listed).entries.contains { $0.isLanding })

        // A flight that lands the day it leaves needs no second row.
        let sameDay = Booking(
            id: "bk-same", provider: "Test Air", status: .confirmed,
            details: .flight(FlightDetails(
                number: "TA 1", from: Airport(iata: "AAA", city: "A"), to: Airport(iata: "BBB", city: "B"),
                scheduledDepart: t("2030-04-02T08:00"), scheduledArrive: t("2030-04-02T10:00"))))
        let item = PlanItem(id: "same", kind: .flight, title: "TA 1", bookingId: "bk-same",
                            timing: .fixed(start: t("2030-04-02T08:00"), end: t("2030-04-02T10:00")))
        let day = Day(id: "d", date: date("2030-04-02"), city: "T", zone: "Asia/Tokyo", itemIds: ["same"])
        let trip2 = EffectiveTrip(pack: makePack(days: [day], items: [item], bookings: [sameDay]))
        #expect(schedule(trip2.days[0], in: trip2).entries.map(\.item.id) == ["same"])
    }

    @Test func landingComesBeforeFlexibleItemsAndStaysOutOfEditOrder() throws {
        let trip = trip(extra: [flexible("lunch", 60)])
        let plan = schedule(trip.days[1], in: trip)
        #expect(plan.entries.first?.isLanding == true)
        #expect(plan.entries.map(\.item.id).dropFirst() == ["in", "lunch"])
        #expect(LandingRow.bookingId(fromItemId: plan.entries[0].item.id) == "bk-fl")
        #expect(LandingRow.bookingId(fromItemId: "in") == nil)
    }
}

/// Reading a Transitous plan into legs.
@Suite struct TransitousPlanTests {
    let origin = JourneyStop(name: "Airport", lat: 35.77, lon: 140.39, placeId: "airport:NRT")
    let destination = JourneyStop(name: "Flat", lat: 35.65, lon: 139.55, placeId: "pl-stay")

    // One walk leg dict.
    func walk(_ from: String, _ to: String, distance: Double, fromStop: Bool = true, toStop: Bool = true, minutes: Double = 5) -> String {
        """
        {"mode":"WALK","from":{"name":"\(from)","lat":35.0,"lon":139.0\(fromStop ? ",\"stopId\":\"s1\"" : ""),"tz":"Asia/Tokyo"},
         "to":{"name":"\(to)","lat":35.0,"lon":139.0\(toStop ? ",\"stopId\":\"s2\"" : ""),"tz":"Asia/Tokyo"},
         "duration":\(minutes * 60),"distance":\(distance),"startTime":"2026-11-21T03:30:00Z","endTime":"2026-11-21T03:35:00Z"}
        """
    }

    func ride(_ from: String, _ to: String, start: String, end: String, short: String = "Keisei Line", display: String = "Keisei Line",
              long: String = "Long Name", headsign: String = "Ueno [Limited Express]", stops: Int = 3,
              color: String = "FF9500", text: String = "FFFFFF", agency: String = "Keisei") -> String {
        let stopList = (0..<stops).map { _ in "{\"name\":\"x\"}" }.joined(separator: ",")
        return """
        {"mode":"REGIONAL_RAIL","from":{"name":"\(from)","stopId":"a","lat":35.1,"lon":139.1,"tz":"Asia/Tokyo"},
         "to":{"name":"\(to)","stopId":"b","lat":35.2,"lon":139.2,"tz":"Asia/Tokyo"},
         "startTime":"\(start)","endTime":"\(end)","scheduledStartTime":"\(start)","scheduledEndTime":"\(end)",
         "routeShortName":"\(short)","displayName":"\(display)","routeLongName":"\(long)","headsign":"\(headsign)",
         "routeColor":"\(color)","routeTextColor":"\(text)","agencyName":"\(agency)",
         "intermediateStops":[\(stopList)],"legGeometry":{"points":"_p~iF~ps|U_ulLnnqC","precision":6,"length":2}}
        """
    }

    func itinerary(_ legs: [String], duration: Int, transfers: Int) -> String {
        "{\"duration\":\(duration),\"transfers\":\(transfers),\"startTime\":\"2026-11-21T03:30:00Z\",\"endTime\":\"2026-11-21T04:30:00Z\",\"legs\":[\(legs.joined(separator: ","))]}"
    }

    func body(_ itineraries: [String]) -> Data {
        Data("{\"itineraries\":[\(itineraries.joined(separator: ","))]}".utf8)
    }

    func routes(_ itineraries: [String]) throws -> TransitousRoutes {
        try #require(try TransitousPlan.routes(from: body(itineraries), itemId: "it", origin: origin, destination: destination))
    }

    @Test func mapsWalkRideWalkWithEverythingTheScreenNeeds() throws {
        let legs = try routes([itinerary([
            walk("START", "NARITA AIRPORT TERMINAL 1", distance: 300, fromStop: false),
            ride("NARITA AIRPORT TERMINAL 1", "Nippori", start: "2026-11-21T03:50:00Z", end: "2026-11-21T04:30:00Z"),
            walk("Nippori", "END", distance: 500, toStop: false),
        ], duration: 3600, transfers: 0)]).legs

        #expect(legs.map(\.kind) == [.walk, .ride, .walk])
        #expect(legs.map(\.id) == ["it#1", "it#2", "it#3"])
        #expect(legs.allSatisfy { $0.source == .router })
        // The first walk starts at the origin, the last ends at the destination.
        #expect(legs[0].from == origin)
        #expect(legs[2].to == destination)
        #expect(legs[0].to?.name == "Narita Airport Terminal 1" && legs[0].to?.isStation == true)

        let ride = legs[1]
        #expect(ride.line == "Keisei Line")
        #expect(ride.lineColor == "#FF9500" && ride.lineTextColor == "#FFFFFF")
        #expect(ride.direction == "Ueno [Limited Express]")
        #expect(ride.from?.name == "Narita Airport Terminal 1" && ride.to?.name == "Nippori")
        #expect(ride.stops == 3 && ride.minutes == 40 && ride.operatorName == "Keisei")
        // 03:50Z is 12:50 in Tokyo.
        #expect(ride.departs == t("2026-11-21T12:50") && ride.arrives == t("2026-11-21T13:30"))
        #expect(ride.polylinePrecision == 6 && !ride.routeCoordinates.isEmpty)
        #expect(ride.from?.isStation == true)
    }

    @Test func fewestTransfersWithinTenMinutesOfTheFastest() throws {
        let fast = itinerary([ride("A", "B", start: "2026-11-21T03:00:00Z", end: "2026-11-21T04:00:00Z", short: "Fast"),
                              ride("B", "C", start: "2026-11-21T04:05:00Z", end: "2026-11-21T04:20:00Z", short: "Fast2")],
                             duration: 4000, transfers: 1)
        let direct = itinerary([ride("A", "C", start: "2026-11-21T03:00:00Z", end: "2026-11-21T04:30:00Z", short: "Direct")],
                               duration: 4500, transfers: 0)  // 500 s slower: within ten minutes
        let tooSlow = itinerary([ride("A", "C", start: "2026-11-21T03:00:00Z", end: "2026-11-21T05:00:00Z", short: "Slow")],
                                duration: 4700, transfers: 0)  // 700 s slower: not considered
        let result = try routes([fast, tooSlow, direct])
        #expect(result.legs.first?.line == "Direct")
        #expect(result.others.count == 2)
        #expect(result.others[0].first?.line == "Fast")   // fastest first
        #expect(result.others[1].first?.line == "Slow")

        let only = try routes([tooSlow, fast])
        #expect(only.legs.first?.line == "Fast")  // the slow direct one is out of the window
    }

    @Test func shortStationWalkIsMergedIntoTheNextRideAsChangeAt() throws {
        let legs = try routes([itinerary([
            ride("Shinjuku", "SHIBUYA", start: "2026-11-21T03:00:00Z", end: "2026-11-21T03:20:00Z", short: "A"),
            walk("SHIBUYA", "Shibuya Station", distance: 40),
            ride("Shibuya Station", "Naka", start: "2026-11-21T03:25:00Z", end: "2026-11-21T03:50:00Z", short: "B"),
        ], duration: 3000, transfers: 1)]).legs
        #expect(legs.map(\.kind) == [.ride, .ride])
        #expect(legs[1].notes == "Change at Shibuya")
        // A longer change between two rides stays a walk.
        let long = try routes([itinerary([
            ride("A", "B", start: "2026-11-21T03:00:00Z", end: "2026-11-21T03:20:00Z"),
            walk("B", "C", distance: 250),
            ride("C", "D", start: "2026-11-21T03:30:00Z", end: "2026-11-21T03:50:00Z"),
        ], duration: 3000, transfers: 1)]).legs
        #expect(long.map(\.kind) == [.ride, .walk, .ride])
    }

    @Test func lineNamePreferenceAndStationNames() {
        #expect(TransitousPlan.lineName(short: "JR", display: "D", long: "L", agency: "Ag") == "JR")
        #expect(TransitousPlan.lineName(short: "1687091", display: "Chuo Line", long: "L", agency: "Ag") == "Chuo Line")
        #expect(TransitousPlan.lineName(short: "A very long short name", display: "Disp", long: "L", agency: "Ag") == "Disp")
        #expect(TransitousPlan.lineName(short: "123", display: nil, long: "Long Line", agency: "Ag") == "Long Line")
        #expect(TransitousPlan.lineName(short: "123", display: "456", long: nil, agency: "Ag Rail") == "Ag Rail")
        #expect(TransitousPlan.lineName(short: "42", display: nil, long: nil, agency: nil) == "42")

        #expect(TransitousPlan.cleanStationName("  SHIN-OSAKA ") == "Shin-Osaka")
        #expect(TransitousPlan.cleanStationName("JR NAMBA") == "JR Namba")
        #expect(TransitousPlan.cleanStationName("Tōkyō") == "Tōkyō")
        #expect(TransitousPlan.cleanStationName("  Shinjuku   West  ") == "Shinjuku West")
        #expect(TransitousPlan.tidyHeadsign("  SHINJUKU [ Limited  Express ] ") == "Shinjuku [Limited Express]")
        #expect(TransitousPlan.tidyHeadsign("[Rapid]Ueno") == "[Rapid] Ueno")
        #expect(TransitousPlan.displayHeadsign("Shinjuku [Limited Express]") == "Shinjuku (Limited Express)")
        #expect(TransitousPlan.displayHeadsign("[Rapid] Ueno") == "(Rapid) Ueno")
        #expect(TransitousPlan.displayHeadsign("Tokyo") == "Tokyo")
        #expect(TransitousPlan.tidyHeadsign("   ") == nil)
    }

    @Test func cancelledFlagOnWalkLegsIsIgnoredButCancelledRidesAreSkipped() throws {
        let walkCancelled = walk("START", "A", distance: 100, fromStop: false).replacingOccurrences(of: "\"mode\":\"WALK\"", with: "\"mode\":\"WALK\",\"cancelled\":true")
        let rideCancelled = ride("A", "B", start: "2026-11-21T03:00:00Z", end: "2026-11-21T04:00:00Z", short: "Gone")
            .replacingOccurrences(of: "\"mode\":\"REGIONAL_RAIL\"", with: "\"mode\":\"REGIONAL_RAIL\",\"cancelled\":true")
        let good = ride("A", "B", start: "2026-11-21T03:00:00Z", end: "2026-11-21T04:00:00Z", short: "Good")
        let result = try routes([itinerary([walkCancelled, good], duration: 4000, transfers: 0),
                                 itinerary([rideCancelled], duration: 3000, transfers: 0)])
        #expect(result.legs.contains { $0.line == "Good" })
        #expect(result.others.isEmpty)
    }

    @Test func emptyOrBrokenResponses() throws {
        #expect(try TransitousPlan.routes(from: Data("{\"itineraries\":[]}".utf8), itemId: "i", origin: origin, destination: destination) == nil)
        #expect(try TransitousPlan.routes(from: Data("{}".utf8), itemId: "i", origin: origin, destination: destination) == nil)
        #expect(throws: (any Error).self) {
            _ = try TransitousPlan.routes(from: Data("<html>".utf8), itemId: "i", origin: origin, destination: destination)
        }
    }

    @Test func requestQueryKeepsTheCommaAndUsesUtc() {
        let query = TransitousPlan.requestQuery(
            from: JourneyCoordinate(lat: 35.7647, lon: 140.3864), to: JourneyCoordinate(lat: 35.6530, lon: 139.5465),
            at: t("2026-11-21T09:00").instant)
        #expect(query.contains("fromPlace=35.764700,140.386400&"))
        #expect(query.contains("toPlace=35.653000,139.546500&"))
        #expect(query.contains("time=2026-11-21T00:00:00Z"))
        #expect(!query.contains("%2C"))
        #expect(query.contains("numItineraries=3") && query.contains("language=en"))
        #expect(query.contains("maxPreTransitTime=1200") && query.contains("maxPostTransitTime=1200"))
    }
}

@Suite struct JourneyOtherRoutesTests {
    let pack = makePack(days: [Day(id: "d", date: date("2030-04-02"), city: "T", zone: "Asia/Tokyo", itemIds: ["x"])],
                        items: [flexible("x", 30, place: "A")])
    let a = JourneyStop(name: "A", lat: 35, lon: 135)
    let b = JourneyStop(name: "B", lat: 35.1, lon: 135)

    func leg(_ id: String, _ line: String, source: JourneyLegSource = .router) -> JourneyLeg {
        JourneyLeg(id: id, kind: .ride, source: source, from: a, to: b, line: line, lineColor: "#FF0000",
                   minutes: 10, lineTextColor: "#FFFFFF", operatorName: "Op")
    }

    @Test func otherRoutesRoundTripAndSwap() throws {
        var edits = Edits()
        #expect(try edits.applyPlan([leg("x#1", "Main")], origin: a, destination: b, forItem: "x", base: pack,
                                    otherRoutes: [[leg("x#1", "Other")]]))
        // JSON round trip keeps the new fields.
        let data = try JSONEncoder().encode(edits)
        let back = try JSONDecoder().decode(Edits.self, from: data)
        #expect(back.journeys["x"]?.otherRoutes.first?.first?.line == "Other")
        #expect(back.journeys["x"]?.legs.first?.lineTextColor == "#FFFFFF")
        #expect(back.journeys["x"]?.legs.first?.operatorName == "Op")

        #expect(try edits.useOtherRoute(at: 0, ofItem: "x"))
        #expect(edits.journeys["x"]?.legs.first?.line == "Other")
        #expect(edits.journeys["x"]?.otherRoutes.first?.first?.line == "Main")
        #expect(try !edits.useOtherRoute(at: 3, ofItem: "x"))
    }

    @Test func ownerLegsAreNeverReplacedOrSwapped() throws {
        var edits = Edits()
        try edits.applyPlan([leg("x#1", "Main")], origin: a, destination: b, forItem: "x", base: pack,
                            otherRoutes: [[leg("x#1", "Other")]])
        try edits.setLegDetails(JourneyLegDetails(line: "Mine"), ofLeg: "x#1", ofItem: "x")
        #expect(edits.journeys["x"]?.legs.first?.source == .owner)
        #expect(try !edits.applyPlan([leg("x#1", "New")], origin: a, destination: b, forItem: "x", base: pack))
        #expect(try !edits.useOtherRoute(at: 0, ofItem: "x"))
        #expect(edits.journeys["x"]?.legs.first?.line == "Mine")
    }

    @Test func journeysWithoutOtherRoutesEncodeAsBefore() throws {
        let journey = Journey(origin: a, destination: b, legs: [JourneyLeg(id: "x#1", kind: .walk)])
        let text = String(decoding: try JSONEncoder().encode(journey), as: UTF8.self)
        #expect(!text.contains("otherRoutes"))
        let old = try JSONDecoder().decode(Journey.self, from: Data(text.utf8))
        #expect(old.otherRoutes.isEmpty)
    }
}
