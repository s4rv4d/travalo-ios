import Foundation
import Testing
@testable import TripCore

/// The Now card must be internally consistent: its "leave by", its countdown label and its
/// countdown target are one instant, and an item where you already are counts down to its start.
@Suite struct NowCardTests {
    let trip: EffectiveTrip

    init() throws {
        trip = EffectiveTrip(pack: try loadFixture())
    }

    func jst(_ local: String) -> Date { t(local).instant }

    /// Test clock 15 Mar 06:30 on a phone in India (10:00 in Tokyo), the morning of a check-out.
    /// The check-out time no longer drives the card: "Leave the hotel" only orders the day, so the
    /// next thing is the booked train with its own leave-by.
    @Test func checkOutTimeDoesNotDriveTheCard() throws {
        let now = t("2027-03-15T06:30", "Asia/Kolkata").instant
        #expect(now == jst("2027-03-15T10:00"))
        let state = try #require(timeline(trip: trip, now: now).state(at: now))

        let next = try #require(state.next)
        #expect(next.id == "i-train-kyoto")
        #expect(next.stayRole == nil)
        #expect(state.leaveBy == next.leaveBy)
        #expect(state.countdownTarget != jst("2027-03-15T11:00"))
    }

    /// Whatever the moment, a "leave by" countdown runs to the same instant the card shows as
    /// "leave by", and an item where you already are never has a leave-by.
    @Test func countdownAndLeaveByAgreeAcrossTheWholeTrip() {
        let states = timeline(trip: trip, now: t("2027-03-09T00:00").instant)
        #expect(states.count > 20)
        for state in states {
            #expect(state.leaveBy == state.next?.leaveBy)
            if state.countdown == .leaveBy {
                #expect(state.countdownTarget == state.leaveBy)
                #expect(state.countdownTarget == state.next?.leaveBy)
            }
            if let next = state.next, next.isAlreadyThere {
                #expect(state.leaveBy == nil)
                #expect(state.phase != .leaveNow)
            }
        }
        // Stays: "Leave" steps never show up, "Go to" steps (and the plan whose time is not set)
        // never have a leave-by or a countdown.
        #expect(!states.contains { $0.next?.stayRole == .leave })
        let goTo = states.filter { $0.next?.isUntimed == true }
        // On 18 Mar the train back (time not set) and "Go to" Hotel Sora come up at the same
        // moment after check-out, so the card names the train.
        #expect(Set(goTo.compactMap { $0.next?.id }) == ["i-checkin-asakusa", "i-checkin-kyoto", "i-train-back"])
        #expect(goTo.allSatisfy { $0.leaveBy == nil && $0.countdown == nil && $0.countdownTarget == nil })
    }

    @Test func secondItemAtTheSamePlaceHasNoLegOrLeaveBy() {
        let (trip, day) = oneDayTrip([
            fixed("lunch", "2027-05-01T12:00", "2027-05-01T13:00", place: "B"),
            fixed("talk", "2027-05-01T15:00", "2027-05-01T16:00", place: "B"),
            flexible("coffee", 30, place: "B"),
        ])
        let entries = schedule(day, in: trip).entries
        #expect(entries.map(\.isAlreadyThere) == [false, true, true])
        #expect(entries[1].legBefore == nil)
        #expect(entries[1].leaveBy == nil)
        #expect(entries[1].bufferMinutes == 0)
        #expect(entries[2].leaveBy == nil)
        // The free time before "talk" runs right up to its start.
        #expect(schedule(day, in: trip).freeBlocks.first { $0.beforeItemId == "talk" }?.end == t("2027-05-01T15:00"))

        let state = timeline(trip: trip, now: t("2027-05-01T14:00").instant).first
        #expect(state?.next?.id == "talk")
        #expect(state?.countdown == .start)
        #expect(state?.countdownTarget == t("2027-05-01T15:00").instant)
    }

    @Test func checkInAndCheckOutGetNoReminders() throws {
        let all = Dictionary(uniqueKeysWithValues: notifications(for: trip, now: jst("2027-03-14T13:00")).map { ($0.id, $0) })
        #expect(all["i-checkout-asakusa.leaveNow"] == nil)
        #expect(all["i-checkout-asakusa.getReady"] == nil)
        #expect(all["i-checkin-kyoto.leaveNow"] == nil)
        #expect(all["b-stay-kyoto.checkInOpens"] == nil)
        // A fixed item where you already are still gets its "Coming up" reminder.
        let (trip, _) = oneDayTrip([
            fixed("lunch", "2027-05-01T12:00", "2027-05-01T13:00", place: "B"),
            fixed("talk", "2027-05-01T15:00", "2027-05-01T16:00", place: "B"),
        ])
        let talk = try #require(notifications(for: trip, now: t("2027-05-01T08:00").instant).first { $0.id == "talk.leaveNow" })
        #expect(talk.fireAt == t("2027-05-01T14:55").instant)
        #expect(talk.title == "Coming up: talk")
    }
}

@Suite struct EstimateCapTests {
    /// B to A stored as 300 minutes, so A to B is a 300-minute estimate.
    let longReverse = TransitLeg(id: "slow", fromPlaceId: "B", toPlaceId: "A", mode: .bus, minutes: 300, source: .pack)

