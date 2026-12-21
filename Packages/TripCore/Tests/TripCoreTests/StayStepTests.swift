import Foundation
import Testing
@testable import TripCore

/// Stays are places, not appointments: made-up trip, three days in Tokyo after an overnight flight.
@Suite struct StayStepTests {
    let days = [
        Day(id: "d-0401", date: date("2030-04-01"), city: "Home", zone: "Asia/Tokyo"),
        Day(id: "d-0402", date: date("2030-04-02"), city: "Tokyo", zone: "Asia/Tokyo"),
        Day(id: "d-0403", date: date("2030-04-03"), city: "Tokyo", zone: "Asia/Tokyo"),
        Day(id: "d-0404", date: date("2030-04-04"), city: "Tokyo", zone: "Asia/Tokyo"),
        Day(id: "d-0405", date: date("2030-04-05"), city: "Tokyo", zone: "Asia/Tokyo"),
    ]
    let flight = Booking(
        id: "bk-fl", provider: "Test Air", status: .confirmed,
        details: .flight(FlightDetails(
            number: "TA 9", from: Airport(iata: "AAA", city: "Alpha"), to: Airport(iata: "BBB", city: "Beta"),
            scheduledDepart: t("2030-04-01T22:00"), scheduledArrive: t("2030-04-02T11:00"))))
    let stayA = Booking(
        id: "bk-a", provider: "Rooms", status: .confirmed,
        details: .stay(StayDetails(
            name: "Flat A", address: "1-2-3 Testcho, Sample Ward, Tokyo",
            checkIn: t("2030-04-02T15:00"), checkOut: t("2030-04-04T11:00"))))
    let stayB = Booking(
        id: "bk-b", provider: "Rooms", status: .confirmed,
        details: .stay(StayDetails(
            name: "Flat B", address: "Sample Ward, Tokyo",
            checkIn: t("2030-04-04T16:00"), checkOut: t("2030-04-05T11:00"))))

    /// An overlay the way an older build imported it: fixed check-in and check-out items.
    func oldStyle() throws -> (Pack, Edits) {
        let pack = makePack(days: days, items: [], places: [])
        var edits = Edits()
        for booking in [flight, stayA, stayB] { try edits.addBooking(booking, base: pack) }
        try edits.addItem(PlanItem(id: "owner-fl", kind: .flight, title: "TA 9 · AAA to BBB", bookingId: "bk-fl",
                                   timing: .fixed(start: t("2030-04-01T22:00"), end: t("2030-04-02T11:00"))),
                          toDay: "d-0401", base: pack)
        try edits.addItem(PlanItem(id: "owner-in-a", kind: .stay, title: "Check in · Flat A", bookingId: "bk-a",
                                   timing: .fixed(start: t("2030-04-02T15:00"), end: nil)), toDay: "d-0402", base: pack)
        try edits.addItem(PlanItem(id: "owner-in-b", kind: .stay, title: "Check in · Flat B", bookingId: "bk-b",
                                   timing: .fixed(start: t("2030-04-04T16:00"), end: nil)), toDay: "d-0404", base: pack)
        // A timed plan on the changeover day, added after the check-in, and the check-out last.
        try edits.addItem(fixed("owner-lunch", "2030-04-04T13:00", "2030-04-04T14:00"), toDay: "d-0404", base: pack)
        try edits.addItem(PlanItem(id: "owner-out-a", kind: .stay, title: "Check out · Flat A", bookingId: "bk-a",
                                   timing: .fixed(start: t("2030-04-04T11:00"), end: nil)), toDay: "d-0404", base: pack)
        try edits.addItem(PlanItem(id: "owner-out-b", kind: .stay, title: "Check out · Flat B", bookingId: "bk-b",
                                   timing: .fixed(start: t("2030-04-05T11:00"), end: nil)), toDay: "d-0405", base: pack)
        return (pack, edits)
    }

    func migrated() throws -> (Pack, Edits, EffectiveTrip) {
        var (pack, edits) = try oldStyle()
        #expect(migrateStaySteps(base: &pack, edits: &edits))
        return (pack, edits, apply(edits, to: pack))
    }

    // MARK: Migration

