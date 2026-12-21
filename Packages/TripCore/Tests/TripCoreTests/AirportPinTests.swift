import Foundation
import Testing
@testable import TripCore

/// The journey from an airport starts at that airport. Terminal names repeat (Narita, Haneda and
/// Changi each have a Terminal 3; Narita, Haneda and Kansai a Terminal 2): a lookup for "SIN
/// airport terminal 3" held to Japan answered Haneda Terminal 3, and the demo trip's ride into
/// Singapore began "Walk to Haneda Airport Terminal 3".
@Suite struct AirportPinTests {
    // Where Apple's search puts the terminals (approximately).
    let hanedaT2 = JourneyCoordinate(lat: 35.5507, lon: 139.7880)
    let hanedaT3 = JourneyCoordinate(lat: 35.5446, lon: 139.7687)
    let kansaiT2 = JourneyCoordinate(lat: 34.4290, lon: 135.2260)
    let changiT3 = JourneyCoordinate(lat: 1.3554, lon: 103.9864)

    // MARK: The demo trip's Singapore landing

    @Test func demo_ride_into_singapore_starts_at_changi_and_goes_into_town() throws {
        let trip = EffectiveTrip(pack: try loadFixture())
        let day = try #require(trip.day(id: "d-0310"))
        let entry = try #require(schedule(day, in: trip).entries.first { $0.item.id == "i-sin-into-town" })
        // It starts at the airport the flight landed at ...
        guard case .airport(let airport)? = entry.origin else {
            Issue.record("expected the ride to start at the arrival airport, got \(String(describing: entry.origin))")
            return
        }
        #expect(airport.iata == "SIN" && airport.terminalNumber == "3")
        // ... which is not in Japan, so its lookup must not be held to Japan ...
        #expect(!AirportPins.isInJapan(airport, arrivalZone: trip.arrivalZone(of: airport)))
        // ... and it leads into town, not back to the airport it starts from.
        let destination = try #require(trip.destinationPlace(of: entry.item))
        #expect(destination.id != "p-changi")
        let at = try #require(destination.lat.flatMap { lat in destination.lon.map { JourneyCoordinate(lat: lat, lon: $0) } })
        #expect(!AirportPins.accepts(at, for: airport))
        #expect(JourneyRules.needsJourney(entry, in: trip))
    }

    @Test func haneda_terminal_3_never_stands_for_changi_terminal_3() {
        let changi = Airport(iata: "SIN", city: "SINGAPORE", terminal: "3")
        let answers = [
            AirportPins.Candidate(name: "Haneda Airport Terminal 3", coordinate: hanedaT3),
            AirportPins.Candidate(name: "Changi Airport Terminal 3", coordinate: changiT3),
        ]
        #expect(AirportPins.terminalPick(answers, for: changi, reference: nil) == 1)
        #expect(AirportPins.terminalPick(Array(answers.prefix(1)), for: changi, reference: nil) == nil)
        #expect(AirportPins.airportPick(Array(answers.prefix(1)), for: changi) == nil)
        #expect(changi.placeKey == "airport:SIN:t3")
    }

    @Test func a_stored_journey_from_the_wrong_airport_is_found_for_replanning() throws {
        var trip = EffectiveTrip(pack: try loadFixture())
        let hawker = try #require(trip.places["p-hawker"])
        let wrong = Journey(
            origin: JourneyStop(name: "Terminal 3", lat: hanedaT3.lat, lon: hanedaT3.lon, placeId: "airport:SIN:t3"),
            destination: JourneyStop(place: hawker), legs: [])
        let right = Journey(
            origin: JourneyStop(name: "Changi Airport Terminal 3", lat: changiT3.lat, lon: changiT3.lon, placeId: "airport:SIN:t3"),
            destination: JourneyStop(place: hawker), legs: [])
        trip.journeys["i-sin-into-town"] = wrong
        trip.journeys["i-hawker-dinner"] = right
        #expect(trip.journeysFromWrongAirport() == ["i-sin-into-town"])
    }

