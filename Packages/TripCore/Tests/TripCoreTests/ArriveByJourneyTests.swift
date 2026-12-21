import Foundation
import Testing
@testable import TripCore

/// Journeys to a fixed time are planned to arrive by it (minus a buffer); journeys to an untimed
/// step still leave after the item before it.
@Suite struct ArriveByJourneyTests {
    func entry(_ id: String, in items: [PlanItem], bookings: [Booking] = []) throws -> (ScheduledItem, EffectiveTrip, DaySchedule) {
        let (trip, day) = oneDayTrip(items, bookings: bookings)
        let plan = schedule(day, in: trip)
        return (try #require(plan.entries.first { $0.item.id == id }), trip, plan)
    }

    func rideLeg(_ id: String, departs: String, arrives: String, source: JourneyLegSource = .router,
                 status: JourneyLegStatus = .upcoming) -> JourneyLeg {
        JourneyLeg(id: id, kind: .ride, status: status, source: source, departs: t(departs), arrives: t(arrives))
    }

    func walkLeg(_ id: String, minutes: Int, source: JourneyLegSource = .router) -> JourneyLeg {
        JourneyLeg(id: id, kind: .walk, source: source, minutes: minutes)
    }

    let stopA = JourneyStop(name: "A", lat: 35.0, lon: 135.0, placeId: "A")
    let stopB = JourneyStop(name: "B", lat: 35.00719, lon: 135.0, placeId: "B")

    // MARK: Target and buffer

    @Test func fixedActivityIsPlannedToArriveTenMinutesEarly() throws {
        // The demo's food walk: meet the guide at 09:30, so be there by 09:20.
        let walk = fixed("walk", "2027-05-01T09:30", "2027-05-01T12:30", place: "B", booking: "b-walk", kind: .activity)
        let booking = Booking(id: "b-walk", provider: "Tours", status: .confirmed,
                              details: .activity(ActivityDetails(meetAt: t("2027-05-01T09:30"), meetingPlaceId: "B")))
        let (e, trip, _) = try entry("walk", in: [fixed("hotel", "2027-05-01T08:00", place: "A"), walk], bookings: [booking])
        #expect(JourneyRules.hasFixedTime(e))
        #expect(JourneyRules.arrivalBufferMinutes(for: e, in: trip) == 10)
        #expect(JourneyRules.planTime(for: e, in: trip) == .arriveBy(t("2027-05-01T09:20").instant))
    }

    @Test func busAndTrainDeparturesGetLongerBuffers() throws {
        let bus = fixed("bus", "2027-05-01T07:45", place: "B", booking: "b-bus", kind: .transport)
        let busBooking = Booking(id: "b-bus", provider: "Fujikyu", status: .confirmed,
                                 details: .transport(TransportDetails(mode: .bus, fromPlaceId: "B", depart: t("2027-05-01T07:45"))))
        let (busEntry, busTrip, _) = try entry("bus", in: [fixed("start", "2027-05-01T07:00", place: "A"), bus], bookings: [busBooking])
        #expect(JourneyRules.arrivalBufferMinutes(for: busEntry, in: busTrip) == 20)
        #expect(JourneyRules.planTime(for: busEntry, in: busTrip).arrivalTarget == t("2027-05-01T07:25").instant)

        let train = fixed("train", "2027-05-01T12:30", place: "B", booking: "b-train", kind: .transport)
        let trainBooking = Booking(id: "b-train", provider: "JR", status: .confirmed,
                                   details: .transport(TransportDetails(mode: .rail, fromPlaceId: "B", depart: t("2027-05-01T12:30"))))
        let (trainEntry, trainTrip, _) = try entry("train", in: [fixed("start", "2027-05-01T10:00", place: "A"), train], bookings: [trainBooking])
        #expect(JourneyRules.arrivalBufferMinutes(for: trainEntry, in: trainTrip) == 15)
        #expect(JourneyRules.planTime(for: trainEntry, in: trainTrip).arrivalTarget == t("2027-05-01T12:15").instant)

        // A tour that is a bus by name (no transport booking) is a coach too.
        var liner = fixed("liner", "2027-05-01T07:45", place: "B", kind: .activity)
        liner.title = "Fuji-Q Liner to Kawaguchiko"
        let (linerEntry, linerTrip, _) = try entry("liner", in: [fixed("start", "2027-05-01T07:00", place: "A"), liner])
        #expect(JourneyRules.arrivalBufferMinutes(for: linerEntry, in: linerTrip) == 20)
    }

    @Test func coachWordsAreWholeWords() {
        #expect(JourneyRules.mentionsCoach("Fuji-Q Liner"))
        #expect(JourneyRules.mentionsCoach("Highway bus to Kyoto"))
        #expect(JourneyRules.mentionsCoach("高速バス"))
        #expect(!JourneyRules.mentionsCoach("Skyliner"))
        #expect(!JourneyRules.mentionsCoach("Business lunch"))
    }

    @Test func untimedAndFlexibleStepsStillLeaveAfterTheItemBefore() throws {
        // A flexible plan: depart-after at its derived start, as before.
        let (flex, trip, _) = try entry("flex", in: [fixed("first", "2027-05-01T10:00", "2027-05-01T11:00", place: "A"),
                                                     flexible("flex", 60, place: "B")])
        #expect(!JourneyRules.hasFixedTime(flex))
        #expect(JourneyRules.planTime(for: flex, in: trip) == .departAfter(flex.start.instant))

        // An untimed step after a landing: the landing plus the airport buffer.
        let goTo = ScheduledItem(item: flexible("go", 0, place: "B"), start: t("2027-05-01T11:55"), end: t("2027-05-01T11:55"),
                                 isFixed: false, isUntimed: true, stayRole: .goTo, origin: .airport(Airport(iata: "NRT", city: "Tokyo")))
        #expect(JourneyRules.planTime(for: goTo, in: trip) == .departAfter(t("2027-05-01T13:05").instant))
    }

    // MARK: Timing and warnings

    @Test func walkToAFixedTimeLeavesSoAsToArriveByTheTarget() {
        let legs = [walkLeg("w1", minutes: 12)]
        let target = t("2027-05-01T09:20").instant
        let timing = JourneyRules.timing(of: legs, now: nil, arriveBy: target)
        #expect(timing == JourneyTiming(start: t("2027-05-01T09:08").instant, arrival: target))
        // Without a target nothing anchors it (as before).
        #expect(JourneyRules.timing(of: legs, now: nil) == nil)
        // A timed ride still anchors the plan, whatever the target.
        let ridden = [walkLeg("w1", minutes: 5), rideLeg("r1", departs: "2027-05-01T08:50", arrives: "2027-05-01T09:05"),
                      walkLeg("w2", minutes: 4)]
        let anchored = JourneyRules.timing(of: ridden, now: nil, arriveBy: target)
        #expect(anchored?.start == t("2027-05-01T08:45").instant && anchored?.arrival == t("2027-05-01T09:09").instant)
    }

    @Test func lateArrivalAndLeavingBeforeThePreviousItemEndsAreFlagged() throws {
        let items = [fixed("museum", "2027-05-01T08:00", "2027-05-01T09:00", place: "A"),
                     fixed("walk", "2027-05-01T09:30", "2027-05-01T12:30", place: "B", kind: .activity)]
        let (e, _, plan) = try entry("walk", in: items)
        let earliest = try #require(JourneyRules.earliestDeparture(for: e, in: plan))
        #expect(earliest.date == t("2027-05-01T09:00").instant && earliest.itemId == "museum")

        // The old plan: left at 09:30, arrived 10:06.
        let late = JourneyTiming(start: t("2027-05-01T09:30").instant, arrival: t("2027-05-01T10:06").instant)
        #expect(JourneyRules.lateness(of: late, for: e, earliestDeparture: earliest) == .arrivesAfterStart(minutes: 36))

        // Arrive-by 09:20, but the trains mean leaving at 08:44, before the museum ends.
        let early = JourneyTiming(start: t("2027-05-01T08:44").instant, arrival: t("2027-05-01T09:20").instant)
        #expect(JourneyRules.lateness(of: early, for: e, earliestDeparture: earliest)
                == .leavesBeforePreviousEnds(minutes: 16, previousItemId: "museum"))

        // Leaving at 09:01 and arriving 09:20 works (a minute either way is not counted).
        let fine = JourneyTiming(start: t("2027-05-01T09:00").instant.addingTimeInterval(-30),
                                 arrival: t("2027-05-01T09:30").instant.addingTimeInterval(30))
        #expect(JourneyRules.lateness(of: fine, for: e, earliestDeparture: earliest) == nil)
    }