    @Test func anEstimateNeverPutsLeaveByMoreThanTwoHoursEarly() throws {
        let (trip, day) = oneDayTrip([
            fixed("a", "2027-05-01T08:00", "2027-05-01T09:00", place: "A"),
            fixed("b", "2027-05-01T18:00", place: "B"),
        ], legs: [longReverse])
        let b = schedule(day, in: trip).entries[1]
        #expect(b.legBefore?.source == .estimate)
        #expect(b.legBefore?.minutes == 300)  // the leg itself is reported as estimated
        #expect(b.travelIsEstimate)
        #expect(b.leaveBy == t("2027-05-01T16:00").instant)  // 18:00 - 115 - 5, not 12:55

        let state = try #require(timeline(trip: trip, now: t("2027-05-01T10:00").instant).first)
        #expect(state.next?.id == "b")
        #expect(state.leaveBy == t("2027-05-01T16:00").instant)
        #expect(state.countdownTarget == state.leaveBy)
        #expect(state.travelIsEstimate)
    }

    @Test func aStoredLegIsNotCapped() {
        let stored = TransitLeg(id: "slow", fromPlaceId: "A", toPlaceId: "B", mode: .bus, minutes: 300, source: .pack)
        let (trip, day) = oneDayTrip([
            fixed("a", "2027-05-01T08:00", "2027-05-01T09:00", place: "A"),
            fixed("b", "2027-05-01T18:00", place: "B"),
        ], legs: [stored])
        let b = schedule(day, in: trip).entries[1]
        #expect(!b.travelIsEstimate)
        #expect(b.leaveBy == t("2027-05-01T12:55").instant)
        #expect(timeline(trip: trip, now: t("2027-05-01T10:00").instant).first?.travelIsEstimate == false)
    }

    @Test func theAirportBufferIsKeptAndTheEstimateCappedOnTop() {
        let flight = flightBooking("fl", status: .confirmed, depart: "2027-05-01T20:00", arrive: "2027-05-01T23:00")
        let (trip, day) = oneDayTrip([
            fixed("a", "2027-05-01T08:00", "2027-05-01T09:00", place: "B"),
            fixed("fly", "2027-05-01T20:00", "2027-05-01T23:00", place: "A", booking: "fl", kind: .flight),
        ], bookings: [flight], legs: [TransitLeg(id: "r", fromPlaceId: "A", toPlaceId: "B", mode: .bus, minutes: 300, source: .pack)])
        let fly = schedule(day, in: trip).entries[1]
        #expect(fly.bufferMinutes == 180)
        #expect(fly.leaveBy == t("2027-05-01T15:00").instant)  // 20:00 - 120 (capped) - 180
    }

    @Test func noCapRestoresTheFullEstimate() {
        var options = ScheduleOptions()
        options.maxEstimatedLeadMinutes = nil
        let (trip, day) = oneDayTrip([
            fixed("a", "2027-05-01T08:00", "2027-05-01T09:00", place: "A"),
            fixed("b", "2027-05-01T18:00", place: "B"),
        ], legs: [longReverse])
        #expect(schedule(day, in: trip, options: options).entries[1].leaveBy == t("2027-05-01T12:55").instant)
    }
}

@Suite struct FreeBlockThresholdTests {
    func blocks(_ schedule: DaySchedule) -> [String] {
        schedule.freeBlocks.map { "\(hhmm($0.start))-\(hhmm($0.end))" }
    }

    @Test func gapsShorterThanAnHourAreNotFreeTime() {
        let (trip, day) = oneDayTrip([
            fixed("a", "2027-05-01T09:00", "2027-05-01T11:00", place: "A"),
            fixed("b", "2027-05-01T11:38", "2027-05-01T13:00", place: "A"),   // 38 min gap
            fixed("c", "2027-05-01T14:00", "2027-05-01T21:30", place: "A"),   // 60 min gap
        ])
        #expect(ScheduleOptions.standard.minimumFreeMinutes == 60)
        #expect(blocks(schedule(day, in: trip)) == ["13:00-14:00"])

        var loose = ScheduleOptions()
        loose.minimumFreeMinutes = 30
        #expect(blocks(schedule(day, in: trip, options: loose)) == ["11:00-11:38", "13:00-14:00", "21:30-22:00"])
    }
}

@Suite struct ZoneNameTests {
    @Test func cityPartOfTheIdentifierElseTheOffset() {
        let instant = t("2027-03-15T12:00").instant
        #expect(LocalTime.friendlyZoneName("Asia/Tokyo", at: instant) == "Tokyo")
        #expect(LocalTime.friendlyZoneName("Asia/Kolkata", at: instant) == "Kolkata")
        #expect(LocalTime.friendlyZoneName("America/Argentina/Buenos_Aires", at: instant) == "Buenos Aires")
        #expect(LocalTime.friendlyZoneName("America/Port-au-Prince", at: instant) == "Port-au-Prince")
        #expect(LocalTime.friendlyZoneName("UTC", at: instant) == "UTC")
        #expect(LocalTime.friendlyZoneName("Etc/GMT-9", at: instant) == "UTC+9")
        #expect(t("2027-03-15T12:00").zoneName == "Tokyo")
    }
}
