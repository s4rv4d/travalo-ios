import Foundation
import Testing
@testable import TripCore

@Suite struct HomeStayTests {
    func stay(_ id: String, _ inAt: String, _ outAt: String, status: BookingStatus = .confirmed, japanese: String? = nil) -> Booking {
        Booking(id: id, provider: "Rooms", status: status,
                details: .stay(StayDetails(name: "Flat \(id)", address: "1-2-3 Testcho, Sample Ward, Testville",
                                           addressJapanese: japanese, checkIn: t(inAt), checkOut: t(outAt))))
    }

    func goTo(_ booking: String, place: String) -> PlanItem {
        PlanItem(id: "go-" + booking, kind: .stay, title: "Go to " + booking, placeId: place, bookingId: booking,
                 timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo)
    }

    /// Five days from 2030-04-01: flat a (place A) to the 3rd, flat b (place FAR) from the 3rd.
    func trip(_ bookings: [Booking]? = nil) -> EffectiveTrip {
        let bookings = bookings ?? [stay("a", "2030-04-01T15:00", "2030-04-03T11:00", japanese: "テスト町1-2-3"),
                                    stay("b", "2030-04-03T16:00", "2030-04-05T10:00")]
        let items = [goTo("a", place: "A"), goTo("b", place: "FAR")]
        let cities = ["Tokyo", "Tokyo", "Tokyo / Osaka", "Osaka", "Osaka"]
        let days = cities.enumerated().map { i, city in
            Day(id: "d\(i)", date: date("2030-04-01").adding(days: i), city: city, zone: "Asia/Tokyo",
                itemIds: i == 0 ? ["go-a"] : i == 2 ? ["go-b"] : [])
        }
        return EffectiveTrip(pack: makePack(days: days, items: items, bookings: bookings))
    }

    func at(_ local: String) -> Date { t(local).instant }

    @Test func checkInAndCheckOutEdges() {
        let tr = trip()
        #expect(HomeStay.decide(in: tr, now: at("2030-04-01T14:59")) == .hidden(.noStay))
        let first = HomeStay.decide(in: tr, now: at("2030-04-01T15:00")).target
        #expect(first?.bookingId == "a")
        #expect(first?.isNewHome == true)
        #expect(first?.label == "New home")
        let next = HomeStay.decide(in: tr, now: at("2030-04-02T18:00")).target
        #expect(next?.bookingId == "a")
        #expect(next?.isNewHome == false)
        #expect(next?.label == "Home")
        #expect(next?.area == "Tokyo")
        #expect(next?.placeId == "A")
        #expect(next?.coordinate == JourneyCoordinate(lat: 35.0, lon: 135.0))
        #expect(next?.addressJapanese == "テスト町1-2-3")
        #expect(HomeStay.decide(in: tr, now: at("2030-04-03T10:59")).target?.bookingId == "a")
    }

    @Test func moveDayTargetsTheStayLeftUntilCheckOutThenWaitsForTheNewOne() {
        let tr = trip()
        #expect(HomeStay.decide(in: tr, now: at("2030-04-03T09:00")).target?.bookingId == "a")
        #expect(HomeStay.decide(in: tr, now: at("2030-04-03T11:00")) == .hidden(.betweenStays))
        #expect(HomeStay.decide(in: tr, now: at("2030-04-03T15:59")) == .hidden(.betweenStays))
        let new = HomeStay.decide(in: tr, now: at("2030-04-03T16:00")).target
        #expect(new?.bookingId == "b")
        #expect(new?.isNewHome == true)
        #expect(new?.area == "Osaka")
        #expect(HomeStay.decide(in: tr, now: at("2030-04-04T09:00")).target?.isNewHome == false)
    }