    @Test func flexibleItemsAndUntimedStepsGetNoLateWarning() throws {
        let (flex, _, plan) = try entry("flex", in: [fixed("first", "2027-05-01T10:00", "2027-05-01T11:00", place: "A"),
                                                     flexible("flex", 60, place: "B")])
        let late = JourneyTiming(start: flex.start.instant, arrival: flex.start.instant.addingTimeInterval(3600))
        #expect(JourneyRules.lateness(of: late, for: flex, earliestDeparture: JourneyRules.earliestDeparture(for: flex, in: plan)) == nil)
    }

    @Test func earliestDepartureSkipsUntimedStepsAndStopsAtFlexiblePlans() {
        func item(_ id: String, _ start: String, _ end: String, fixed: Bool = true, untimed: Bool = false, landing: String? = nil) -> ScheduledItem {
            ScheduledItem(item: flexible(id, 0), start: t(start), end: t(end), isFixed: fixed, isUntimed: untimed, landingBookingId: landing)
        }
        let target = item("tour", "2027-05-01T16:00", "2027-05-01T18:00")
        // After a landing: the landing plus 70 minutes; the untimed "Go to" step between is skipped.
        let afterLanding = DaySchedule(dayId: "d", date: date("2027-05-01"), zone: "Asia/Tokyo", entries: [
            item("land", "2027-05-01T11:55", "2027-05-01T11:55", landing: "fl"),
            item("go", "2027-05-01T11:55", "2027-05-01T11:55", fixed: false, untimed: true),
            target,
        ])
        let found = JourneyRules.earliestDeparture(for: target, in: afterLanding)
        #expect(found?.date == t("2027-05-01T13:05").instant && found?.itemId == "land")
        // A flexible plan before it can be cut short: no limit.
        let afterFlexible = DaySchedule(dayId: "d", date: date("2027-05-01"), zone: "Asia/Tokyo", entries: [
            item("lunch", "2027-05-01T12:00", "2027-05-01T13:00", fixed: false), target,
        ])
        #expect(JourneyRules.earliestDeparture(for: target, in: afterFlexible) == nil)
        // First of the day: no limit.
        #expect(JourneyRules.earliestDeparture(for: target, in: DaySchedule(dayId: "d", date: date("2027-05-01"), zone: "Asia/Tokyo",
                                                                            entries: [target])) == nil)
    }

    @Test func freeTimeBeforeAFixedItemEndsWhenItsJourneySetsOff() throws {
        let items = [fixed("museum", "2027-05-01T08:00", "2027-05-01T09:00", place: "A"),
                     fixed("train", "2027-05-01T12:30", place: "B", kind: .transport)]
        let pack = makePack(days: [Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo", itemIds: items.map(\.id))],
                            items: items)
        let trip = EffectiveTrip(pack: pack)
        let plan = schedule(trip.days[0], in: trip)
        let block = try #require(plan.freeBlocks.first { $0.afterItemId == "museum" })
        func free(_ legs: [JourneyLeg]) throws -> FreeBlock? {
            var edits = Edits()
            try edits.setJourney(Journey(origin: stopA, destination: stopB, legs: legs), forItem: "train", base: pack)
            let planned = apply(edits, to: pack)
            return DaySteps.steps(for: plan, in: planned).compactMap { if case .free(let b) = $0.kind { b } else { nil } }
                .first { $0.afterItemId == "museum" }
        }
        // Arrive by 12:15: walk 5 minutes, ride 11:45 to 12:05, walk 5.
        let cut = try #require(try free([walkLeg("train#1", minutes: 5),
                                         rideLeg("train#2", departs: "2027-05-01T11:45", arrives: "2027-05-01T12:05"),
                                         walkLeg("train#3", minutes: 5)]))
        #expect(cut.start == block.start && cut.end.instant == t("2027-05-01T11:40").instant && cut.minutes == 160)
        // Leaving at 09:25 leaves under an hour: no free block.
        #expect(try free([walkLeg("train#1", minutes: 5),
                          rideLeg("train#2", departs: "2027-05-01T09:30", arrives: "2027-05-01T12:05")]) == nil)
        // No journey: the scheduler's block as it is.
        #expect(DaySteps.freeBlock(block, before: plan, in: trip) == block)
    }

    // MARK: Re-planning stored journeys once

    @Test func oldLatePlansToFixedTimesArePlannedAgainOnce() throws {
        let items = [fixed("hotel", "2027-05-01T07:00", place: "A"),
                     fixed("walk", "2027-05-01T09:30", "2027-05-01T12:30", place: "B", kind: .activity)]
        let (e, trip, _) = try entry("walk", in: items)
        let now = t("2027-05-01T06:00").instant
        // Planned the old way: leaving at 09:30, arriving 10:06.
        let old = Journey(origin: stopA, destination: stopB, legs: [
            walkLeg("walk#1", minutes: 6), rideLeg("walk#2", departs: "2027-05-01T09:36", arrives: "2027-05-01T10:00"),
            walkLeg("walk#3", minutes: 6),
        ])
        #expect(JourneyRules.needsArriveByReplan(old, for: e, in: trip, now: now))

        var stamped = old
        stamped.planVersion = JourneyRules.planVersion
        #expect(!JourneyRules.needsArriveByReplan(stamped, for: e, in: trip, now: now))

        var edited = old
        edited.legs[1].source = .owner
        #expect(!JourneyRules.needsArriveByReplan(edited, for: e, in: trip, now: now))

        var started = old
        started.legs[0].status = .active
        #expect(!JourneyRules.needsArriveByReplan(started, for: e, in: trip, now: now))

        #expect(!JourneyRules.needsArriveByReplan(old, for: e, in: trip, now: t("2027-05-01T10:00").instant))

        // An old plan that happens to arrive by 09:20 is left as it is.
        let onTime = Journey(origin: stopA, destination: stopB, legs: [
            walkLeg("walk#1", minutes: 6), rideLeg("walk#2", departs: "2027-05-01T08:50", arrives: "2027-05-01T09:10"),
            walkLeg("walk#3", minutes: 6),
        ])
        #expect(!JourneyRules.needsArriveByReplan(onTime, for: e, in: trip, now: now))

        // Apple Maps only (no times): the transit upgrade handles it, not this.
        let apple = Journey(origin: stopA, destination: stopB, legs: [
            walkLeg("walk#1", minutes: 6, source: .mapkit), JourneyLeg(id: "walk#2", kind: .ride, source: .mapkit),
        ])
        #expect(!JourneyRules.needsArriveByReplan(apple, for: e, in: trip, now: now))
    }

    @Test func applyingAPlanStampsThePlanVersionAndItRoundTrips() throws {
        let items = [fixed("walk", "2027-05-01T09:30", place: "B", kind: .activity)]
        let pack = makePack(days: [Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo", itemIds: ["walk"])],
                            items: items)
        var edits = Edits()
        try edits.applyPlan([walkLeg("walk#1", minutes: 9)], origin: stopA, destination: stopB, forItem: "walk", base: pack)
        let journey = try #require(edits.journeys["walk"])
        #expect(journey.planVersion == JourneyRules.planVersion)
        let decoded = try JSONDecoder().decode(Journey.self, from: JSONEncoder().encode(journey))
        #expect(decoded.planVersion == JourneyRules.planVersion)
        // A journey stored before the field existed reads as unstamped.
        var bare = journey
        bare.planVersion = nil
        let json = String(decoding: try JSONEncoder().encode(bare), as: UTF8.self)
        #expect(!json.contains("planVersion"))
        #expect(try JSONDecoder().decode(Journey.self, from: Data(json.utf8)).planVersion == nil)
    }
}

