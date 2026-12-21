import Foundation
import Testing
@testable import TripCore

/// The flight behind the widgets' flight card: how it is built from the trip, what it says at a
/// moment, which flight the widget shows, and the timeline entries it adds.
@Suite struct WidgetFlightTests {
    /// TA 9, Alpha (AAA, terminal 2) Sat 1 May 9:00 PM Tokyo time to Beta (BBB) Sun 2 May
    /// 5:30 AM Singapore time: 9 h 30 in the air, landing the next local day.
    func flightBooking(status: BookingStatus = .confirmed) -> Booking {
        Booking(
            id: "f1", provider: "Test Air", status: status, reference: "PNR123",
            details: .flight(FlightDetails(
                number: "TA 9", from: Airport(iata: "aaa", city: "Alpha", terminal: "Terminal 2"),
                to: Airport(iata: "BBB", city: "Beta"),
                scheduledDepart: t("2027-05-01T21:00"), scheduledArrive: t("2027-05-02T05:30", "Asia/Singapore"),
                seat: "14A")))
    }

    func trip(status: BookingStatus = .confirmed) -> EffectiveTrip {
        EffectiveTrip(pack: makePack(
            days: [
                Day(id: "d1", date: date("2027-05-01"), city: "Alpha", zone: "Asia/Tokyo", itemIds: ["lunch", "fly"]),
                Day(id: "d2", date: date("2027-05-02"), city: "Beta", zone: "Asia/Singapore", itemIds: ["museum"]),
            ],
            items: [
                fixed("lunch", "2027-05-01T12:00", "2027-05-01T13:00", place: "A"),
                fixed("fly", "2027-05-01T21:00", place: "B", booking: "f1", kind: .flight),
                fixed("museum", "2027-05-02T10:00", "2027-05-02T12:00", place: "A", zone: "Asia/Singapore"),
            ],
            bookings: [flightBooking(status: status)]))
    }

    func snapshot(status: BookingStatus = .confirmed) throws -> WidgetSnapshot {
        try #require(WidgetSnapshot.make(from: trip(status: status), generatedAt: Date(timeIntervalSince1970: 0)))
    }

    func at(_ local: String, _ zone: String = "Asia/Tokyo") -> Date { t(local, zone).instant }

    /// A hand-made flight from `depart` (Tokyo) lasting `hours`.
    func flight(_ number: String, from: String, to: String, depart: String, hours: Double, leaveBy: Date? = nil) -> WidgetFlight {
        let start = at(depart)
        return WidgetFlight(
            airline: "Air", number: number, from: .init(code: from, city: from.capitalized, at: start, zone: "Asia/Tokyo"),
            to: .init(code: to, city: to.capitalized, at: start.addingTimeInterval(hours * 3600), zone: "Asia/Tokyo"),
            leaveBy: leaveBy)
    }

    func step(_ id: String, day: String, _ flight: WidgetFlight? = nil, kind: WidgetStep.Kind = .item,
              start: String? = nil, status: WidgetStep.Status = .upcoming) -> WidgetStep {
        WidgetStep(id: id, dayId: day, kind: kind, title: id, symbol: "", start: flight?.from.at ?? start.map { at($0) },
                   end: flight?.to.at, leaveBy: flight?.leaveBy, status: status, flight: flight)
    }

    func day(_ id: String, _ date: String, _ steps: [WidgetStep]) -> WidgetDay {
        WidgetDay(id: id, date: CalendarDate(date)!, number: 1, city: "", zone: "Asia/Tokyo",
                  start: at("\(date)T00:00"), end: at("\(CalendarDate(date)!.adding(days: 1))T00:00"), steps: steps)
    }

    func snapshot(_ days: [WidgetDay]) -> WidgetSnapshot {
        WidgetSnapshot(generatedAt: at("2027-05-01T00:00"), tripTitle: "T", tripStart: days[0].start,
                       tripEnd: days[days.count - 1].end, days: days)
    }

    // MARK: Building