    @Test func beforeAndAfterTheTripAndNightsWithoutAStay() {
        let tr = trip()
        #expect(HomeStay.decide(in: tr, now: at("2030-03-30T12:00")) == .hidden(.noStay))
        #expect(HomeStay.decide(in: tr, now: at("2030-04-05T10:00")) == .hidden(.noStay))
        #expect(HomeStay.decide(in: tr, now: at("2030-04-09T12:00")) == .hidden(.noStay))
        // A gap of a night between two stays is not a move day.
        let gap = trip([stay("a", "2030-04-01T15:00", "2030-04-02T11:00"), stay("b", "2030-04-03T16:00", "2030-04-05T10:00")])
        #expect(HomeStay.decide(in: gap, now: at("2030-04-02T20:00")) == .hidden(.noStay))
        #expect(HomeStay.decide(in: trip([]), now: at("2030-04-02T20:00")) == .hidden(.noStay))
    }

    @Test func cancelledStaysAreNotHome() {
        let tr = trip([stay("a", "2030-04-01T15:00", "2030-04-03T11:00", status: .cancelled)])
        #expect(HomeStay.decide(in: tr, now: at("2030-04-02T12:00")) == .hidden(.noStay))
    }

    @Test func overlappingStaysPickTheOneCheckedIntoLast() {
        let tr = trip([stay("a", "2030-04-01T15:00", "2030-04-04T11:00"), stay("b", "2030-04-03T16:00", "2030-04-05T10:00")])
        #expect(HomeStay.decide(in: tr, now: at("2030-04-03T20:00")).target?.bookingId == "b")
    }

    @Test func hidesWithin150MetresOfTheStay() {
        let tr = trip()
        let now = at("2030-04-02T18:00")
        // Place N is about 55 m from A; B about 800 m.
        #expect(HomeStay.decide(in: tr, now: now, here: JourneyCoordinate(lat: 35.0005, lon: 135.0)) == .hidden(.atHome))
        #expect(HomeStay.decide(in: tr, now: now, here: JourneyCoordinate(lat: 35.00719, lon: 135.0)).target?.bookingId == "a")
        #expect(HomeStay.decide(in: tr, now: now, here: nil).target?.bookingId == "a")
    }

    @Test func checkInIsReadInTheStaysOwnZone() {
        // Checked in at 15:00 Tokyo time = 06:00 UTC.
        let tr = trip([stay("a", "2030-04-01T15:00", "2030-04-03T11:00")])
        let justBefore = LocalTime(local: "2030-04-01T05:59", zone: "UTC")!.instant
        let justAfter = LocalTime(local: "2030-04-01T06:00", zone: "UTC")!.instant
        #expect(HomeStay.decide(in: tr, now: justBefore) == .hidden(.noStay))
        #expect(HomeStay.decide(in: tr, now: justAfter).target?.bookingId == "a")
    }
}

@Suite struct HomeReplanTests {
    let here = JourneyCoordinate(lat: 35.0, lon: 135.0)
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func stamp(minutesAgo: Double = 1, from origin: JourneyCoordinate? = nil, departsIn: Double? = nil,
               bookingId: String = "a") -> HomePlanStamp {
        HomePlanStamp(bookingId: bookingId, origin: origin ?? here, plannedAt: now.addingTimeInterval(-minutesAgo * 60),
                      firstDeparture: departsIn.map { now.addingTimeInterval($0 * 60) })
    }

    @Test func firstPlanNeedsALocation() {
        #expect(HomeReplanPolicy.sheet.reason(stamp: nil, bookingId: "a", here: here, now: now, lastRequest: nil) == .noPlan)
        #expect(HomeReplanPolicy.sheet.reason(stamp: nil, bookingId: "a", here: nil, now: now, lastRequest: nil) == nil)
    }