/// Asking Transitous for an arrival time and choosing from its answer.
@Suite struct TransitousArriveByTests {
    let origin = JourneyStop(name: "Chofu", lat: 35.65, lon: 139.55, placeId: "pl-stay")
    let destination = JourneyStop(name: "Shinjuku West Exit", lat: 35.69, lon: 139.70, placeId: "pl-bus")

    func ride(_ name: String, start: String, end: String) -> String {
        """
        {"mode":"SUBWAY","from":{"name":"A","stopId":"a","lat":35.1,"lon":139.1,"tz":"Asia/Tokyo"},
         "to":{"name":"B","stopId":"b","lat":35.2,"lon":139.2,"tz":"Asia/Tokyo"},
         "startTime":"\(start)","endTime":"\(end)","routeShortName":"\(name)","displayName":"\(name)","headsign":"B"}
        """
    }

    /// An itinerary of one ride, or two (one transfer).
    func itinerary(_ name: String, start: String, end: String, transfers: Int = 0) -> String {
        let legs = transfers == 0 ? ride(name, start: start, end: end)
            : ride(name, start: start, end: start) + "," + ride(name + "2", start: start, end: end)
        let seconds = Int(TransitousPlan.instant(end)!.timeIntervalSince(TransitousPlan.instant(start)!))
        return "{\"duration\":\(seconds),\"transfers\":\(transfers),\"startTime\":\"\(start)\",\"endTime\":\"\(end)\",\"legs\":[\(legs)]}"
    }

