import Foundation
import Testing
@testable import TripCore

/// The snapshot the widgets read, what it shows at a moment, its timeline, and the Live Activity
/// content for the leg under way.
@Suite struct WidgetSnapshotTests {
    let origin = JourneyStop(name: "Origin", lat: 35.0, lon: 135.0, placeId: "A")
    let far = JourneyStop(name: "Far", lat: 35.2, lon: 135.0, placeId: "FAR")
    let stationA = JourneyStop(name: "Alpha Station", lat: 35.002, lon: 135.0, isStation: true)
    let stationB = JourneyStop(name: "Beta Station", lat: 35.198, lon: 135.0, isStation: true)

    var pack: Pack {
        var start = fixed("start", "2027-05-01T09:00", "2027-05-01T10:00", place: "A")
        start.notes = "Door code 4321"
        return makePack(
            days: [
                Day(id: "d1", date: date("2027-05-01"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["start", "go", "late"]),
                Day(id: "d2", date: date("2027-05-02"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["tomorrow"]),
            ],
            items: [
                start,
                fixed("go", "2027-05-01T12:00", "2027-05-01T13:00", place: "FAR"),
                fixed("late", "2027-05-01T18:00", "2027-05-01T19:00", place: "FAR"),
                fixed("tomorrow", "2027-05-02T10:00", place: "FAR"),
            ],
            bookings: [stayBooking("s1", checkIn: "2027-05-01T15:00", checkOut: "2027-05-03T10:00")])
    }

    func edits(active: String? = nil, done: [String] = []) throws -> Edits {
        var edits = Edits()
        try edits.setJourney(Journey(origin: origin, destination: far, legs: [
            JourneyLeg(id: "go#1", kind: .walk, source: .router, from: origin, to: stationA, minutes: 5),
            JourneyLeg(id: "go#2", kind: .ride, source: .router, from: stationA, to: stationB, line: "Skyliner",
                       lineColor: "#1F4AA8", direction: "Beta", stops: 3,
                       departs: t("2027-05-01T11:30"), arrives: t("2027-05-01T11:50")),
            JourneyLeg(id: "go#3", kind: .walk, source: .router, from: stationB, to: far, minutes: 8),
        ]), forItem: "go", base: pack)
        for id in done { try edits.markStepDone(id, base: pack) }
        if let active { try edits.activateLeg(active, ofItem: "go") }
        return edits
    }

    func snapshot(_ edits: Edits) throws -> WidgetSnapshot {
        try #require(WidgetSnapshot.make(from: apply(edits, to: pack), generatedAt: Date(timeIntervalSince1970: 0)))
    }

    func at(_ local: String) -> Date { t(local).instant }

    // MARK: Building

    @Test func daysHoldTheirStepsWithTimesTitlesAndTonightsStay() throws {
        let snap = try snapshot(edits())
        #expect(snap.tripTitle == "Test trip")
        #expect(snap.tripStart == at("2027-05-01T00:00"))
        #expect(snap.tripEnd == at("2027-05-03T00:00"))
        #expect(snap.departure?.id == "start")

        let day = snap.days[0]
        #expect(day.number == 1 && day.city == "Tokyo")
        // Free time and transfers are left out; the journey's legs come before its arrival.
        #expect(day.steps.map(\.id) == ["start", "go#1", "go#2", "go#3", "arrival:go", "late"])
        #expect(day.steps.map(\.kind) == [.item, .walk, .ride, .walk, .arrival, .item])

        let ride = day.steps[2]
        #expect(ride.title == "Skyliner to Beta Station")
        #expect(ride.timeText == "11:30 AM" && ride.start == at("2027-05-01T11:30") && ride.end == at("2027-05-01T11:50"))
        #expect(ride.detail == "from Alpha Station · toward Beta · 3 stops")
        #expect(ride.lineColor == "#1F4AA8")
        // The walk before the timed ride is counted back from its departure; the one after follows on.
        #expect(day.steps[1].start == at("2027-05-01T11:25") && day.steps[1].leaveBy == at("2027-05-01T11:25"))
        #expect(day.steps[3].start == at("2027-05-01T11:50") && day.steps[3].end == at("2027-05-01T11:58"))

        let stay = try #require(day.stay)
        #expect(stay.name == "Stay s1" && stay.checkInText == "3:00 PM" && stay.isCheckInNight)
        #expect(snap.days[1].stay?.isCheckInNight == false)
    }

    @Test func snapshotCarriesNoPrivateDetails() throws {
        let data = try JSONEncoder().encode(try snapshot(edits()))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("4321"))
        #expect(!text.contains("1 Test Street"))
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        #expect(decoded == (try snapshot(edits())))
    }

    @Test func cancelledStaysAndTripsWithoutDaysAreLeftOut() throws {
        var cancelled = pack
        cancelled.bookings = [stayBooking("s1", checkIn: "2027-05-01T15:00", checkOut: "2027-05-03T10:00", status: .cancelled)]
        let snap = try #require(WidgetSnapshot.make(from: EffectiveTrip(pack: cancelled), generatedAt: Date()))
        #expect(snap.days.allSatisfy { $0.stay == nil })
        var empty = pack
        empty.trip.days = []
        #expect(WidgetSnapshot.make(from: EffectiveTrip(pack: empty), generatedAt: Date()) == nil)
    }

    // MARK: Moments

    @Test func beforeTheTripTheCountdownRunsToTheFirstTimedStep() throws {
        let moment = try snapshot(edits()).moment(at: at("2027-04-28T12:00"))
        #expect(moment.phase == .beforeTrip)
        #expect(moment.next?.id == "start")
        #expect(moment.stay?.name == "Stay s1")
        #expect(WidgetText.untilTrip(at("2027-05-01T00:00"), from: at("2027-04-28T12:00"), zone: TimeZone(identifier: "Asia/Tokyo")!) == "in 3 days")
    }

    @Test func nextFollowsTheClockWhenNothingIsTickedOff() throws {
        let snap = try snapshot(edits())
        // During a timed item it is still the one to show.
        #expect(snap.moment(at: at("2027-05-01T09:30")).next?.id == "start")
        let later = snap.moment(at: at("2027-05-01T10:30"))
        #expect(later.phase == .during && later.day?.id == "d1" && later.current == nil)
        #expect(later.next?.id == "go#1")
        #expect(WidgetText.countdown(for: try #require(later.next), at: at("2027-05-01T10:30")) == "Leave in 55 min")
        // After the day's last step: the first step of the next day.
        #expect(snap.moment(at: at("2027-05-01T20:00")).next?.id == "tomorrow")
        #expect(snap.moment(at: at("2027-05-03T01:00")).phase == .afterTrip)
    }

    @Test func theStepUnderWayLeadsAndNextIsTheOneAfterIt() throws {
        let snap = try snapshot(edits(active: "go#2", done: ["start"]))
        // Even on the next morning the day of the active step is shown.
        let moment = snap.moment(at: at("2027-05-01T11:40"))
        #expect(moment.current?.id == "go#2" && moment.current?.status == .active)
        #expect(moment.next?.id == "go#3")
        #expect(moment.day?.doneCount == 1)
        #expect(snap.moment(at: at("2027-05-03T08:00")).phase == .during)
    }

    @Test func aFinishedStepMovesNextPastEarlierOnes() throws {
        // "late" done: nothing before it is next any more, even though "go" is still ahead.
        var edits = try edits()
        try edits.markStepDone("late", base: pack)
        let snap = try snapshot(edits)
        #expect(snap.moment(at: at("2027-05-01T08:00")).next?.id == "tomorrow")
    }

    @Test func anUntimedStepIsNextUntilALaterTimedStepStarts() {
        let steps = [
            WidgetStep(id: "a", dayId: "d", kind: .item, title: "A", symbol: "", start: at("2027-05-01T09:00"), end: at("2027-05-01T10:00")),
            WidgetStep(id: "plan", dayId: "d", kind: .item, title: "Plan", symbol: "", isTimeNotSet: true),
            WidgetStep(id: "b", dayId: "d", kind: .item, title: "B", symbol: "", start: at("2027-05-01T15:00")),
        ]
        #expect(WidgetSnapshot.nextStep(in: steps, at: at("2027-05-01T11:00"))?.id == "plan")
        // A step with no end is "now" for a few minutes after its start, then it has passed.
        #expect(WidgetSnapshot.nextStep(in: steps, at: at("2027-05-01T15:02"))?.id == "b")
        #expect(WidgetSnapshot.nextStep(in: steps, at: at("2027-05-01T15:30")) == nil)
        #expect(WidgetText.countdown(for: steps[1], at: at("2027-05-01T11:00")) == "Time not set")
    }

    // MARK: Timeline and words

    @Test func timelineHasEveryMinuteFirstThenStepBoundaries() throws {
        let snap = try snapshot(edits())
        let now = at("2027-05-01T10:00").addingTimeInterval(20)
        let dates = snap.timelineDates(from: now, minuteWindow: 30 * 60, horizon: 12 * 3600)
        #expect(dates.first == now)
        #expect(dates == dates.sorted() && Set(dates).count == dates.count)
        #expect(dates[1] == at("2027-05-01T10:01"))
        #expect(dates.contains(at("2027-05-01T10:30")) && !dates.contains(at("2027-05-01T10:31")))
        for boundary in ["2027-05-01T11:25", "2027-05-01T11:50", "2027-05-01T11:58", "2027-05-01T18:00", "2027-05-01T19:00"] {
            #expect(dates.contains(at(boundary)), "missing \(boundary)")
        }
        #expect(!dates.contains(at("2027-05-02T10:00")))
        #expect(snap.timelineDates(from: now, limit: 10).count == 10)
    }

    @Test func beforeTripTimelineKeepsTheHeroFresh() {
        let flight = WidgetStep(id: "f", dayId: "d", kind: .item, title: "F", symbol: "", start: at("2027-05-01T20:50"))
        let day = WidgetDay(id: "d", date: CalendarDate("2027-05-01")!, number: 1, city: "", zone: "UTC",
                            start: at("2027-05-01T00:00"), end: at("2027-05-02T00:00"), steps: [flight])
        let snap = WidgetSnapshot(generatedAt: at("2027-04-30T00:00"), tripTitle: "T", tripStart: at("2027-05-01T00:00"),
                                  tripEnd: at("2027-05-02T00:00"), departure: flight, days: [day])
        let now = at("2027-04-30T22:30")
        let dates = snap.timelineDates(from: now)
        // Hourly while far off, every minute for the last 3 hours, and no per-minute run from now.
        #expect(dates.contains(at("2027-05-01T11:50")))
        #expect(dates.contains(at("2027-05-01T17:50")) && dates.contains(at("2027-05-01T17:51")))
        #expect(!dates.contains(at("2027-04-30T22:31")))
        #expect(dates.count < 300)
        let zone = TimeZone(identifier: "UTC")!
        #expect(WidgetText.heroCountdown(to: flight.start!, from: at("2027-05-01T15:55"), zone: zone) == "about 5 h")
        #expect(WidgetText.heroCountdown(to: flight.start!, from: at("2027-05-01T18:00"), zone: zone) == "2 h 50 min")
        #expect(WidgetText.heroCountdown(to: flight.start!, from: at("2027-04-28T10:00"), zone: zone) == "3 days")
    }

    @Test func countdownWords() {
        #expect(WidgetText.duration(12 * 60) == "12 min")
        #expect(WidgetText.duration(65 * 60) == "1 h 5 min")
        #expect(WidgetText.duration(120 * 60) == "2 h")
        let step = WidgetStep(id: "s", dayId: "d", kind: .item, title: "S", symbol: "",
                              start: at("2027-05-01T14:05"), leaveBy: at("2027-05-01T13:53"))
        #expect(WidgetText.countdown(for: step, at: at("2027-05-01T13:41")) == "Leave in 12 min")
        #expect(WidgetText.countdown(for: step, at: at("2027-05-01T13:55")) == "Leave now")
        #expect(WidgetText.countdown(for: step, at: at("2027-05-01T14:10")) == "Now")
        let landing = WidgetStep(id: "l", dayId: "d", kind: .landing, title: "L", symbol: "", start: at("2027-05-01T13:10"))
        #expect(WidgetText.countdown(for: landing, at: at("2027-05-01T12:30")) == "Lands in 40 min")
    }

    // MARK: Live Activity

    @Test func liveContentDescribesTheActiveRide() throws {
        let trip = apply(try edits(active: "go#2", done: ["start"]), to: pack)
        let content = try #require(LiveLegContent.make(trip: trip, now: at("2027-05-01T11:20")))
        #expect(content.legId == "go#2" && content.itemId == "go" && content.dayId == "d1")
        #expect(content.title == "Skyliner to Beta Station" && content.kind == "ride")
        #expect(content.departs == at("2027-05-01T11:30") && content.arrives == at("2027-05-01T11:50"))
        #expect(content.stopsLeft == 1)
        #expect(content.legIndex == 1 && content.legCount == 3)
        #expect(content.segments.map(\.status) == ["upcoming", "active", "upcoming"])
        #expect(content.segments[1].color == "#1F4AA8")
        #expect(content.nextTitle == "Walk to Far")
        #expect(content.journeyArrives == at("2027-05-01T11:58"))
        // Once under way the departure is no longer shown.
        #expect(LiveLegContent.make(trip: trip, now: at("2027-05-01T11:35"))?.departs == nil)
    }

    @Test func aWalkEndsItsLengthAfterItWasStarted() throws {
        let trip = apply(try edits(active: "go#3"), to: pack)
        let content = try #require(LiveLegContent.make(trip: trip, now: at("2027-05-01T11:52"), startedAt: at("2027-05-01T11:52")))
        #expect(content.arrives == at("2027-05-01T12:00"))
        #expect(content.detail == "8 min walk")
        #expect(content.nextTitle == "FAR")
        #expect(LiveLegContent.make(trip: apply(try edits(), to: pack), now: Date()) == nil)
    }
}