    @Test func movedDistance() {
        // About 165 m north, then about 330 m.
        let near = JourneyCoordinate(lat: 35.0015, lon: 135.0)
        let far = JourneyCoordinate(lat: 35.003, lon: 135.0)
        let s = stamp(from: here)
        #expect(HomeReplanPolicy.sheet.reason(stamp: s, bookingId: "a", here: JourneyCoordinate(lat: 35.001, lon: 135.0),
                                              now: now, lastRequest: now.addingTimeInterval(-60)) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: s, bookingId: "a", here: near, now: now,
                                              lastRequest: now.addingTimeInterval(-60)) == .moved)
        // The pill waits for about 300 m.
        #expect(HomeReplanPolicy.pill.reason(stamp: s, bookingId: "a", here: near, now: now,
                                             lastRequest: now.addingTimeInterval(-90)) == nil)
        #expect(HomeReplanPolicy.pill.reason(stamp: s, bookingId: "a", here: far, now: now,
                                             lastRequest: now.addingTimeInterval(-90)) == .moved)
    }

    @Test func departurePassed() {
        let leftAlready = stamp(minutesAgo: 1.5, departsIn: -0.5)
        #expect(HomeReplanPolicy.sheet.reason(stamp: leftAlready, bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-90)) == .departurePassed)
        let stillAhead = stamp(minutesAgo: 1.5, departsIn: 3)
        #expect(HomeReplanPolicy.sheet.reason(stamp: stillAhead, bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-90)) == nil)
        // The pill does not chase departures (it refreshes every 5 minutes instead).
        #expect(HomeReplanPolicy.pill.reason(stamp: leftAlready, bookingId: "a", here: here, now: now,
                                             lastRequest: now.addingTimeInterval(-90)) == nil)
        // A plan whose first ride had left before it was made does not loop.
        let bornStale = HomePlanStamp(bookingId: "a", origin: here, plannedAt: now.addingTimeInterval(-60),
                                      firstDeparture: now.addingTimeInterval(-120))
        #expect(HomeReplanPolicy.sheet.reason(stamp: bornStale, bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-60)) == nil)
    }

    @Test func intervals() {
        #expect(HomeReplanPolicy.sheet.reason(stamp: stamp(minutesAgo: 1.9), bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-114)) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: stamp(minutesAgo: 2), bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-120)) == .interval)
        #expect(HomeReplanPolicy.pill.reason(stamp: stamp(minutesAgo: 4), bookingId: "a", here: here, now: now,
                                             lastRequest: now.addingTimeInterval(-240)) == nil)
        #expect(HomeReplanPolicy.pill.reason(stamp: stamp(minutesAgo: 5), bookingId: "a", here: here, now: now,
                                             lastRequest: now.addingTimeInterval(-300)) == .interval)
    }

    @Test func throttleHoldsEveryReason() {
        let farAway = JourneyCoordinate(lat: 35.01, lon: 135.0)
        let s = stamp(minutesAgo: 10, from: here, departsIn: -1)
        #expect(HomeReplanPolicy.sheet.reason(stamp: s, bookingId: "a", here: farAway, now: now,
                                              lastRequest: now.addingTimeInterval(-44)) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: s, bookingId: "a", here: farAway, now: now,
                                              lastRequest: now.addingTimeInterval(-45)) == .moved)
        #expect(HomeReplanPolicy.pill.reason(stamp: s, bookingId: "a", here: farAway, now: now,
                                             lastRequest: now.addingTimeInterval(-59)) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: nil, bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-10)) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: s, bookingId: "b", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-10)) == nil)
    }

    @Test func nothingOnceStarted() {
        let farAway = JourneyCoordinate(lat: 35.01, lon: 135.0)
        #expect(HomeReplanPolicy.sheet.reason(stamp: stamp(minutesAgo: 10), bookingId: "a", here: farAway, now: now,
                                              lastRequest: nil, started: true) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: nil, bookingId: "a", here: here, now: now,
                                              lastRequest: nil, started: true) == nil)
    }

    @Test func homeChangingPlansAgain() {
        #expect(HomeReplanPolicy.pill.reason(stamp: stamp(minutesAgo: 1), bookingId: "b", here: here, now: now,
                                             lastRequest: now.addingTimeInterval(-61)) == .targetChanged)
    }

    @Test func becomingActiveRefreshesThePill() {
        #expect(HomeReplanPolicy.pill.reason(stamp: stamp(minutesAgo: 2), bookingId: "a", here: here, now: now,
                                             lastRequest: now.addingTimeInterval(-120), becameActive: true) == .becameActive)
        #expect(HomeReplanPolicy.pill.reason(stamp: stamp(minutesAgo: 0.5), bookingId: "a", here: here, now: now,
                                             lastRequest: now.addingTimeInterval(-30), becameActive: true) == nil)
    }

    @Test func failuresBackOff() {
        let farAway = JourneyCoordinate(lat: 35.01, lon: 135.0)
        // No plan yet and the last try failed a minute ago: wait for the interval.
        #expect(HomeReplanPolicy.sheet.reason(stamp: nil, bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-60), lastFailed: true) == nil)
        #expect(HomeReplanPolicy.sheet.reason(stamp: nil, bookingId: "a", here: here, now: now,
                                              lastRequest: now.addingTimeInterval(-120), lastFailed: true) == .noPlan)
        // An old route stays while offline, even after moving.
        #expect(HomeReplanPolicy.sheet.reason(stamp: stamp(minutesAgo: 10), bookingId: "a", here: farAway, now: now,
                                              lastRequest: now.addingTimeInterval(-60), lastFailed: true) == nil)
    }
}