    @Test func migrationTurnsCheckInAndOutIntoUntimedSteps() throws {
        let (pack, edits, trip) = try migrated()

        let goTo = try #require(trip.items["owner-in-a"])
        #expect(goTo.title == "Go to Flat A")
        #expect(goTo.stayRole == .goTo)
        #expect(goTo.timing == .flexible(minutes: 0, preferredStart: nil))
        #expect(goTo.bookingId == "bk-a")
        let leave = try #require(trip.items["owner-out-a"])
        #expect(leave.title == "Leave Flat A")
        #expect(leave.stayRole == .leave)
        #expect(!trip.isBookingFixed(goTo) && !trip.isBookingFixed(leave))

        // Each stay has a place named after it, with its address, shared by both steps.
        let place = try #require(trip.stayPlace(forBooking: "bk-a"))
        #expect(place.id == StaySteps.placeId(forBooking: "bk-a"))
        #expect(place.name == "Flat A")
        #expect(place.address == "1-2-3 Testcho, Sample Ward, Tokyo")
        #expect(!place.hasCoordinates)
        #expect(leave.placeId == place.id)
        #expect(pack.places.count == 2)

        // Days: "Go to" after the last timed item, "Leave" first.
        #expect(trip.day(id: "d-0402")?.itemIds == ["owner-in-a"])
        #expect(trip.day(id: "d-0404")?.itemIds == ["owner-out-a", "owner-lunch", "owner-in-b"])
        #expect(trip.day(id: "d-0405")?.itemIds == ["owner-out-b"])

        // The bookings keep their check-in and check-out times as information.
        guard case .stay(let stay)? = trip.bookings["bk-a"]?.details else { Issue.record("no stay"); return }
        #expect(stay.checkIn == t("2030-04-02T15:00"))
        #expect(stay.checkOut == t("2030-04-04T11:00"))
        #expect(edits.addedBookings.count == 3)
    }

    @Test func migrationRunsOnce() throws {
        var (pack, edits, _) = try migrated()
        let before = (pack, edits)
        #expect(!migrateStaySteps(base: &pack, edits: &edits))
        #expect(pack == before.0)
        #expect(edits == before.1)
    }

    @Test func ownerEditsStillWorkOnStaySteps() throws {
        let (pack, migratedEdits, _) = try migrated()
        var edits = migratedEdits
        try edits.reorderItem("owner-in-b", toIndex: 0, base: pack)
        #expect(apply(edits, to: pack).day(id: "d-0404")?.itemIds.first == "owner-in-b")
        try edits.renameStay("Aunt's flat", ofBooking: "bk-a")
        #expect(apply(edits, to: pack).items["owner-in-a"]?.title == "Go to Aunt's flat")
        #expect(apply(edits, to: pack).items["owner-out-a"]?.title == "Leave Aunt's flat")
        try edits.deleteItem("owner-out-b", base: pack)
        #expect(apply(edits, to: pack).items["owner-out-b"] == nil)
    }

    // MARK: Scheduler

