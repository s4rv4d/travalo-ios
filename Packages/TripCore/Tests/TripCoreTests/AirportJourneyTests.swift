import Foundation
import Testing
@testable import TripCore

/// The landing-day journey: a real Transitous answer for Narita to Chofu read into legs, and
/// the rules that upgrade a poor Apple Maps plan.
@Suite struct AirportJourneyTests {
    let origin = JourneyStop(name: "Narita International Airport Terminal 1", lat: 35.7720, lon: 140.3929, placeId: "airport:NRT:t1")
    let destination = JourneyStop(name: "Airbnb", lat: 35.6530, lon: 139.5465, placeId: "pl-stay")

    func routes() throws -> TransitousRoutes {
        try #require(try TransitousPlan.routes(
            from: Data(NaritaToChofuFixture.json.utf8), itemId: "go", origin: origin, destination: destination))
    }

    @Test func narita_to_chofu_has_stations_lines_directions_stops_and_walks() throws {
        let found = try routes()
        let legs = found.legs
        // Chosen: the 83 minute plan (fewest transfers within ten minutes of the fastest, then quickest).
        #expect(legs.map(\.kind) == [.walk, .ride, .ride, .ride, .walk])
        #expect(legs.allSatisfy { $0.source == .router })

        // Walk to the station, starting at the airport stop and ending at a named station.
        #expect(legs[0].from == origin)
        #expect(legs[0].to?.name == "Narita Airport Terminal 2·3" && legs[0].to?.isStation == true)
        #expect(legs[0].minutes == 11)

        // Skyliner, then JR Yamanote-direction train at Nippori, then Keio at Shinjuku.
        let skyliner = legs[1]
        #expect(skyliner.line == "Skyliner" && skyliner.direction == "Keisei-Ueno [Toll Skyliner]")
        #expect(skyliner.from?.name == "Narita Airport Terminal 2·3" && skyliner.to?.name == "Nippori")
        #expect(skyliner.departs == t("2027-04-02T13:42") && skyliner.arrives == t("2027-04-02T14:18"))
        #expect(skyliner.lineColor == "#092D67")

        let jr = legs[2]
        #expect(jr.line == "JR" && jr.direction == "Osaki" && jr.stops == 9)
        #expect(jr.from?.name == "Nippori" && jr.to?.name == "Shinjuku")
        #expect(jr.notes == "Change at Nippori" && jr.transfer != nil)

        let keio = legs[3]
        #expect(keio.line == "Keiō New Line" && keio.direction == "Keiō-tama-center [Semi Express]")
        #expect(keio.from?.name == "Shinjuku" && keio.to?.name == "Chofu")
        #expect(keio.notes == "Change at Shinjuku")

        // The last walk, from Chofu station to the stay.
        #expect(legs[4].from?.name == "Chofu" && legs[4].to == destination)
        #expect(legs[4].minutes == 4)

        // Other routes to choose from: the 91 minute Metro plan and the 108 minute N'EX plan.
        #expect(found.others.count == 2)
        let metro = try #require(found.others.first { $0.contains { $0.line == "Tokyo Metro Ginza Line" } })
        #expect(metro.filter { $0.kind == .ride }.map(\.line) == ["Skyliner", "Tokyo Metro Ginza Line", "Toei Shinjuku Line"])
        let nex = try #require(found.others.first { $0.contains { $0.line == "N’EX" } })
        #expect(nex.first { $0.line == "N’EX" }?.direction == "Shinjuku [Toll Limited Express]")
    }

    @Test func request_for_narita_keeps_the_comma_and_uses_utc() {
        let query = TransitousPlan.requestQuery(
            from: JourneyCoordinate(lat: 35.7720, lon: 140.3929), to: JourneyCoordinate(lat: 35.6530, lon: 139.5465),
            at: t("2027-04-02T13:10").instant)
        #expect(query.hasPrefix("fromPlace=35.772000,140.392900&toPlace=35.653000,139.546500&time=2027-04-02T04:10:00Z"))
        #expect(!query.contains("%2C"))
    }

    @Test func service_type_written_first_moves_to_the_end() {
        #expect(TransitousPlan.tidyHeadsign("(Local) Shibuya") == "Shibuya [Local]")
        #expect(TransitousPlan.tidyHeadsign("(Toll Skyliner) Keisei-Ueno") == "Keisei-Ueno [Toll Skyliner]")
        #expect(TransitousPlan.tidyHeadsign("(Local)") == "(Local)")
    }

    @Test func line_code_gives_way_to_the_line_name() {
        #expect(TransitousPlan.lineName(short: "G", display: "G (Local)", long: "Tokyo Metro Ginza Line", agency: "Tokyo Metro") == "Tokyo Metro Ginza Line")
        #expect(TransitousPlan.lineName(short: "G", display: nil, long: nil, agency: "Tokyo Metro") == "G")
        #expect(TransitousPlan.lineName(short: "JR", display: "D", long: "L", agency: "Ag") == "JR")
    }

    // MARK: Arrival buffer

    @Test func a_journey_from_an_airport_waits_out_the_arrival_buffer() {
        let landing = t("2027-04-02T11:55").instant
        #expect(JourneyRules.transitDeparture(start: landing, fromAirport: false) == landing)
        let leaves = JourneyRules.transitDeparture(start: landing, fromAirport: true)
        #expect(leaves.timeIntervalSince(landing) == Double(JourneyRules.airportArrivalBufferMinutes) * 60)
        #expect((60...75).contains(JourneyRules.airportArrivalBufferMinutes))
    }

    // MARK: Upgrading a poor plan

    func leg(_ id: String, _ kind: JourneyLegKind, _ source: JourneyLegSource) -> JourneyLeg {
        JourneyLeg(id: id, kind: kind, source: source)
    }

    func journey(_ legs: [JourneyLeg], check: JourneyCheck? = nil, destination: JourneyStop? = nil) -> Journey {
        Journey(origin: origin, destination: destination ?? self.destination, legs: legs, check: check)
    }

    @Test func an_apple_maps_only_plan_over_a_long_distance_wants_an_upgrade() {
        let poor = journey([leg("a", .walk, .mapkit), leg("b", .ride, .mapkit), leg("c", .walk, .mapkit)])
        #expect(poor.needsTransitUpgrade)
    }

    @Test func good_changed_short_or_empty_plans_are_left_alone() {
        #expect(!journey([leg("a", .walk, .router), leg("b", .ride, .router)]).needsTransitUpgrade)
        #expect(!journey([leg("a", .walk, .mapkit), leg("b", .ride, .owner)]).needsTransitUpgrade)
        #expect(!journey([]).needsTransitUpgrade)
        let near = JourneyStop(name: "Next door", lat: 35.7721, lon: 140.3930)
        #expect(!journey([leg("a", .walk, .mapkit)], destination: near).needsTransitUpgrade)
    }

    @Test func a_router_that_found_no_route_after_the_retry_is_not_asked_again() {
        let none = JourneyCheck(findings: [RouteFinding(code: RouteFindingCode.noRoute, severity: .warning, message: "No route", fix: "Use a taxi")], retriedNoRoute: true)
        #expect(!journey([leg("a", .walk, .mapkit), leg("b", .ride, .mapkit)], check: none).needsTransitUpgrade)
        // A "no route" guessed by the check (the router was never reached) still gets its try.
        let guessed = JourneyCheck(findings: [RouteFinding(code: RouteFindingCode.noRoute, severity: .warning, message: "No route", fix: "Use a taxi")])
        #expect(journey([leg("a", .walk, .mapkit), leg("b", .ride, .mapkit)], check: guessed).needsTransitUpgrade)
    }

    @Test func a_router_plan_replaces_apple_maps_legs_but_never_owner_legs() throws {
        let pack = makePack(days: [Day(id: "d", date: date("2027-04-02"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["go"])],
                            items: [PlanItem(id: "go", kind: .activity, title: "Go", timing: .flexible(minutes: 30, preferredStart: nil))],
                            bookings: [])
        var edits = Edits()
        let apple = [leg("go#1", .walk, .mapkit), leg("go#2", .ride, .mapkit), leg("go#3", .walk, .mapkit)]
        try edits.setJourney(journey(apple), forItem: "go", base: pack)
        let found = try routes()
        #expect(try edits.applyPlan(found.legs, origin: origin, destination: destination, forItem: "go", base: pack))
        #expect(edits.journeys["go"]?.legs.count == 5 && edits.journeys["go"]?.needsTransitUpgrade == false)
        var owned = edits.journeys["go"]!
        owned.legs[1].source = .owner
        edits.journeys["go"] = owned
        #expect(try edits.applyPlan(found.legs, origin: origin, destination: destination, forItem: "go", base: pack) == false)
    }

    // MARK: Terminal

    @Test func terminal_number_reads_common_spellings() {
        #expect(Airport(iata: "NRT", city: "Tokyo", terminal: "1").terminalNumber == "1")
        #expect(Airport(iata: "NRT", city: "Tokyo", terminal: "Terminal 1").terminalNumber == "1")
        #expect(Airport(iata: "NRT", city: "Tokyo", terminal: "T2").terminalNumber == "2")
        #expect(Airport(iata: "NRT", city: "Tokyo", terminal: " ").terminalNumber == nil)
        #expect(Airport(iata: "NRT", city: "Tokyo").terminalNumber == nil)
    }
}