@Suite struct HomeStartTests {
    let origin = JourneyStop(name: "Your location", lat: 35.00719, lon: 135.0)
    let home = JourneyStop(name: "Flat a", lat: 35.0, lon: 135.0, placeId: "A")

    func target(_ booking: String = "a") -> HomeTarget {
        HomeTarget(bookingId: booking, name: "Flat \(booking)", placeId: "A", coordinate: JourneyCoordinate(lat: 35.0, lon: 135.0),
                   address: "1 Test Street", checkIn: t("2030-04-01T15:00"), checkOut: t("2030-04-04T11:00"))
    }

    func legs(_ prefix: String = "pending") -> [JourneyLeg] {
        [JourneyLeg(id: prefix + "#1", kind: .walk, source: .router, minutes: 4),
         JourneyLeg(id: prefix + "#2", kind: .ride, source: .router, line: "Test Line",
                    departs: t("2030-04-02T18:10"), arrives: t("2030-04-02T18:20")),
         JourneyLeg(id: prefix + "#3", kind: .walk, source: .router, minutes: 5)]
    }

    /// 2 April: lunch 12:00, museum 15:00 to 17:00, dinner 20:00. Flat a's "Go to" step is on 1 April.
    func pack(goToToday: Bool = false) -> Pack {
        let items = [
            fixed("lunch", "2030-04-02T12:00", "2030-04-02T13:00", place: "B"),
            fixed("museum", "2030-04-02T15:00", "2030-04-02T17:00", place: "B"),
            fixed("dinner", "2030-04-02T20:00", "2030-04-02T21:00", place: "B"),
            PlanItem(id: "go-a", kind: .stay, title: "Go to Flat a", placeId: "A", bookingId: "a",
                     timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo),
        ]
        let days = [
            Day(id: "d1", date: date("2030-04-01"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: goToToday ? [] : ["go-a"]),
            Day(id: "d2", date: date("2030-04-02"), city: "Tokyo", zone: "Asia/Tokyo",
                itemIds: ["lunch", "museum", "dinner"] + (goToToday ? ["go-a"] : [])),
        ]
        let stay = Booking(id: "a", provider: "Rooms", status: .confirmed,
                           details: .stay(StayDetails(name: "Flat a", address: "1 Test Street",
                                                      checkIn: t("2030-04-01T15:00"), checkOut: t("2030-04-04T11:00"))))
        return makePack(days: days, items: items, bookings: [stay])
    }

    func start(_ edits: inout Edits, _ base: Pack, at local: String, newId: String) throws -> HomeStart {
        try edits.startHome(legs: legs(), origin: origin, destination: home, target: target(), dayId: "d2",
                            now: t(local).instant, newItemId: newId, base: base)
    }

    func homeSteps(_ edits: Edits, _ base: Pack) -> [String] {
        apply(edits, to: base).day(id: "d2")!.itemIds.filter { $0.hasPrefix(Edits.homeItemPrefix) }
    }

    @Test func firstStartAddsAStepAtTheCurrentPointOfTheDay() throws {
        let base = pack()
        var edits = Edits()
        let started = try start(&edits, base, at: "2030-04-02T18:00", newId: "owner-home-1")
        #expect(started == HomeStart(itemId: "owner-home-1", dayId: "d2", firstLegId: "owner-home-1#1"))
        let trip = apply(edits, to: base)
        #expect(trip.day(id: "d2")!.itemIds == ["lunch", "museum", "owner-home-1", "dinner"])
        #expect(trip.items["owner-home-1"]?.title == "Go home to Flat a")
        let journey = try #require(trip.journeys["owner-home-1"])
        #expect(journey.legs.map(\.id) == ["owner-home-1#1", "owner-home-1#2", "owner-home-1#3"])
        #expect(journey.legs.map(\.status) == [.active, .upcoming, .upcoming])
        #expect(trip.activeLeg?.itemId == "owner-home-1")
    }

    @Test func startingAgainReusesTheStepUnderWay() throws {
        let base = pack()
        var edits = Edits()
        try start(&edits, base, at: "2030-04-02T18:00", newId: "owner-home-1")
        try edits.markLegDone("owner-home-1#1", ofItem: "owner-home-1", activateNext: true)
        let again = try start(&edits, base, at: "2030-04-02T18:05", newId: "owner-home-2")
        #expect(again.itemId == "owner-home-1")
        #expect(homeSteps(edits, base) == ["owner-home-1"])
        #expect(edits.addedItems.filter { $0.item.id.hasPrefix(Edits.homeItemPrefix) }.count == 1)
        // A fresh journey: the walk done before is to do again, the first leg is active.
        #expect(apply(edits, to: base).journeys["owner-home-1"]?.legs.map(\.status) == [.active, .upcoming, .upcoming])
    }

    @Test func aFinishedGoHomeStepIsReusedToo() throws {
        let base = pack()
        var edits = Edits()
        try start(&edits, base, at: "2030-04-02T13:30", newId: "owner-home-1")
        #expect(apply(edits, to: base).day(id: "d2")!.itemIds == ["lunch", "owner-home-1", "museum", "dinner"])
        for leg in ["owner-home-1#1", "owner-home-1#2", "owner-home-1#3"] {
            try edits.markLegDone(leg, ofItem: "owner-home-1")
        }
        #expect(apply(edits, to: base).journeys["owner-home-1"]?.isFinished == true)
        // Out again in the evening and leaving early: the same step, moved to now.
        let again = try start(&edits, base, at: "2030-04-02T18:00", newId: "owner-home-2")
        #expect(again.itemId == "owner-home-1")
        let trip = apply(edits, to: base)
        #expect(trip.day(id: "d2")!.itemIds == ["lunch", "museum", "owner-home-1", "dinner"])
        #expect(trip.items["owner-home-2"] == nil)
        #expect(trip.journeys["owner-home-1"]?.isFinished == false)
        #expect(trip.journeys["owner-home-1"]?.activeLeg?.id == "owner-home-1#1")
    }

    @Test func theStaysOwnGoToStepTakesTheRouteOnCheckInDay() throws {
        let base = pack(goToToday: true)
        var edits = Edits()
        let started = try start(&edits, base, at: "2030-04-02T18:00", newId: "owner-home-1")
        #expect(started.itemId == "go-a")
        #expect(homeSteps(edits, base).isEmpty)
        #expect(apply(edits, to: base).journeys["go-a"]?.legs.first?.isActive == true)
    }

    @Test func unknownDayIsRefused() {
        var edits = Edits()
        #expect(throws: EditError.self) {
            try edits.startHome(legs: legs(), origin: origin, destination: home, target: target(), dayId: "nope",
                                now: Date(), newItemId: "owner-home-1", base: pack())
        }
    }
}