    @Test func goToIsAnUntimedStepRightAfterTheLanding() throws {
        let (_, _, trip) = try migrated()
        let arrival = schedule(try #require(trip.day(id: "d-0402")), in: trip)
        // The flight's landing is the day's first row; "Go to" follows it.
        #expect(arrival.entries.first?.isLanding == true)
        let goTo = try #require(arrival.entries.dropFirst().first)
        #expect(goTo.isUntimed)
        #expect(goTo.stayRole == .goTo)
        #expect(!goTo.isFixed)
        // The overnight flight holds the morning: the step comes up when it lands, at the airport.
        #expect(goTo.start == t("2030-04-02T11:00"))
        #expect(goTo.origin == .airport(Airport(iata: "BBB", city: "Beta")))
        #expect(goTo.leaveBy == nil)
        #expect(goTo.conflict == nil)
        // Nothing is "free" while still in the air.
        #expect(arrival.freeBlocks.first?.start == t("2030-04-02T11:00"))
    }

    @Test func checkInAndCheckOutTimesCauseNoWarningsOrReminders() throws {
        // Old-style fixed items, read without migration: the check-in at 13:30 falls inside a
        // fixed plan and the check-out ten minutes before another one. Neither is flagged.
        let stay = stayBooking("s", checkIn: "2030-05-01T13:30", checkOut: "2030-05-02T10:00")
        let days = [
            Day(id: "d1", date: date("2030-05-01"), city: "X", zone: "Asia/Tokyo", itemIds: ["museum", "in"]),
            Day(id: "d2", date: date("2030-05-02"), city: "X", zone: "Asia/Tokyo", itemIds: ["out", "tour"]),
        ]
        let items = [
            fixed("museum", "2030-05-01T12:00", "2030-05-01T15:00", place: "B"),
            fixed("in", "2030-05-01T13:30", place: "A", booking: "s", kind: .stay),
            fixed("out", "2030-05-02T10:00", place: "A", booking: "s", kind: .stay),
            fixed("tour", "2030-05-02T10:05", "2030-05-02T12:00", place: "FAR"),
        ]
        let trip = EffectiveTrip(pack: makePack(days: days, items: items, bookings: [stay]))
        for day in trip.days {
            #expect(schedule(day, in: trip).entries.allSatisfy { $0.conflict == nil }, "conflict on \(day.id)")
        }
        let entries = schedule(trip.days[0], in: trip).entries
        #expect(entries[1].isUntimed && entries[1].stayRole == .goTo)
        #expect(entries[1].start == t("2030-05-01T15:00"))  // when the museum ends, not 13:30
        #expect(schedule(trip.days[1], in: trip).entries[0].stayRole == .leave)

        let reminders = notifications(for: trip, now: t("2030-04-30T00:00").instant)
        #expect(!reminders.contains { $0.itemId == "in" || $0.itemId == "out" || $0.bookingId == "s" })
        #expect(reminders.contains { $0.id == "tour.leaveNow" })
    }

    // MARK: Now engine

    @Test func goToIsNextOnceTheFlightHasLanded() throws {
        let (_, _, trip) = try migrated()

        // In the air: the flight is under way and landing is next, counting down to 11:00. Going
        // to the flat comes after it.
        let flying = try #require(timeline(trip: trip, now: t("2030-04-02T03:00").instant).first)
        #expect(flying.current?.id == "owner-fl")
        #expect(flying.next?.id == LandingRow.itemId(forBooking: "bk-fl"))
        #expect(flying.countdown == .end && flying.countdownTarget == t("2030-04-02T11:00").instant)

        // Landed at 11:00; at 12:30 the flat is still next: "Next", no leave-by, no countdown.
        let landed = try #require(timeline(trip: trip, now: t("2030-04-02T12:30").instant).first)
        #expect(landed.current == nil)
        #expect(landed.next?.id == "owner-in-a")
        #expect(landed.next?.isUntimed == true)
        #expect(landed.next?.stayRole == .goTo)
        #expect(landed.next?.origin == .airport(Airport(iata: "BBB", city: "Beta")))
        #expect(landed.phase == .free)
        #expect(landed.leaveBy == nil)
        #expect(landed.countdown == nil)
        #expect(landed.countdownTarget == nil)
        #expect(landed.nextConfirmed == true)

        // Still next late in the evening; gone by the next morning.
        let evening = timeline(trip: trip, now: t("2030-04-02T23:00").instant).first
        #expect(evening?.next?.id == "owner-in-a")
        let morning = timeline(trip: trip, now: t("2030-04-03T05:00").instant).first
        #expect(morning?.next?.id != "owner-in-a")
    }

    @Test func goToFollowsTheLastTimedItemOfTheArrivalDay() throws {
        let (pack, migratedEdits, _) = try migrated()
        var edits = migratedEdits
        // A dinner booked on the arrival day: the flat goes after it and comes up when it ends.
        try edits.addItem(fixed("owner-dinner", "2030-04-02T19:00", "2030-04-02T21:00", place: "B"),
                          toDay: "d-0402", at: 0, base: pack)
        try edits.placeStayStep("owner-in-a", base: pack)
        let trip = apply(edits, to: pack)
        #expect(trip.day(id: "d-0402")?.itemIds == ["owner-dinner", "owner-in-a"])
        let states = timeline(trip: trip, now: t("2030-04-02T12:00").instant)
        #expect(states.state(at: t("2030-04-02T12:00").instant)?.next?.id == "owner-dinner")
        let after = try #require(states.state(at: t("2030-04-02T21:30").instant))
        #expect(after.next?.id == "owner-in-a")
        #expect(after.next?.origin == .place("B"))
        #expect(after.countdown == nil)
    }

    @Test func leaveStepsNeverShowOnTheNowCard() throws {
        let (_, _, trip) = try migrated()
        let states = timeline(trip: trip, now: t("2030-04-01T00:00").instant)
        #expect(!states.contains { $0.next?.stayRole == .leave || $0.current?.stayRole == .leave })
        // The changeover day: going to the second flat comes after the timed lunch.
        let changeover = try #require(states.state(at: t("2030-04-04T14:30").instant))
        #expect(changeover.next?.id == "owner-in-b")
    }

    // MARK: Building steps for a new import

    @Test func newStayStepsAreUntimedOnTheirDays() throws {
        guard case .stay(let stay) = stayA.details else { Issue.record("no stay"); return }
        let steps = StaySteps.items(for: "bk-a", stay: stay, placeId: "pl-a", goToId: "g", leaveId: "l")
        #expect(steps.map(\.item.stayRole) == [.goTo, .leave])
        #expect(steps.map(\.day) == [date("2030-04-02"), date("2030-04-04")])
        #expect(steps.allSatisfy { $0.item.timing == .flexible(minutes: 0, preferredStart: nil) && $0.item.placeId == "pl-a" })
        #expect(steps.map(\.item.title) == ["Go to Flat A", "Leave Flat A"])
    }

    @Test func roleAndApproximateRoundTripThroughJSON() throws {
        let item = PlanItem(id: "x", kind: .stay, title: "Go to X", timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo)
        let decoded = try JSONDecoder().decode(PlanItem.self, from: JSONEncoder().encode(item))
        #expect(decoded == item)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fixed("y", "2030-01-01T10:00"))) as? [String: Any]
        #expect(plain?["stayRole"] == nil)

        let place = Place(id: "p", name: "P", lat: 35, lon: 139, zone: "Asia/Tokyo", isApproximate: true)
        #expect(try JSONDecoder().decode(Place.self, from: JSONEncoder().encode(place)) == place)
        let exact = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Place(id: "q", name: "Q", zone: "Asia/Tokyo"))) as? [String: Any]
        #expect(exact?["approximate"] == nil)
    }
}