    @Test func theTakeOffStepCarriesTheFlight() throws {
        let snap = try snapshot()
        let fly = try #require(snap.days[0].steps.first { $0.id == "fly" })
        let flight = try #require(fly.flight)
        #expect(flight.airline == "Test Air" && flight.number == "TA 9")
        #expect(flight.from.code == "AAA" && flight.from.city == "Alpha" && flight.from.terminal == "2")
        #expect(flight.to.code == "BBB" && flight.to.city == "Beta" && flight.to.terminal == nil)
        #expect(flight.from.at == at("2027-05-01T21:00") && flight.from.zone == "Asia/Tokyo")
        #expect(flight.to.at == at("2027-05-02T05:30", "Asia/Singapore") && flight.to.zone == "Asia/Singapore")
        #expect(flight.seat == "14A" && flight.gate == nil)
        #expect(flight.leaveBy == fly.leaveBy && flight.leaveBy != nil)
        #expect(flight.from.timeText == "9:00 PM" && flight.to.timeText == "5:30 AM")
        // The landing row on the next day does not repeat it; other steps have none.
        let landing = try #require(snap.days[1].steps.first { $0.kind == .landing })
        #expect(landing.flight == nil)
        #expect(snap.days.flatMap(\.steps).filter { $0.flight != nil }.map(\.id) == ["fly"])
        #expect(snap.flightSteps.map(\.id) == ["fly"])
    }

    @Test func aCancelledFlightHasNoCard() throws {
        #expect(try snapshot(status: .cancelled).days.flatMap(\.steps).allSatisfy { $0.flight == nil })
    }

    @Test func theFlightCarriesNoBookingReference() throws {
        let text = try #require(String(data: try JSONEncoder().encode(try snapshot()), encoding: .utf8))
        #expect(text.contains("TA 9"))
        #expect(!text.contains("PNR123"))
    }

    @Test func snapshotsWithoutTheFlightStillDecode() throws {
        // A step as written before `flight` existed.
        let old = #"{"id":"a","dayId":"d","kind":"item","title":"T","symbol":"airplane","status":"upcoming","isTimeNotSet":false}"#
        let step = try JSONDecoder().decode(WidgetStep.self, from: Data(old.utf8))
        #expect(step.flight == nil && step.title == "T")
        // A flight with only what is always known.
        let bare = #"{"number":"TA 9","from":{"code":"AAA","city":"Alpha","at":0,"zone":"Asia/Tokyo"},"to":{"code":"BBB","city":"Beta","at":3600,"zone":"Asia/Tokyo"}}"#
        let flight = try JSONDecoder().decode(WidgetFlight.self, from: Data(bare.utf8))
        #expect(flight.airline == nil && flight.seat == nil && flight.gate == nil && flight.leaveBy == nil && flight.from.terminal == nil)
        // And a round trip keeps everything.
        let snap = try snapshot()
        #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snap)) == snap)
    }

    // MARK: Reading it at a moment

    @Test func phaseProgressDurationAndNextDay() throws {
        let flight = try #require(try snapshot().flightSteps.first?.flight)
        #expect(flight.duration == 9.5 * 3600)
        #expect(flight.durationText == "9 h 30")
        #expect(flight.arrivalDayOffset == 1 && flight.arrivalDayOffsetText == "+1")
        #expect(flight.departDateText == "Sat 1 May")

        #expect(flight.phase(at: at("2027-05-01T20:00")) == .upcoming)
        #expect(flight.phase(at: at("2027-05-01T20:20")) == .boarding)
        #expect(flight.phase(at: at("2027-05-01T21:00")) == .inAir)
        #expect(flight.phase(at: flight.to.at) == .landed)

        #expect(flight.progress(at: at("2027-05-01T20:00")) == 0)
        #expect(abs(flight.progress(at: flight.from.at.addingTimeInterval(9.5 * 3600 / 4)) - 0.25) < 0.0001)
        #expect(flight.progress(at: flight.to.at.addingTimeInterval(60)) == 1)

        // Same local day: no mark. Back across the date line: a day earlier.
        let short = self.flight("S", from: "AAA", to: "BBB", depart: "2027-05-01T09:00", hours: 2)
        #expect(short.arrivalDayOffset == 0 && short.arrivalDayOffsetText == nil)
        var west = short
        west.to.zone = "Pacific/Honolulu"
        #expect(west.arrivalDayOffset == -1 && west.arrivalDayOffsetText == "\u{2212}1")
    }