@Suite struct HomeRouteTests {
    let zone = TimeZone(identifier: "Asia/Tokyo")!

    func walk(_ minutes: Int) -> JourneyLeg {
        JourneyLeg(id: "w\(minutes)", kind: .walk, source: .router, minutes: minutes)
    }

    func ride(_ line: String?, departs: String, arrives: String) -> JourneyLeg {
        JourneyLeg(id: "r", kind: .ride, source: .router, line: line, departs: t(departs), arrives: t(arrives))
    }

    @Test func rideSummary() throws {
        let now = t("2030-04-02T17:30").instant
        let legs = [walk(6), ride("Midosuji Line", departs: "2030-04-02T17:41", arrives: "2030-04-02T17:58"), walk(5)]
        let summary = try #require(HomeRouteSummary.make(legs: legs, now: now))
        #expect(summary.leave == t("2030-04-02T17:35").instant)
        #expect(summary.arrive == t("2030-04-02T18:03").instant)
        #expect(summary.minutes == 33)
        #expect(summary.firstLine == "Midosuji Line")
        #expect(summary.firstDeparture == t("2030-04-02T17:41").instant)
        #expect(!summary.isWalkOnly)
        #expect(summary.detail(zone: zone) == "Midosuji Line · leave 5:35")
    }

    @Test func walkSummary() throws {
        let now = t("2030-04-02T17:30").instant
        let summary = try #require(HomeRouteSummary.make(legs: [walk(12)], now: now))
        #expect(summary.isWalkOnly)
        #expect(summary.minutes == 12)
        #expect(summary.detail(zone: zone) == "Walk · 12 min")
    }