    // MARK: Landing at Narita T2, then into town

    /// Invented: an overnight flight from Doha lands at Narita Terminal 2; the ride into town goes
    /// to a stay in Shibuya.
    func naritaTrip() -> EffectiveTrip {
        let narita = Airport(iata: "NRT", city: "Tokyo", terminal: "T2")
        let flight = Booking(id: "bk-fl1", provider: "Test Air", status: .confirmed, details: .flight(FlightDetails(
            number: "TA 306", from: Airport(iata: "DOH", city: "Doha"), to: narita,
            scheduledDepart: t("2027-04-01T18:30", "Asia/Qatar"), scheduledArrive: t("2027-04-02T11:55"))))
        let places = [Place(id: "pl-stay", name: "Shibuya flat", lat: 35.6595, lon: 139.7005, zone: "Asia/Tokyo")]
        let items = [
            PlanItem(id: "fl", kind: .flight, title: "Fly Doha to Tokyo", bookingId: "bk-fl1",
                     timing: .fixed(start: t("2027-04-01T18:30", "Asia/Qatar"), end: t("2027-04-02T11:55"))),
            PlanItem(id: "into-town", kind: .transport, title: "Into town", placeId: "pl-stay",
                     timing: .flexible(minutes: 90, preferredStart: nil)),
        ]
        let pack = makePack(days: [
            Day(id: "d1", date: date("2027-04-01"), city: "Doha", zone: "Asia/Qatar", itemIds: ["fl"]),
            Day(id: "d2", date: date("2027-04-02"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["into-town"]),
        ], items: items, bookings: [flight], places: places)
        return EffectiveTrip(pack: pack)
    }

    @Test func narita_t2_into_town_starts_at_narita_terminal_2_never_haneda_or_kansai() throws {
        let trip = naritaTrip()
        let day = try #require(trip.day(id: "d2"))
        let entry = try #require(schedule(day, in: trip).entries.first { $0.item.id == "into-town" })
        guard case .airport(let airport)? = entry.origin else {
            Issue.record("expected the ride to start at Narita, got \(String(describing: entry.origin))")
            return
        }
        #expect(airport.iata == "NRT" && airport.terminalNumber == "2")
        #expect(AirportPins.isInJapan(airport, arrivalZone: trip.arrivalZone(of: airport)))
        #expect(JourneyRules.needsJourney(entry, in: trip))

        // What a search for "NRT airport terminal 2" might answer, wrong ones first.
        let answers = [
            AirportPins.Candidate(name: "Haneda Airport Terminal 2", coordinate: hanedaT2),
            AirportPins.Candidate(name: "Kansai International Airport Terminal 2", coordinate: kansaiT2),
            AirportPins.Candidate(name: "Narita International Airport Terminal 1",
                                  coordinate: JourneyCoordinate(lat: 35.7720, lon: 140.3929)),
            AirportPins.Candidate(name: "Narita International Airport Terminal 2",
                                  coordinate: JourneyCoordinate(lat: 35.7735, lon: 140.3863)),
        ]
        #expect(AirportPins.terminalPick(answers, for: airport, reference: nil) == 3)
        // Even with the airport's own answer as the only reference (no listed pin), Haneda and Kansai fail.
        let unlisted = Airport(iata: "", city: "Tokyo", terminal: "2")
        let naritaPin = JourneyCoordinate(lat: 35.7647, lon: 140.3864)
        #expect(AirportPins.terminalPick(answers, for: unlisted, reference: naritaPin) == 3)

        // The station by the terminal is fine; Haneda's and Kansai's are not.
        let station = JourneyCoordinate(lat: 35.7730, lon: 140.3870)  // Narita Airport Terminal 2·3
        #expect(AirportPins.accepts(station, for: airport))
        #expect(!AirportPins.accepts(hanedaT2, for: airport))
        #expect(!AirportPins.accepts(kansaiT2, for: airport))

        // A journey stored from Haneda for this landing is found again; one from Narita is kept.
        var stored = trip
        let stay = try #require(trip.places["pl-stay"])
        stored.journeys["into-town"] = Journey(
            origin: JourneyStop(name: "Haneda Airport Terminal 2", lat: hanedaT2.lat, lon: hanedaT2.lon, placeId: airport.placeKey),
            destination: JourneyStop(place: stay), legs: [])
        #expect(stored.journeysFromWrongAirport() == ["into-town"])
        stored.journeys["into-town"]?.origin = JourneyStop(
            name: "Narita International Airport Terminal 2", lat: 35.7735, lon: 140.3863, placeId: airport.placeKey)
        #expect(stored.journeysFromWrongAirport().isEmpty)
    }

    // MARK: The demo trip has the steps the debug screenshots open

    /// `-TravaloScreenshot landingDetail` needs a landing step and `timeNotSetDetail` a plan whose
    /// time is not set. The demo's overnight flight into Haneda has a pack "Arrive" item (so no
    /// landing row), and no plan was marked `timeNotSet`; both screens fell back to the day sheet.
    @Test func demo_trip_has_a_landing_step_and_a_time_not_set_step() throws {
        let trip = EffectiveTrip(pack: try loadFixture())
        let steps = trip.days.flatMap { DaySteps.steps(for: schedule($0, in: trip), in: trip) }
        let landing = try #require(steps.first { if case .landing = $0.kind { return true } else { return false } })
        #expect(landing.entry?.landingBookingId == "b-flight-home")
        let untimed = try #require(steps.first { $0.entry?.isTimeNotSet == true })
        #expect(untimed.entry?.item.id == "i-train-back")
        if case .item = untimed.kind {} else { Issue.record("expected an item step, got \(untimed.kind)") }
    }

    // MARK: Names

    @Test func terminal_names_say_which_terminal() {
        #expect(AirportPins.namesTerminal("Narita International Airport Terminal 2", "2"))
        #expect(AirportPins.namesTerminal("Narita Airport Terminal 2·3", "3"))
        #expect(AirportPins.namesTerminal("Narita Airport Terminal 2·3", "2"))
        #expect(AirportPins.namesTerminal("成田空港第２ターミナル", "2"))
        #expect(AirportPins.namesTerminal("羽田空港第3ターミナル", "3"))
        #expect(AirportPins.namesTerminal("Changi T3", "3"))
        #expect(!AirportPins.namesTerminal("Haneda Airport Terminal 3", "2"))
        #expect(!AirportPins.namesTerminal("Terminal 21", "2"))
        #expect(!AirportPins.namesTerminal("Narita International Airport", "1"))
    }

    @Test func japan_is_decided_by_the_airport_not_by_the_app() {
        #expect(AirportPins.isInJapan(Airport(iata: "KIX", city: "Osaka"), arrivalZone: nil))
        #expect(!AirportPins.isInJapan(Airport(iata: "DOH", city: "Doha"), arrivalZone: "Asia/Tokyo"))
        #expect(AirportPins.isInJapan(Airport(iata: "XYZ", city: "Somewhere"), arrivalZone: "Asia/Tokyo"))
        #expect(!AirportPins.isInJapan(Airport(iata: "XYZ", city: "Somewhere"), arrivalZone: "Asia/Singapore"))
        // An unlisted airport outside Japan never takes an answer in Japan.
        let unlisted = Airport(iata: "XYZ", city: "Somewhere", terminal: "3")
        #expect(!AirportPins.accepts(hanedaT3, for: unlisted, arrivalZone: "Asia/Singapore"))
        #expect(AirportPins.accepts(changiT3, for: unlisted, arrivalZone: "Asia/Singapore"))
    }
}