    @Test func shortDurations() {
        #expect(WidgetText.shortDuration(8 * 3600 + 20 * 60) == "8 h 20")
        #expect(WidgetText.shortDuration(4 * 3600 + 3 * 60) == "4 h 03")
        #expect(WidgetText.shortDuration(3 * 3600) == "3 h")
        #expect(WidgetText.shortDuration(45 * 60) == "45 min")
        #expect(WidgetText.shortDuration(44 * 60 + 10) == "45 min")
    }

    @Test func statusAndCountdownWords() {
        let leave = at("2027-05-01T17:50")
        let flight = flight("SA 1", from: "AAA", to: "BBB", depart: "2027-05-01T20:50", hours: 8 + 1.0 / 3, leaveBy: leave)
        func status(_ local: String) -> String { WidgetText.flightStatus(flight, leaveBy: leave, at: at(local)) }
        func countdown(_ local: String) -> String? { WidgetText.flightCountdown(flight, leaveBy: leave, at: at(local)) }

        #expect(status("2027-04-28T10:00") == "In 3 days")
        #expect(status("2027-04-30T10:00") == "Tomorrow")
        #expect(status("2027-05-01T09:00") == "Leave by 5:50 PM")
        #expect(status("2027-05-01T15:55") == "Leave in 1 h 55")
        #expect(status("2027-05-01T17:55") == "Leave now")
        #expect(status("2027-05-01T18:30") == "Departs in 2 h 20")
        #expect(status("2027-05-01T20:25") == "Boarding")
        #expect(status("2027-05-02T01:00") == "In the air")
        #expect(status("2027-05-02T05:15") == "Landed")

        #expect(countdown("2027-05-01T09:00") == nil)
        #expect(countdown("2027-05-01T15:55") == "Takes off in 4 h 55")
        #expect(countdown("2027-05-01T18:30") == nil)
        #expect(countdown("2027-05-01T20:25") == "Takes off in 25 min")
        #expect(countdown("2027-05-01T21:00") == "Lands 5:10 AM")
        #expect(countdown("2027-05-02T01:30") == "Lands in 3 h 40")
        #expect(countdown("2027-05-02T05:15") == nil)

        // No leave-by (a connection): the chip counts down to take-off.
        #expect(WidgetText.flightStatus(flight, leaveBy: nil, at: at("2027-05-01T16:47")) == "Departs in 4 h 03")
        #expect(WidgetText.flightStatus(flight, leaveBy: nil, at: at("2027-05-01T09:00")) == "Departs 8:50 PM")
    }

    // MARK: Which flight the widget shows

    @Test func theFlightInFocusOrUnderWayIsShown() {
        let out = flight("SA 1", from: "AAA", to: "BBB", depart: "2027-05-01T20:00", hours: 8)
        let snap = snapshot([
            day("d1", "2027-05-01", [step("lunch", day: "d1", start: "2027-05-01T12:00"), step("fly", day: "d1", out)]),
            day("d2", "2027-05-02", [step("land", day: "d2", kind: .landing, start: "2027-05-02T04:00"),
                                     step("train", day: "d2", kind: .ride, start: "2027-05-02T05:00"),
                                     step("hotel", day: "d2", start: "2027-05-02T09:00")]),
        ])
        // Lunch first; then the flight is next; boarding; in the air past midnight; landed.
        #expect(snap.flightFocus(at: at("2027-05-01T11:00")) == nil)
        #expect(snap.flightFocus(at: at("2027-05-01T15:00"))?.id == "fly")
        #expect(snap.flightFocus(at: at("2027-05-01T19:30"))?.id == "fly")
        #expect(snap.flightFocus(at: at("2027-05-02T01:00"))?.id == "fly")
        #expect(snap.flightFocus(at: at("2027-05-02T04:20"))?.id == "fly")
        #expect(snap.flightFocus(at: at("2027-05-02T04:31")) == nil)
        // After landing: the step after it, past its landing row.
        #expect(snap.step(after: snap.flightSteps[0])?.step.id == "train")
    }