    @Test func untimedRideUsesTheEstimate() throws {
        let now = t("2030-04-02T17:30").instant
        let legs = [walk(6), JourneyLeg(id: "r", kind: .ride, source: .mapkit), walk(5)]
        #expect(try #require(HomeRouteSummary.make(legs: legs, now: now)).minutes == nil)
        let estimated = try #require(HomeRouteSummary.make(legs: legs, now: now, estimateMinutes: 28))
        #expect(estimated.minutes == 28)
        #expect(estimated.arrive == t("2030-04-02T17:58").instant)
        #expect(HomeRouteSummary.make(legs: [], now: now) == nil)
    }

    @Test func exitAtTheStation() {
        let exits = ["Asakusa Station, exit A4 (Toei Asakusa Line)", "Asakusa Station, exit 2 (Ginza Line)",
                     "Kuramae Station, exit 1"]
        #expect(HomeRoute.exit(atStation: "Asakusa", line: "Ginza Line", exits: exits) == "Asakusa Station, exit 2 (Ginza Line)")
        #expect(HomeRoute.exit(atStation: "Asakusa Station", line: nil, exits: exits) == exits[0])
        #expect(HomeRoute.exit(atStation: "Kuramae", line: "Oedo Line", exits: exits) == "Kuramae Station, exit 1")
        #expect(HomeRoute.exit(atStation: "Ueno", line: "Ginza Line", exits: exits) == nil)
        #expect(HomeRoute.exit(atStation: "Asakusa", line: nil, exits: []) == nil)
    }

    @Test func legsAreRenumberedForTheItem() {
        let legs = HomeRoute.legs([walk(3), walk(4)], forItem: "owner-home-1")
        #expect(legs.map(\.id) == ["owner-home-1#1", "owner-home-1#2"])
    }
}
