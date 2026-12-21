import Foundation
import Testing
@testable import TripCore

/// Invented: a landing day as an extraction describes it. An overnight flight from a
/// UTC+3 hub lands in Tokyo at 11:55; the itinerary repeats the landing ("Arrive ... 11:55"),
/// adds an untimed "Transfer" and the stay's "Check in" at 15:00. Stored by an older build, the
/// day read: landing, "Arrive", "Transfer", "Check in", then "Go to <stay>" with no journey,
/// because "Go to" came from the check-in line's address (no coordinates) instead of the airport.
@Suite struct ArrivalDayTests {
    static let hubZone = "Asia/Riyadh"
    let airport = Airport(iata: "NRT", city: "Tokyo")
    let places = [
        Place(id: "pl-airport", name: "Tokyo Narita (NRT)", zone: "Asia/Tokyo"),
        Place(id: "pl-address", name: "1-2-3 Example-cho, Example Ward", zone: "Asia/Tokyo"),
        Place(id: "pl-stay", name: "Test flat", lat: 35.6530, lon: 139.5465, zone: "Asia/Tokyo"),
    ]

    var flight: Booking {
        Booking(id: "bk-fl", provider: "Test Air", status: .waitlisted, details: .flight(FlightDetails(
            number: "TA 100", from: Airport(iata: "HUB", city: "Hub"), to: airport,
            scheduledDepart: t("2026-11-20T19:50", Self.hubZone), scheduledArrive: t("2026-11-21T11:55"))))
    }

    var stay: Booking {
        Booking(id: "bk-stay", provider: "Test Stay", status: .confirmed, details: .stay(StayDetails(
            name: "Test flat", address: "1-2-3 Example-cho, Example Ward", checkIn: t("2026-11-21T15:00"),
            checkOut: t("2026-11-25T11:00"))))
    }

    var base: Pack {
        makePack(days: [
            Day(id: "d-2026-11-20", date: date("2026-11-20"), city: "Home", zone: Self.hubZone),
            Day(id: "d-2026-11-21", date: date("2026-11-21"), city: "Tokyo", zone: "Asia/Tokyo"),
            Day(id: "d-2026-11-22", date: date("2026-11-22"), city: "Tokyo", zone: "Asia/Tokyo"),
        ], items: [], places: places)
    }

    func line(_ id: String, _ title: String, kind: ItemKind, place: String? = nil, timing: Timing,
              timeNotSet: Bool? = nil) -> PlanItem {
        PlanItem(id: id, kind: kind, title: title, placeId: place, timing: timing, timeNotSet: timeNotSet)
    }

    /// The stored overlay: what an older build saved for this extraction.
    func storedEdits(transferUntimed: Bool = false) throws -> Edits {
        var edits = Edits()
        let base = base
        try edits.addBooking(flight, base: base)
        try edits.addBooking(stay, base: base)
        try edits.addItem(PlanItem(id: "owner-fl", kind: .flight, title: "TA 100", bookingId: "bk-fl",
                                   timing: .fixed(start: flight.anchors[0].time, end: t("2026-11-21T11:55"))),
                          toDay: "d-2026-11-20", base: base)
        let day = "d-2026-11-21"
        try edits.addItem(line("owner-arrive", "Arrive Narita (NRT) on TA100", kind: .flight, place: "pl-airport",
                               timing: .fixed(start: t("2026-11-21T11:55"), end: nil)), toDay: day, base: base)
        try edits.addItem(line("owner-transfer", "Transfer to the city", kind: .transport,
                               timing: transferUntimed ? UntimedPlans.timing : .flexible(minutes: 60, preferredStart: nil),
                               timeNotSet: transferUntimed ? true : nil), toDay: day, base: base)
        try edits.addItem(line("owner-checkin", "Check in, Test flat", kind: .stay, place: "pl-address",
                               timing: .fixed(start: t("2026-11-21T15:00"), end: nil)), toDay: day, base: base)
        try edits.addItem(PlanItem(id: "owner-goto", kind: .stay, title: "Go to Test flat", placeId: "pl-stay",
                                   bookingId: "bk-stay", timing: UntimedPlans.timing, stayRole: .goTo),
                          toDay: day, base: base)
        try edits.addItem(line("owner-walk", "Evening walk", kind: .plan,
                               timing: .flexible(minutes: 60, preferredStart: nil)), toDay: day, base: base)
        return edits
    }