    @Test func aJourneyToTheAirportLeadsToItsFlight() {
        let out = flight("SA 1", from: "AAA", to: "BBB", depart: "2027-05-01T20:00", hours: 8)
        var arrival = step("arrival:fly", day: "d1", out, kind: .arrival)
        arrival.start = nil
        let snap = snapshot([day("d1", "2027-05-01", [
            step("walk", day: "d1", kind: .walk, start: "2027-05-01T16:00"),
            step("ride", day: "d1", kind: .ride, start: "2027-05-01T16:10"),
            arrival,
        ])])
        #expect(snap.flightFocus(at: at("2027-05-01T15:00"))?.id == "arrival:fly")
    }

    @Test func aFlightOnALaterDayWaitsUntilTheDayBefore() {
        let later = flight("SA 1", from: "AAA", to: "BBB", depart: "2027-05-03T20:00", hours: 8)
        let snap = snapshot([
            day("d1", "2027-05-01", [step("walk", day: "d1", start: "2027-05-01T09:00", status: .done)]),
            day("d2", "2027-05-02", []),
            day("d3", "2027-05-03", [step("fly", day: "d3", later)]),
        ])
        #expect(snap.moment(at: at("2027-05-01T12:00")).next?.id == "fly")
        #expect(snap.flightFocus(at: at("2027-05-01T12:00")) == nil)
        #expect(snap.flightFocus(at: at("2027-05-02T21:00"))?.id == "fly")
    }

    @Test func aConnectionIsTheFlightBeforeLandingWhereThisOneLeaves() throws {
        let first = flight("SA 1", from: "AAA", to: "HUB", depart: "2027-05-01T08:00", hours: 6)
        let second = flight("XY 8", from: "HUB", to: "BBB", depart: "2027-05-01T19:50", hours: 9)
        let far = flight("XY 9", from: "BBB", to: "HUB", depart: "2027-05-04T10:00", hours: 9)
        let snap = snapshot([
            day("d1", "2027-05-01", [step("one", day: "d1", first, status: .done), step("two", day: "d1", second)]),
            day("d4", "2027-05-04", [step("back", day: "d4", far)]),
        ])
        let connection = try #require(snap.connection(before: snap.flightSteps[1]))
        #expect(connection.city == "Hub" && connection.layover == 5 * 3600 + 50 * 60)
        #expect(snap.connection(before: snap.flightSteps[0]) == nil)
        // Landed somewhere else, or more than a day earlier: no connection.
        let back = flight("ZZ 1", from: "HUB", to: "CCC", depart: "2027-05-06T10:00", hours: 2)
        let later = snapshot([day("d6", "2027-05-06", [step("z", day: "d6", back)])] + snap.days)
        #expect(later.connection(before: later.days[0].steps[0]) == nil)
    }

    // MARK: Timeline

    @Test func theTimelineMarksBoardingTakeOffLandingAndTheWayThere() {
        let leave = at("2027-05-01T17:00")
        let out = flight("SA 1", from: "AAA", to: "BBB", depart: "2027-05-01T20:00", hours: 8, leaveBy: leave)
        let snap = snapshot([day("d1", "2027-05-01", [step("fly", day: "d1", out)])])
        let dates = snap.timelineDates(from: at("2027-05-01T10:00").addingTimeInterval(20), limit: 2000)
        #expect(dates == dates.sorted() && Set(dates).count == dates.count)
        for mark in ["2027-05-01T19:20", "2027-05-01T20:00", "2027-05-02T04:00", "2027-05-02T04:30", "2027-05-01T17:00"] {
            #expect(dates.contains(at(mark)), "missing \(mark)")
        }
        // Every minute in the six hours before leaving and before landing; the plane moves every 10.
        #expect(dates.contains(at("2027-05-01T11:01")) && dates.contains(at("2027-05-01T16:59")))
        #expect(dates.contains(at("2027-05-01T21:10")) && !dates.contains(at("2027-05-01T21:11")))
        #expect(dates.contains(at("2027-05-02T03:59")))
    }
}