    func routes(_ itineraries: [String], arriveBy: Date?) throws -> TransitousRoutes {
        let body = Data("{\"itineraries\":[\(itineraries.joined(separator: ","))]}".utf8)
        return try #require(try TransitousPlan.routes(from: body, itemId: "go", origin: origin, destination: destination, arriveBy: arriveBy))
    }

    @Test func requestAsksForAnArrivalTime() {
        let from = JourneyCoordinate(lat: 35.65, lon: 139.55), to = JourneyCoordinate(lat: 35.69, lon: 139.70)
        let query = TransitousPlan.requestQuery(from: from, to: to, at: t("2026-11-24T07:25").instant, arriveBy: true)
        #expect(query.contains("time=2026-11-23T22:25:00Z&arriveBy=true&"))
        #expect(!TransitousPlan.requestQuery(from: from, to: to, at: t("2026-11-24T07:25").instant).contains("arriveBy"))
    }

    @Test func choosesTheLatestDepartureThatArrivesInTimePreferringFewerChanges() throws {
        // Target 07:25 Tokyo (22:25Z). Transitous lists arrivals up to the target, earliest first.
        let target = t("2026-11-24T07:25").instant
        let early = itinerary("Early", start: "2026-11-23T21:50:00Z", end: "2026-11-23T22:10:00Z")
        let direct = itinerary("Direct", start: "2026-11-23T22:02:00Z", end: "2026-11-23T22:22:00Z")
        let change = itinerary("Change", start: "2026-11-23T22:08:00Z", end: "2026-11-23T22:25:00Z", transfers: 1)
        let tooLate = itinerary("TooLate", start: "2026-11-23T22:15:00Z", end: "2026-11-23T22:31:00Z")
        let found = try routes([early, direct, change, tooLate], arriveBy: target)
        // The 22:08 one leaves latest, but the direct one leaves within ten minutes of it.
        #expect(found.legs.first?.line == "Direct")
        #expect(found.legs.first?.departs == t("2026-11-24T07:02"))
        // Others: latest departure first.
        #expect(found.others.compactMap { $0.first?.line } == ["TooLate", "Change", "Early"])

        // Without the direct one, the latest in-time departure wins over the earlier one.
        #expect(try routes([early, change, tooLate], arriveBy: target).legs.first?.line == "Change")
        // Depart-after reading is unchanged: fewest transfers within ten minutes of the fastest
        // (a tie on time goes to the first listed), whenever it leaves.
        #expect(try routes([early, direct, change], arriveBy: nil).legs.first?.line == "Early")
        // Nothing arrives in time: the latest departure of all is still shown (the late warning says so).
        #expect(try routes([tooLate], arriveBy: target).legs.first?.line == "TooLate")
    }
}
