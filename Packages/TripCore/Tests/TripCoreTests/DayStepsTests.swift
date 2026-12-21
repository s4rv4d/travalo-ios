import Foundation
import Testing
@testable import TripCore

/// The day as steps on one line, item step statuses, journey timing and stops along a ride.
@Suite struct DayStepsTests {
    let origin = JourneyStop(name: "Origin", lat: 35.0, lon: 135.0, placeId: "A")
    let far = JourneyStop(name: "Far", lat: 35.2, lon: 135.0, placeId: "FAR")
    let stationA = JourneyStop(name: "Alpha Station", lat: 35.002, lon: 135.0, isStation: true)
    let stationB = JourneyStop(name: "Beta Station", lat: 35.198, lon: 135.0, isStation: true)

    let day = Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo",
                  itemIds: ["start", "go", "late"])
    var pack: Pack {
        makePack(days: [day], items: [
            fixed("start", "2027-05-01T09:00", "2027-05-01T10:00", place: "A"),
            fixed("go", "2027-05-01T12:00", "2027-05-01T13:00", place: "FAR"),
            fixed("late", "2027-05-01T18:00", "2027-05-01T19:00", place: "FAR"),
        ])
    }

    func journey(_ legs: [JourneyLeg]) -> Journey {
        Journey(origin: origin, destination: far, legs: legs)
    }

    func ride(_ id: String, from: JourneyStop, to: JourneyStop, departs: String? = nil, arrives: String? = nil,
              status: JourneyLegStatus = .upcoming) -> JourneyLeg {
        JourneyLeg(id: id, kind: .ride, status: status, source: .router, from: from, to: to, line: "L",
                   departs: departs.map { t($0) }, arrives: arrives.map { t($0) })
    }

    func walk(_ id: String, minutes: Int, status: JourneyLegStatus = .upcoming) -> JourneyLeg {
        JourneyLeg(id: id, kind: .walk, status: status, source: .router, from: origin, to: stationA, minutes: minutes)
    }

    func steps(_ edits: Edits) -> (EffectiveTrip, [DayStep]) {
        let trip = apply(edits, to: pack)
        return (trip, DaySteps.steps(for: schedule(trip.days[0], in: trip), in: trip))
    }

    // MARK: Steps

    @Test func journeyBecomesLegsThenArrivalAndChangesGetATransfer() throws {
        var edits = Edits()
        let middle = JourneyStop(name: "Middle", lat: 35.1, lon: 135.0, isStation: true)
        try edits.setJourney(journey([
            walk("go#1", minutes: 5),
            ride("go#2", from: stationA, to: middle),
            ride("go#3", from: middle, to: stationB),
            walk("go#4", minutes: 8),
        ]), forItem: "go", base: pack)
        let (_, list) = steps(edits)
        #expect(list.map(\.id) == ["start", "free:2027-05-01T10:00", "go#1", "go#2", "transfer:go#3", "go#3", "go#4",
                                   "arrival:go", "free:2027-05-01T13:00", "late", "free:2027-05-01T19:00"])
        #expect(list[4].kind == .transfer(at: "Middle", itemId: "go"))
        #expect(list[2].itemId == "go" && list[7].itemId == "go" && list[1].itemId == nil)
        #expect(list.filter(\.isStartable).map(\.id) == ["start", "go#1", "go#2", "go#3", "go#4", "late"])
        // Two levels: the journey's legs and transfer sit under the item they lead to.
        let groups = DaySteps.groups(list)
        #expect(groups.map(\.id) == ["start", "free:2027-05-01T10:00", "arrival:go", "free:2027-05-01T13:00", "late",
                                      "free:2027-05-01T19:00"])
        #expect(groups[2].children.map(\.id) == ["go#1", "go#2", "transfer:go#3", "go#3", "go#4"])
        #expect(groups[2].legs.map(\.id) == ["go#1", "go#2", "go#3", "go#4"])
        #expect(groups[0].children.isEmpty)
        if case .leg(let leg, let itemId, let index) = list[5].kind {
            #expect(leg.id == "go#3" && itemId == "go" && index == 2)
        } else {
            Issue.record("expected a leg")
        }
    }

    @Test func arrivalIsDoneWhenEveryLegIs() throws {
        var edits = Edits()
        try edits.setJourney(journey([walk("go#1", minutes: 5, status: .done), walk("go#2", minutes: 5)]),
                             forItem: "go", base: pack)
        var (trip, list) = steps(edits)
        let arrival = try #require(list.first { $0.id == "arrival:go" })
        #expect(arrival.status(in: trip) == .upcoming)
        _ = try edits.markLegDone("go#2", ofItem: "go")
        (trip, list) = steps(edits)
        #expect(list.first { $0.id == "arrival:go" }?.status(in: trip) == .done)
        // A done leg can be opened again.
        var reopened = edits
        try reopened.reopenLeg("go#2", ofItem: "go")
        #expect(reopened.journeys["go"]?.legs[1].status == .upcoming)
        #expect(throws: EditError.self) { try reopened.reopenLeg("nope", ofItem: "go") }
        // The next step to offer after the walk skips the arrival and the free time.
        #expect(DaySteps.nextStartable(after: "go#2", in: list, trip: trip)?.id == "late")
    }

    @Test func landingIsItsOwnStep() throws {
        let flight = flightBooking("bk-fl", status: .confirmed, depart: "2027-04-30T22:00", arrive: "2027-05-01T08:00")
        let days = [
            Day(id: "d0", date: date("2027-04-30"), city: "Home", zone: "Asia/Tokyo", itemIds: ["fl"]),
            Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo", itemIds: ["start"]),
        ]
        let items = [
            PlanItem(id: "fl", kind: .flight, title: "TA 1", bookingId: "bk-fl",
                     timing: .fixed(start: t("2027-04-30T22:00"), end: t("2027-05-01T08:00"))),
            fixed("start", "2027-05-01T09:00", "2027-05-01T10:00", place: "A"),
        ]
        let trip = EffectiveTrip(pack: makePack(days: days, items: items, bookings: [flight]))
        let list = DaySteps.steps(for: schedule(trip.days[1], in: trip), in: trip)
        #expect(list.first?.kind == .landing)
        #expect(list.first?.id == LandingRow.itemId(forBooking: "bk-fl"))
    }

    // MARK: The short list (small sheet)

    /// Invented: a landing day: the same flight twice (two landing rows), a transfer and a
    /// check-in. Stopping the transfer must not jump the list back to the landing rows.
    func landingDay() throws -> (Pack, EffectiveTrip, [DayStep]) {
        let flights = [
            flightBooking("bk-a", status: .confirmed, depart: "2027-04-30T22:00", arrive: "2027-05-01T11:55"),
            flightBooking("bk-b", status: .confirmed, depart: "2027-04-30T22:00", arrive: "2027-05-01T11:55"),
        ]
        let days = [
            Day(id: "d0", date: date("2027-04-30"), city: "Home", zone: "Asia/Tokyo", itemIds: ["fl-a", "fl-b"]),
            Day(id: "d1", date: date("2027-05-01"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["transfer", "checkin"]),
        ]
        let items = [
            PlanItem(id: "fl-a", kind: .flight, title: "EK 0418", bookingId: "bk-a",
                     timing: .fixed(start: t("2027-04-30T22:00"), end: t("2027-05-01T11:55"))),
            PlanItem(id: "fl-b", kind: .flight, title: "EK418", bookingId: "bk-b",
                     timing: .fixed(start: t("2027-04-30T22:00"), end: t("2027-05-01T11:55"))),
            fixed("transfer", "2027-05-01T11:55", "2027-05-01T12:55", place: "A"),
            fixed("checkin", "2027-05-01T15:00", place: "B"),
        ]
        let base = makePack(days: days, items: items, bookings: flights)
        let trip = EffectiveTrip(pack: base)
        return (base, trip, DaySteps.steps(for: schedule(trip.days[1], in: trip), in: trip))
    }

    @Test func shortListStaysAtTheStoppedStepNotTheEarliestUnfinishedOne() throws {
        let (base, _, _) = try landingDay()
        var edits = Edits()
        try edits.activateStep("transfer", base: base)
        var trip = apply(edits, to: base)
        var list = DaySteps.steps(for: schedule(trip.days[1], in: trip), in: trip)
        // Every row of the day is there, both landings first (same time, either order).
        let landings = list.filter { $0.kind == .landing }.map(\.id)
        #expect(Set(landings) == [LandingRow.itemId(forBooking: "bk-a"), LandingRow.itemId(forBooking: "bk-b")])
        #expect(list.filter(\.isStartable).map(\.id) == landings + ["transfer", "checkin"])
        // While active: the active step and the next.
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: trip.activeStepId).map(\.id) == ["transfer", "checkin"])

        // Stopped: from the stopped step, not the two landing rows nobody ticked off.
        edits.deactivateStep("transfer")
        trip = apply(edits, to: base)
        list = DaySteps.steps(for: schedule(trip.days[1], in: trip), in: trip)
        #expect(trip.activeStepId == nil)
        #expect(list.first { $0.id == "transfer" }?.status(in: trip) == .upcoming)
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "transfer").map(\.id) == ["transfer", "checkin"])
        // With no anchor (a fresh launch) the day's first open steps, as before.
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: nil).map(\.id) == landings)

        // Done instead of stopped: the steps after it.
        try edits.markStepDone("transfer", base: base)
        trip = apply(edits, to: base)
        list = DaySteps.steps(for: schedule(trip.days[1], in: trip), in: trip)
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "transfer").map(\.id) == ["checkin"])
        // Nothing open after the anchor: back to what is still open earlier in the day.
        try edits.markStepDone("checkin", base: base)
        trip = apply(edits, to: base)
        list = DaySteps.steps(for: schedule(trip.days[1], in: trip), in: trip)
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "checkin").map(\.id) == landings)
        // An anchor from another day is ignored.
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "fl-a").map(\.id) == landings)
    }

    @Test func shortListAfterALegFollowsTheJourney() throws {
        var edits = Edits()
        try edits.setJourney(journey([walk("go#1", minutes: 5), walk("go#2", minutes: 5)]), forItem: "go", base: pack)
        try edits.activateLeg("go#1", ofItem: "go")
        var (trip, list) = steps(edits)
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "go#1").map(\.id) == ["go#1", "go#2"])
        // Stopped: the leg comes back as it was, the list stays there (not at "start").
        try edits.deactivateLeg("go#1", ofItem: "go")
        (trip, list) = steps(edits)
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "go#1").map(\.id) == ["go#1", "go#2"])
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: nil).map(\.id) == ["start", "go#1"])
        // Done: the next leg, then the next item (the arrival and free time are skipped).
        _ = try edits.markLegDone("go#1", ofItem: "go")
        (trip, list) = steps(edits)
        #expect(DaySteps.upNext(in: list, trip: trip, anchorId: "go#1").map(\.id) == ["go#2", "late"])
    }

    // MARK: The collapsed sheet

    @Test func collapsedRowsFoldAJourneyIntoItsArrivalWithASummary() throws {
        var edits = Edits()
        var skyliner = ride("go#2", from: stationA, to: stationB, departs: "2027-05-01T12:10", arrives: "2027-05-01T12:50")
        skyliner.line = "Skyliner"
        var local = ride("go#3", from: stationB, to: stationA, departs: "2027-05-01T12:55", arrives: "2027-05-01T13:20")
        local.line = "JR"
        try edits.setJourney(journey([walk("go#1", minutes: 5), skyliner, local, walk("go#4", minutes: 6)]), forItem: "go", base: pack)
        let (trip, list) = steps(edits)

        let rows = DaySteps.upNextRows(in: list, trip: trip, anchorId: nil)
        // "start", then the journey as one row (not four), then "late".
        #expect(rows.map(\.id) == ["start", "arrival:go", "late"])
        #expect(rows[1].legs.map(\.id) == ["go#1", "go#2", "go#3", "go#4"])
        #expect(rows[1].startStep.id == "go#1")
        #expect(rows[1].summary?.hasPrefix("Skyliner → JR · ") == true)
        #expect(rows[0].summary == nil && rows[2].startStep.id == "late")
        // The limit counts rows.
        #expect(DaySteps.upNextRows(in: list, trip: trip, anchorId: nil, limit: 2).map(\.id) == ["start", "arrival:go"])
    }

    @Test func collapsedRowsStayAtTheStoppedLegAndLeaveDoneLegsOut() throws {
        var edits = Edits()
        try edits.setJourney(journey([walk("go#1", minutes: 5), walk("go#2", minutes: 7)]), forItem: "go", base: pack)
        _ = try edits.markLegDone("go#1", ofItem: "go")
        let (trip, list) = steps(edits)
        let rows = DaySteps.upNextRows(in: list, trip: trip, anchorId: "go#1")
        #expect(rows.map(\.id) == ["arrival:go", "late"])
        #expect(rows[0].legs.map(\.id) == ["go#2"])
        #expect(rows[0].summary == "Walk · 7 min")
    }

    @Test func journeySummaryNamesRidesAndFormatsLongTimes() {
        var a = ride("a", from: stationA, to: stationB); a.line = "Skyliner"; a.minutes = 41
        var b = ride("b", from: stationB, to: stationA); b.line = nil; b.operatorName = "Keio"; b.minutes = 60
        let c = ride("c", from: stationA, to: stationB)
        #expect(DaySteps.journeySummary(of: [walk("w", minutes: 3), a, b]) == "Skyliner → Keio · 104 min")
        #expect(DaySteps.journeySummary(of: [a, b, walk("w", minutes: 20)]) == "Skyliner → Keio · 2 h 1 min")
        #expect(DaySteps.journeySummary(of: [c]) == "L")
        #expect(DaySteps.journeySummary(of: []) == nil)
        var line = ride("d", from: stationA, to: stationB); line.line = "Keikyū Airport Line"; line.minutes = 15
        #expect(DaySteps.journeySummary(of: [line]) == "Keikyū Airport · 15 min")
    }

    // MARK: Item step statuses

    @Test func itemStepsShareTheSingleActiveRuleWithLegs() throws {
        var edits = Edits()
        try edits.setJourney(journey([walk("go#1", minutes: 5)]), forItem: "go", base: pack)
        try edits.activateLeg("go#1", ofItem: "go")
        try edits.activateStep("late", base: pack)
        #expect(edits.activeLeg == nil)
        #expect(apply(edits, to: pack).activeStepId == "late")

        try edits.activateLeg("go#1", ofItem: "go")
        #expect(edits.stepStatuses["late"] == nil)
        #expect(apply(edits, to: pack).activeStepId == nil)

        try edits.markStepDone("start", base: pack)
        let (trip, list) = steps(edits)
        #expect(list.first { $0.id == "start" }?.status(in: trip) == .done)
        edits.resetStep("start")
        #expect(edits.stepStatuses.isEmpty)
    }

    @Test func landingStepCanBeStartedAndUnknownStepsAreRefused() throws {
        let flight = flightBooking("bk-fl", status: .confirmed, depart: "2027-04-30T22:00", arrive: "2027-05-01T08:00")
        let base = makePack(days: [day], items: pack.items + [
            PlanItem(id: "fl", kind: .flight, title: "TA 1", bookingId: "bk-fl",
                     timing: .fixed(start: t("2027-04-30T22:00"), end: t("2027-05-01T08:00"))),
        ], bookings: [flight])
        var edits = Edits()
        let landing = LandingRow.itemId(forBooking: "bk-fl")
        try edits.activateStep(landing, base: base)
        #expect(apply(edits, to: base).stepStatuses[landing] == .active)
        #expect(throws: EditError.self) { try edits.activateStep("nope", base: base) }
        edits.deactivateStep(landing)
        #expect(edits.stepStatuses.isEmpty)
    }

    @Test func stepStatusesRoundTripAndAreLeftOutWhenEmpty() throws {
        var edits = Edits()
        let empty = String(decoding: try JSONEncoder().encode(edits), as: UTF8.self)
        #expect(!empty.contains("stepStatuses"))
        try edits.markStepDone("start", base: pack)
        try edits.activateStep("late", base: pack)
        let decoded = try JSONDecoder().decode(Edits.self, from: try JSONEncoder().encode(edits))
        #expect(decoded.stepStatuses == ["start": .done, "late": .active])
        // An unknown status is dropped on reading.
        let odd = try JSONDecoder().decode(Edits.self, from: Data(#"{"stepStatuses":{"start":"paused"}}"#.utf8))
        #expect(odd.stepStatuses.isEmpty)
        // A status for an item that is gone is not part of the trip.
        let gone = try JSONDecoder().decode(Edits.self, from: Data(#"{"stepStatuses":{"ghost":"done"}}"#.utf8))
        #expect(apply(gone, to: pack).stepStatuses.isEmpty)
    }

    // MARK: Timing

    @Test func timingCountsWalksBackFromTheRideAndCatchesItFromNow() throws {
        let legs = [
            walk("w1", minutes: 6),
            ride("r", from: stationA, to: stationB, departs: "2027-05-01T12:20", arrives: "2027-05-01T13:35"),
            walk("w2", minutes: 11),
        ]
        // A later day: from the plan.
        let planned = try #require(JourneyRules.timing(of: legs, now: nil))
        #expect(planned.start == t("2027-05-01T12:14").instant)
        #expect(planned.arrival == t("2027-05-01T13:46").instant)
        #expect(planned.minutes == 92)
        // Early: start when the plan says.
        let early = try #require(JourneyRules.timing(of: legs, now: t("2027-05-01T11:00").instant))
        #expect(early.start == t("2027-05-01T12:14").instant && early.arrival == t("2027-05-01T13:46").instant)
        // Late: the train has gone, so the ride takes as long from now.
        let late = try #require(JourneyRules.timing(of: legs, now: t("2027-05-01T12:30").instant))
        #expect(late.start == t("2027-05-01T12:30").instant)
        #expect(late.arrival == t("2027-05-01T14:02").instant)
    }

    @Test func timingOnBoardEndsAtTheArrivalAndSkipsDoneLegs() throws {
        let legs = [
            walk("w1", minutes: 6, status: .done),
            ride("r", from: stationA, to: stationB, departs: "2027-05-01T12:20", arrives: "2027-05-01T13:35", status: .active),
            walk("w2", minutes: 11),
        ]
        let timing = try #require(JourneyRules.timing(of: legs, now: t("2027-05-01T12:30").instant))
        #expect(timing.start == t("2027-05-01T12:30").instant)
        #expect(timing.arrival == t("2027-05-01T13:46").instant)
        #expect(timing.minutes == 76)
        #expect(JourneyRules.timing(of: legs.map { var l = $0; l.status = .done; return l }, now: nil) == nil)
        // No ride and no now: nothing to anchor on.
        #expect(JourneyRules.timing(of: [walk("w", minutes: 5)], now: nil) == nil)
        // A walk without minutes uses the fallback.
        var bare = walk("w", minutes: 0)
        bare.minutes = nil
        let fromNow = try #require(JourneyRules.timing(of: [bare], now: t("2027-05-01T10:00").instant) { _ in 9 })
        #expect(fromNow.minutes == 9)
    }

    // MARK: Stops along a ride

    @Test func stopsBeforeYoursFollowTheTimetable() {
        var leg = ride("r", from: stationA, to: stationB, departs: "2027-05-01T12:00", arrives: "2027-05-01T12:30")
        #expect(leg.stopsBeforeYours(at: t("2027-05-01T12:10").instant) == nil)
        leg.intermediateStops = [
            JourneyStop(name: "One", isStation: true, arrives: t("2027-05-01T12:10")),
            JourneyStop(name: "Two", isStation: true, arrives: t("2027-05-01T12:20")),
        ]
        #expect(leg.stopsBeforeYours(at: t("2027-05-01T11:50").instant) == 2)
        #expect(leg.stopsBeforeYours(at: t("2027-05-01T12:15").instant) == 1)
        #expect(leg.stopsBeforeYours(at: t("2027-05-01T12:25").instant) == 0)
        leg.intermediateStops.append(JourneyStop(name: "No time", isStation: true))
        #expect(leg.stopsBeforeYours(at: t("2027-05-01T12:15").instant) == nil)
    }

    @Test func intermediateStopsRoundTripAndAreLeftOutWhenEmpty() throws {
        var leg = ride("r", from: stationA, to: stationB)
        #expect(!String(decoding: try JSONEncoder().encode(leg), as: UTF8.self).contains("intermediateStops"))
        leg.intermediateStops = [JourneyStop(name: "One", lat: 35.1, lon: 135.0, isStation: true, arrives: t("2027-05-01T12:10"))]
        let back = try JSONDecoder().decode(JourneyLeg.self, from: try JSONEncoder().encode(leg))
        #expect(back == leg)
        #expect(back.intermediateStops[0].arrives == t("2027-05-01T12:10"))
    }
}

/// Intermediate stops read from a Transitous ride.
@Suite struct TransitousStopsTests {
    @Test func intermediateStopsKeepNamesAndScheduledTimes() throws {
        let body = """
        {"itineraries":[{"duration":1800,"transfers":0,"legs":[
          {"mode":"SUBWAY","from":{"name":"A","stopId":"a","lat":35.1,"lon":139.1,"tz":"Asia/Tokyo"},
           "to":{"name":"D","stopId":"d","lat":35.2,"lon":139.2,"tz":"Asia/Tokyo"},
           "startTime":"2026-11-21T03:00:00Z","endTime":"2026-11-21T03:30:00Z",
           "routeShortName":"G","headsign":"Shibuya",
           "intermediateStops":[
             {"name":"SHIN-OKACHIMACHI","lat":35.11,"lon":139.11,"scheduledArrival":"2026-11-21T03:10:00Z","arrival":"2026-11-21T03:11:00Z"},
             {"name":"C","lat":35.12,"lon":139.12,"arrival":"2026-11-21T03:20:00Z","tz":"Asia/Tokyo"},
             {"name":"","lat":35.13,"lon":139.13}
           ]}
        ]}]}
        """
        let origin = JourneyStop(name: "Here", lat: 35.0, lon: 139.0)
        let destination = JourneyStop(name: "There", lat: 35.3, lon: 139.3)
        let routes = try #require(try TransitousPlan.routes(from: Data(body.utf8), itemId: "it", origin: origin, destination: destination))
        let ride = try #require(routes.legs.first { $0.kind == .ride })
        #expect(ride.stops == 3)
        #expect(ride.intermediateStops.map(\.name) == ["Shin-Okachimachi", "C"])
        // The scheduled time wins over the live one; 03:10Z is 12:10 in Tokyo.
        #expect(ride.intermediateStops[0].arrives == t("2026-11-21T12:10"))
        #expect(ride.intermediateStops[1].arrives == t("2026-11-21T12:20"))
        #expect(ride.intermediateStops.allSatisfy { $0.isStation })
        // Their coordinates are kept, for following the ride by location.
        #expect(ride.intermediateStops[0].coordinate == JourneyCoordinate(lat: 35.11, lon: 139.11))
    }
}

/// Following a ride by live position or timetable, and arriving.
@Suite struct RideTrackingTests {
    // A ride due north along one meridian: A (35.00) -> one (35.01) -> two (35.02) -> end (35.03).
    let a = JourneyStop(name: "A", lat: 35.00, lon: 135.0, isStation: true)
    let end = JourneyStop(name: "End", lat: 35.03, lon: 135.0, isStation: true)
    var ride: JourneyLeg {
        JourneyLeg(id: "r", kind: .ride, source: .router, from: a, to: end, line: "L",
                   departs: t("2027-05-01T12:00"), arrives: t("2027-05-01T12:30"),
                   intermediateStops: [
                       JourneyStop(name: "One", lat: 35.01, lon: 135.0, isStation: true, arrives: t("2027-05-01T12:10")),
                       JourneyStop(name: "Two", lat: 35.02, lon: 135.0, isStation: true, arrives: t("2027-05-01T12:20")),
                   ])
    }

    func fix(_ lat: Double, accuracy: Double = 20, age: TimeInterval = 5) -> LocationFix {
        LocationFix(coordinate: JourneyCoordinate(lat: lat, lon: 135.0001), accuracy: accuracy, age: age)
    }

    @Test func livePositionCountsTheStopsToGo() throws {
        let now = t("2027-05-01T12:00").instant
        let start = try #require(RideTracking.progress(of: ride, fix: fix(35.001), now: now))
        #expect(start.source == .live && start.stopsToGo == 3 && start.nextStop?.name == "One")
        let middle = try #require(RideTracking.progress(of: ride, fix: fix(35.015), now: now))
        #expect(middle.stopsToGo == 2 && middle.nextStop?.name == "Two")
        #expect(abs(middle.fraction - 0.5) < 0.02)
        let late = try #require(RideTracking.progress(of: ride, fix: fix(35.025), now: now))
        #expect(late.getOffNext && late.nextStop?.name == "End")
        #expect(RideTracking.progress(of: ride, fix: fix(35.0299), now: now)?.stopsToGo == 0)
    }

    @Test func staleOrVagueFixesFallBackToTheTimetable() throws {
        let now = t("2027-05-01T12:15").instant
        for bad in [fix(35.001, age: 300), fix(35.001, accuracy: 900), fix(35.001, accuracy: -1)] {
            let estimate = try #require(RideTracking.progress(of: ride, fix: bad, now: now))
            #expect(estimate.source == .timetable)
            #expect(estimate.stopsToGo == 2 && estimate.nextStop?.name == "Two")
            #expect(abs(estimate.fraction - 0.5) < 0.001)
        }
        // Far off the line (not on this train yet): the timetable too.
        #expect(RideTracking.progress(of: ride, fix: LocationFix(coordinate: JourneyCoordinate(lat: 36, lon: 136),
                                                               accuracy: 10, age: 1), now: now)?.source == .timetable)
        // Before departure every station is still to come.
        #expect(RideTracking.progress(of: ride, fix: nil, now: t("2027-05-01T11:50").instant)?.stopsToGo == 3)
    }

    @Test func storedRidesWithoutStopCoordinatesUseTheTimetable() throws {
        var old = ride
        old.intermediateStops = old.intermediateStops.map { JourneyStop(name: $0.name, isStation: true, arrives: $0.arrives) }
        let estimate = try #require(RideTracking.progress(of: old, fix: fix(35.015), now: t("2027-05-01T12:25").instant))
        #expect(estimate.source == .timetable && estimate.getOffNext)
        // Without stop times only the end is known.
        old.intermediateStops = []
        #expect(RideTracking.progress(of: old, fix: nil, now: t("2027-05-01T12:25").instant)?.stopsToGo == 1)
        old.departs = nil
        #expect(RideTracking.progress(of: old, fix: nil, now: t("2027-05-01T12:25").instant) == nil)
    }

    @Test func arrivalNeedsAFreshFixWithin80Metres() {
        let target = JourneyCoordinate(lat: 35.03, lon: 135.0)
        #expect(RideTracking.hasArrived(at: target, fix: LocationFix(coordinate: JourneyCoordinate(lat: 35.0296, lon: 135.0), accuracy: 15, age: 2)))
        #expect(!RideTracking.hasArrived(at: target, fix: LocationFix(coordinate: JourneyCoordinate(lat: 35.028, lon: 135.0), accuracy: 15, age: 2)))
        #expect(!RideTracking.hasArrived(at: target, fix: LocationFix(coordinate: target, accuracy: 15, age: 600)))
    }

    @Test func accuracyIsCoarseOnlyFarFromTheStop() {
        let far = RideProgress(source: .live, stopsToGo: 5, nextStop: nil, fraction: 0.1)
        let near = RideProgress(source: .live, stopsToGo: 2, nextStop: nil, fraction: 0.8)
        #expect(!RideTracking.wantsBestAccuracy(kind: .ride, progress: far))
        #expect(RideTracking.wantsBestAccuracy(kind: .ride, progress: near))
        #expect(RideTracking.wantsBestAccuracy(kind: .walk, progress: nil))
    }
}