    func arrivalDay(_ edits: Edits) -> (EffectiveTrip, DaySchedule) {
        let trip = apply(edits, to: base)
        return (trip, schedule(trip.day(id: "d-2026-11-21")!, in: trip))
    }

    let landingId = LandingRow.itemId(forBooking: "bk-fl")

    // MARK: Reproduction

    @Test func stored_day_puts_go_to_after_check_in_with_nowhere_to_plan_from() throws {
        let (trip, plan) = arrivalDay(try storedEdits())
        #expect(plan.entries.map(\.item.id) == [landingId, "owner-arrive", "owner-transfer", "owner-checkin", "owner-goto", "owner-walk"])
        let goTo = try #require(plan.entries.first { $0.item.id == "owner-goto" })
        // The traveller "comes from" the check-in line's address, which has no coordinates ...
        #expect(goTo.origin == .place("pl-address"))
        // ... so no journey is ever planned for "Go to".
        #expect(!JourneyRules.needsJourney(goTo, in: trip))
    }

    @Test func landing_line_read_in_the_departure_zone_did_not_fold() {
        // The import read the printed 11:55 in the zone of the flight's first time (departure).
        let asDeparture = LocalTime(day: date("2026-11-21"), hour: 11, minute: 55, zone: Self.hubZone)!
        #expect(!ItineraryFolding.belongs(asDeparture, to: flight))
        // Read in the zone of the time on that day (the landing), it is the landing itself.
        let read = ItineraryFolding.time(day: date("2026-11-21"), hour: 11, minute: 55,
                                         title: "Arrive Narita (NRT) on TA100", kind: "flight", in: flight)
        #expect(read == t("2026-11-21T11:55"))
        // A take-off line is still read where the flight leaves.
        #expect(ItineraryFolding.time(day: date("2026-11-20"), hour: 19, minute: 50, title: "Depart", kind: "flight",
                                      in: flight) == t("2026-11-20T19:50", Self.hubZone))
        #expect(ItineraryFolding.time(day: date("2026-11-21"), hour: 18, minute: 0, title: "Dinner", kind: "plan",
                                      in: flight) == nil)
    }

    // MARK: The fix

    @Test(arguments: [false, true])
    func folding_leaves_the_landing_then_one_journey_from_the_airport(transferUntimed: Bool) throws {
        var edits = try storedEdits(transferUntimed: transferUntimed)
        let changed = edits.foldItineraryLines(base: base)
        #expect(changed)
        let (trip, plan) = arrivalDay(edits)
        #expect(plan.entries.map(\.item.id) == [landingId, "owner-goto", "owner-walk"])

        let goTo = plan.entries[1]
        #expect(goTo.origin == .airport(airport))
        #expect(JourneyRules.needsJourney(goTo, in: trip))
        // Planned for the landing plus the arrival buffer (immigration, baggage): 13:05.
        #expect(JourneyRules.transitDeparture(start: goTo.start.instant, fromAirport: true) == t("2026-11-21T13:05").instant)

        // Nothing is lost: the lines are steps of the bookings they describe.
        #expect(trip.bookings["bk-fl"]?.steps.map(\.title) == ["Arrive Narita (NRT) on TA100"])
        #expect(trip.bookings["bk-fl"]?.steps.first?.time == t("2026-11-21T11:55"))
        let staySteps = try #require(trip.bookings["bk-stay"]?.steps)
        #expect(Set(staySteps.map(\.title)) == ["Check in, Test flat", "Transfer to the city"])
        #expect(staySteps.first { $0.title.hasPrefix("Check in") }?.time == t("2026-11-21T15:00"))

        // A second run changes nothing.
        let once = edits
        let again = edits.foldItineraryLines(base: base)
        #expect(!again)
        #expect(edits == once)
    }

    @Test func a_journey_planned_from_the_old_origin_is_planned_again_unless_the_person_touched_it() throws {
        let stale = Journey(
            origin: JourneyStop(name: "1-2-3 Example-cho", placeId: "pl-address"),
            destination: JourneyStop(name: "Test flat", lat: 35.6530, lon: 139.5465, placeId: "pl-stay"),
            legs: [JourneyLeg(id: "owner-goto#1", kind: .walk, source: .mapkit)],
            check: JourneyCheck(findings: [RouteFinding(code: RouteFindingCode.noRoute, severity: .warning,
                                                        message: "No route", fix: "Taxi")], retriedNoRoute: true))
        var untouched = try storedEdits()
        untouched.journeys["owner-goto"] = stale
        untouched.foldItineraryLines(base: base)
        #expect(untouched.journeys["owner-goto"] == nil)

        var owned = try storedEdits()
        var mine = stale
        mine.legs[0].source = .owner
        owned.journeys["owner-goto"] = mine
        owned.foldItineraryLines(base: base)
        #expect(owned.journeys["owner-goto"] == mine)

        var started = try storedEdits()
        var going = stale
        going.legs[0].status = .active
        started.journeys["owner-goto"] = going
        started.foldItineraryLines(base: base)
        #expect(started.journeys["owner-goto"] == going)
    }

    @Test func a_second_record_of_the_same_flight_does_not_stop_the_transfer_folding() throws {
        var edits = try storedEdits(transferUntimed: true)
        var copy = flight
        copy.id = "bk-fl-2"
        try edits.addBooking(copy, base: base)
        try edits.addItem(PlanItem(id: "owner-fl-2", kind: .flight, title: "TA 0100", bookingId: "bk-fl-2",
                                   timing: .fixed(start: flight.anchors[0].time, end: t("2026-11-21T11:55"))),
                          toDay: "d-2026-11-20", base: base)
        edits.foldItineraryLines(base: base)
        let trip = apply(edits, to: base)
        #expect(trip.items["owner-transfer"] == nil && trip.items["owner-arrive"] == nil && trip.items["owner-checkin"] == nil)
        let plan = schedule(trip.day(id: "d-2026-11-21")!, in: trip)
        #expect(plan.entries.first { $0.item.id == "owner-goto" }?.origin == .airport(airport))
    }

    @Test func a_check_out_booked_while_in_the_air_goes_to_the_stay_not_the_flight() throws {
        // Leaves just after midnight, while the stay's booked check-out is 11:00 that morning.
        let home = Booking(id: "bk-home", provider: "Test Air", status: .confirmed, details: .flight(FlightDetails(
            number: "TA 813", from: airport, to: Airport(iata: "HUB", city: "Hub"),
            scheduledDepart: t("2026-11-22T00:25"), scheduledArrive: t("2026-11-22T07:05", Self.hubZone))))
        let lastStay = Booking(id: "bk-last", provider: "Test Stay", status: .confirmed, details: .stay(StayDetails(
            name: "Last flat", address: "x", checkIn: t("2026-11-20T15:00"), checkOut: t("2026-11-22T11:00"))))
        #expect(ItineraryFolding.belongs(t("2026-11-22T11:00"), to: home))
        var edits = Edits()
        try edits.addBooking(home, base: base)
        try edits.addBooking(lastStay, base: base)
        try edits.addItem(line("owner-out", "Check out, Last flat (booked checkout)", kind: .stay,
                               timing: .fixed(start: t("2026-11-22T11:00"), end: nil)), toDay: "d-2026-11-22", base: base)
        edits.foldItineraryLines(base: base)
        let trip = apply(edits, to: base)
        #expect(trip.bookings["bk-last"]?.steps.map(\.title) == ["Check out, Last flat (booked checkout)"])
        #expect(trip.bookings["bk-home"]?.steps.isEmpty == true)
    }

    // MARK: What does not fold

    @Test func a_train_still_to_book_on_another_day_stays_a_plan() throws {
        var edits = try storedEdits()
        try edits.addItem(line("owner-train", "Train Tokyo to Osaka", kind: .transport, timing: UntimedPlans.timing,
                               timeNotSet: true), toDay: "d-2026-11-22", base: base)
        edits.foldItineraryLines(base: base)
        #expect(apply(edits, to: base).items["owner-train"] != nil)
    }

    @Test func a_ride_after_something_timed_is_not_the_airport_transfer() throws {
        var edits = Edits()
        let base = base
        try edits.addBooking(flight, base: base)
        try edits.addBooking(stay, base: base)
        try edits.addItem(PlanItem(id: "owner-fl", kind: .flight, title: "TA 100", bookingId: "bk-fl",
                                   timing: .fixed(start: flight.anchors[0].time, end: t("2026-11-21T11:55"))),
                          toDay: "d-2026-11-20", base: base)
        let day = "d-2026-11-21"
        try edits.addItem(line("owner-lunch", "Lunch", kind: .plan, timing: .fixed(start: t("2026-11-21T13:00"), end: nil)),
                          toDay: day, base: base)
        try edits.addItem(line("owner-bus", "Bus to the city", kind: .transport, timing: UntimedPlans.timing, timeNotSet: true),
                          toDay: day, base: base)
        try edits.addItem(PlanItem(id: "owner-goto", kind: .stay, title: "Go to Test flat", placeId: "pl-stay",
                                   bookingId: "bk-stay", timing: UntimedPlans.timing, stayRole: .goTo),
                          toDay: day, base: base)
        let changed = edits.foldItineraryLines(base: base)
        #expect(!changed)
        #expect(apply(edits, to: base).items["owner-bus"] != nil)
    }

    @Test func only_the_lines_an_import_added_may_fold() throws {
        var edits = try storedEdits()
        let changed = edits.foldItineraryLines(base: base, only: ["owner-checkin"])
        #expect(changed)
        let trip = apply(edits, to: base)
        #expect(trip.items["owner-checkin"] == nil)
        #expect(trip.items["owner-arrive"] != nil && trip.items["owner-transfer"] != nil)
    }

    @Test func stay_lines_need_the_stay_moment_and_its_words() {
        #expect(ItineraryFolding.isStayLine(t("2026-11-21T15:00"), title: "Check in, Test flat", kind: "stay", of: stay))
        #expect(ItineraryFolding.isStayLine(t("2026-11-21T15:00"), title: "Check-in", kind: "plan", of: stay))
        #expect(ItineraryFolding.isStayLine(t("2026-11-25T11:00"), title: "Check out, Test flat", kind: "stay", of: stay))
        // The wrong moment, a line that says nothing of the stay, or the other end of the stay.
        #expect(!ItineraryFolding.isStayLine(t("2026-11-21T16:00"), title: "Check in", kind: "stay", of: stay))
        #expect(!ItineraryFolding.isStayLine(t("2026-11-21T15:00"), title: "Visit a shrine", kind: "plan", of: stay))
        #expect(!ItineraryFolding.isStayLine(t("2026-11-21T15:00"), title: "Check out", kind: "stay", of: stay))
        #expect(!ItineraryFolding.isStayLine(t("2026-11-21T15:00"), title: "Check in", kind: "stay", of: flight))
        // A stay's span is never a reason to fold.
        #expect(!ItineraryFolding.belongs(t("2026-11-22T10:00"), to: stay))
    }
}
