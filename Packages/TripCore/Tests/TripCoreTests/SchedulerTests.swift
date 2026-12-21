import Foundation
import Testing
@testable import TripCore

/// Test-only 24-hour labels, so the expectations read like the fixtures.
func hhmm(_ time: LocalTime) -> String { String(time.local.dropFirst(11).prefix(5)) }

@Suite struct SchedulerTests {
    func times(_ schedule: DaySchedule) -> [String] {
        schedule.entries.map { "\($0.item.id) \(hhmm($0.start))-\(hhmm($0.end))" }
    }

    func blocks(_ schedule: DaySchedule) -> [String] {
        schedule.freeBlocks.map { "\(hhmm($0.start))-\(hhmm($0.end)) \($0.minutes)" }
    }

    @Test func cursorWalksFlexibleItemsAddingTravelTime() {
        let (trip, day) = oneDayTrip([
            flexible("a", 60, place: "A"),
            flexible("b", 30, place: "B"),
            flexible("c", 45),
            flexible("d", 20, place: "A"),
        ])
        let result = schedule(day, in: trip)
        // Day starts at 09:00. A to B is a 10-minute estimated walk; "c" has no place, so no
        // travel is added before it, and "d" is reached from B, the last known place.
        #expect(times(result) == ["a 09:00-10:00", "b 10:10-10:40", "c 10:40-11:25", "d 11:35-11:55"])
        #expect(result.entries.map { $0.legBefore?.minutes } == [nil, 10, nil, 10])
        #expect(result.entries.allSatisfy { !$0.isFixed && $0.conflict == nil })
        #expect(blocks(result) == ["11:55-22:00 605"])
    }

    @Test func fixedItemsAreNeverMovedAndGapsBecomeFreeBlocks() {
        let (trip, day) = oneDayTrip([
            flexible("a", 60, place: "A"),
            fixed("f", "2027-05-01T15:00", "2027-05-01T16:00", place: "B"),
            flexible("c", 30, place: "A"),
        ])
        let result = schedule(day, in: trip)
        #expect(times(result) == ["a 09:00-10:00", "f 15:00-16:00", "c 16:10-16:40"])
        let f = result.entries[1]
        #expect(f.isFixed)
        #expect(f.start == t("2027-05-01T15:00"))
        #expect(f.conflict == nil)
        #expect(f.legBefore?.minutes == 10)
        // Leave-by is start minus the 10-minute leg minus the default 5-minute buffer.
        #expect(f.leaveBy == t("2027-05-01T14:45").instant)
        // "Free 10:00 to 14:45", then free again after the last item until the day window closes.
        #expect(blocks(result) == ["10:00-14:45 285", "16:40-22:00 320"])
        #expect(result.freeBlocks[0].afterItemId == "a")
        #expect(result.freeBlocks[0].beforeItemId == "f")
        #expect(result.freeBlocks[1].beforeItemId == nil)
    }

    @Test func gapShorterThanTravelIsFlaggedTight() {
        let (trip, day) = oneDayTrip([
            flexible("a", 60, place: "A"),
            fixed("f", "2027-05-01T10:05", place: "B"),
        ])
        let f = schedule(day, in: trip).entries[1]
        #expect(f.start == t("2027-05-01T10:05"))  // not moved
        #expect(f.conflict == ScheduleConflict(kind: .tight, withItemId: "a", minutesShort: 5))
    }

    @Test func fixedItemStartingBeforeThePreviousEndsIsFlaggedOverlap() {
        let (trip, day) = oneDayTrip([
            flexible("a", 120, place: "A"),
            fixed("f", "2027-05-01T10:30", "2027-05-01T11:30", place: "B"),
            flexible("c", 30, place: "B"),
        ])
        let result = schedule(day, in: trip)
        let f = result.entries[1]
        #expect(f.start == t("2027-05-01T10:30"))  // not moved
        // "a" ends at 11:00 and B is 10 minutes away, so "f" would have to start 40 minutes later.
        #expect(f.conflict == ScheduleConflict(kind: .overlap, withItemId: "a", minutesShort: 40))
        // The walk carries on from whichever ends later.
        #expect(times(result).last == "c 11:30-12:00")
        #expect(blocks(result) == ["12:00-22:00 600"])
    }

    @Test func exactFitIsNotAConflict() {
        let (trip, day) = oneDayTrip([
            flexible("a", 60, place: "A"),
            fixed("f", "2027-05-01T10:10", place: "B"),
        ])
        #expect(schedule(day, in: trip).entries[1].conflict == nil)
    }

    @Test func twoFixedItemsCanCollideWithEachOther() {
        let (trip, day) = oneDayTrip([
            fixed("f1", "2027-05-01T10:00", "2027-05-01T11:00", place: "A"),
            fixed("f2", "2027-05-01T10:45", "2027-05-01T12:00", place: "A"),
        ])
        let result = schedule(day, in: trip)
        #expect(result.entries[0].conflict == nil)
        #expect(result.entries[1].conflict?.kind == .overlap)
        #expect(result.entries[1].conflict?.minutesShort == 15)
        // A first fixed item before the 09:00 day start is fine and is not compared with it.
        let (early, earlyDay) = oneDayTrip([fixed("dawn", "2027-05-01T05:30", "2027-05-01T06:30")])
        let dawn = schedule(earlyDay, in: early)
        #expect(dawn.entries[0].conflict == nil)
        #expect(blocks(dawn) == ["06:30-22:00 930"])
    }

    @Test func preferredStartHoldsAFlexibleItemBack() {
        let (trip, day) = oneDayTrip([
            flexible("early", 60, place: "A", preferred: t("2027-05-01T07:00")),
            flexible("lunch", 60, place: "B", preferred: t("2027-05-01T12:30")),
            flexible("late", 30, place: "B", preferred: t("2027-05-01T11:00")),
        ])
        let result = schedule(day, in: trip)
        // The first item takes its preferred start even before the day start; a later preferred
        // start waits; a preferred start already in the past is just a wish.
        #expect(times(result) == ["early 07:00-08:00", "lunch 12:30-13:30", "late 13:30-14:00"])
        #expect(blocks(result) == ["08:00-12:20 260", "14:00-22:00 480"])
    }

    @Test func emptyDayIsOneFreeBlock() {
        let (trip, day) = oneDayTrip([])
        let result = schedule(day, in: trip)
        #expect(result.entries.isEmpty)
        #expect(blocks(result) == ["09:00-22:00 780"])
        #expect(result.freeBlocks[0].afterItemId == nil)
        #expect(result.freeBlocks[0].beforeItemId == nil)
    }

    @Test func legLookupPrefersStoredLegsThenEstimates() {
        let stored = TransitLeg(
            id: "leg-ab", fromPlaceId: "A", toPlaceId: "B", mode: .metro, minutes: 7, source: .pack,
            steps: [TransitStep(kind: .board, text: "Board", line: "Line 1")])
        let (trip, _) = oneDayTrip([], legs: [stored])

        // A stored leg for exactly (from, to) wins and keeps its steps.
        #expect(trip.leg(from: "A", to: "B") == stored)

        // The reverse direction borrows the stored minutes, without steps, marked as an estimate.
        let reverse = trip.leg(from: "B", to: "A")
        #expect(reverse?.minutes == 7)
        #expect(reverse?.mode == .metro)
        #expect(reverse?.source == .estimate)
        #expect(reverse?.steps.isEmpty == true)

        // No stored leg: walking estimate from the great-circle distance at 80 m per minute.
        let (bare, _) = oneDayTrip([])
        let walk = bare.leg(from: "A", to: "B")
        let meters = greatCircleMeters(fromLat: 35.0, fromLon: 135.0, toLat: 35.00719, toLon: 135.0)
        #expect(meters > 795 && meters < 800)
        #expect(walk?.minutes == 10)
        #expect(walk?.mode == .walk)
        #expect(walk?.source == .estimate)
        #expect(walk?.fromPlaceId == "A")
        #expect(walk?.toPlaceId == "B")

        // Never less than 3 minutes; nothing for the same place, missing coordinates or unknown places.
        #expect(bare.leg(from: "A", to: "N")?.minutes == 3)
        #expect(bare.leg(from: "A", to: "A") == nil)
        #expect(bare.leg(from: "A", to: "NOCOORDS") == nil)
        #expect(bare.leg(from: "A", to: "missing") == nil)

        // Beyond the cap the leg is unknown rather than hours of walking; the cap can be lifted.
        #expect(bare.leg(from: "A", to: "FAR") == nil)
        var uncapped = ScheduleOptions.standard
        uncapped.maxWalkEstimateMeters = nil
        #expect(bare.leg(from: "A", to: "FAR", options: uncapped)?.minutes == 1390)

        // An owner leg beats a pack leg for the same pair.
        let owner = TransitLeg(id: "mine", fromPlaceId: "A", toPlaceId: "B", mode: .bus, minutes: 12, source: .owner)
        let (both, _) = oneDayTrip([], legs: [stored, owner])
        #expect(both.leg(from: "A", to: "B")?.id == "mine")
    }

    @Test func estimatedLegIsUsedByTheWalkAndMarkedAsAnEstimate() {
        let (trip, day) = oneDayTrip([flexible("a", 30, place: "A"), flexible("b", 30, place: "B")])
        let leg = schedule(day, in: trip).entries[1].legBefore
        #expect(leg?.source == .estimate)
        #expect(leg?.minutes == 10)
    }

    @Test func theDayStartsFromTheStayCoveringTheNightBefore() {
        let stay = stayBooking("s", checkIn: "2027-04-30T15:00", checkOut: "2027-05-02T11:00")
        let days = [
            Day(id: "d0", date: date("2027-04-30"), city: "X", zone: "Asia/Tokyo", itemIds: ["in"]),
            Day(id: "d1", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo", itemIds: ["walk"]),
            Day(id: "d2", date: date("2027-05-02"), city: "X", zone: "Asia/Tokyo", itemIds: ["out"]),
            Day(id: "d3", date: date("2027-05-03"), city: "X", zone: "Asia/Tokyo", itemIds: ["after"]),
        ]
        let items = [
            fixed("in", "2027-04-30T15:00", place: "A", booking: "s", kind: .stay),
            flexible("walk", 60, place: "B"),
            fixed("out", "2027-05-02T11:00", place: "A", booking: "s", kind: .stay),
            flexible("after", 60, place: "B"),
        ]
        let trip = EffectiveTrip(pack: makePack(days: days, items: items, bookings: [stay]))

        // Before the stay begins there is no origin.
        #expect(schedule(trip.days[0], in: trip).originPlaceId == nil)
        // The morning after check-in starts at the stay: leave at 09:00, arrive after the walk.
        let middle = schedule(trip.days[1], in: trip)
        #expect(middle.originPlaceId == "A")
        #expect(middle.entries[0].legBefore?.minutes == 10)
        #expect(times(middle) == ["walk 09:10-10:10"])
        // Check-out happens at the stay itself: no leg.
        #expect(schedule(trip.days[2], in: trip).entries[0].legBefore == nil)
        // After check-out nothing covers the night.
        #expect(schedule(trip.days[3], in: trip).originPlaceId == nil)
        #expect(times(schedule(trip.days[3], in: trip)) == ["after 09:00-10:00"])
    }

    @Test func ridesEndAtTheirDestinationOrNowhereKnown() {
        let train = Booking(
            id: "tr", provider: "Rail", status: .confirmed,
            details: .transport(TransportDetails(
                mode: .rail, fromPlaceId: "A", toPlaceId: "FAR",
                depart: t("2027-05-01T10:00"), arrive: t("2027-05-01T11:00"))))
        let (trip, day) = oneDayTrip([
            fixed("train", "2027-05-01T10:00", "2027-05-01T11:00", booking: "tr", kind: .transport),
            flexible("there", 30, place: "FAR"),
            flexible("bus", 60, kind: .transport),
            flexible("elsewhere", 30, place: "A"),
        ], bookings: [train])
        let result = schedule(day, in: trip)
        // The booked train leaves from A (taken from the booking) and ends at FAR, so the next
        // item at FAR needs no leg. After an unbooked ride the place is unknown: no guessed leg.
        #expect(result.entries.map { $0.legBefore?.minutes } == [nil, nil, nil, nil])
        #expect(result.entries[0].anchor == .transportDeparture)
        #expect(times(result) == ["train 10:00-11:00", "there 11:00-11:30", "bus 11:30-12:30", "elsewhere 12:30-13:00"])
    }

    @Test func cancelledBookingTakesNoTime() {
        let flight = flightBooking("fl", status: .cancelled, depart: "2027-05-01T10:00", arrive: "2027-05-01T12:00")
        let (trip, day) = oneDayTrip([
            flexible("a", 90, place: "A"),
            fixed("fly", "2027-05-01T10:00", "2027-05-01T12:00", booking: "fl", kind: .flight),
            flexible("b", 30, place: "A"),
        ], bookings: [flight])
        let result = schedule(day, in: trip)
        #expect(result.entries[1].isCancelled)
        #expect(result.entries[1].conflict == nil)
        #expect(result.entries[1].leaveBy == nil)
        #expect(result.entries[1].start == t("2027-05-01T10:00"))
        #expect(times(result).last == "b 10:30-11:00")
    }

    @Test func buffersFollowTheContract() {
        let flight = flightBooking("fl", status: .confirmed, depart: "2027-05-01T20:00", arrive: "2027-05-01T23:00")
        let activity = Booking(
            id: "act", provider: "Tours", status: .confirmed,
            details: .activity(ActivityDetails(meetAt: t("2027-05-01T12:00"), meetingPlaceId: "B")))
        let (trip, day) = oneDayTrip([
            flexible("a", 60, place: "A"),
            fixed("meet", "2027-05-01T12:00", "2027-05-01T13:00", booking: "act", kind: .activity),
            fixed("plain", "2027-05-01T15:00", place: "B"),
            fixed("fly", "2027-05-01T20:00", "2027-05-01T23:00", place: "A", booking: "fl", kind: .flight),
            fixed("land", "2027-05-01T23:00", place: "FAR", booking: "fl", kind: .flight),
        ], bookings: [flight, activity])
        let entries = schedule(day, in: trip).entries
        // "plain" is at B, where the meeting left you: no buffer, no leave-by.
        #expect(entries.map(\.bufferMinutes) == [5, 10, 0, 180, 0])
        #expect(entries[2].isAlreadyThere)
        #expect(entries[2].leaveBy == nil)
        #expect(entries.map(\.anchor) == [nil, .activityMeeting, nil, .flightDeparture, .flightArrival])
        // Meeting point: 12:00 minus the 10-minute walk to B (from the booking) minus 10.
        #expect(entries[1].leaveBy == t("2027-05-01T11:40").instant)
        // Airport: 20:00 minus the 10-minute walk back to A minus 180.
        #expect(entries[3].leaveBy == t("2027-05-01T16:50").instant)
        // An arrival has no leave-by.
        #expect(entries[4].leaveBy == nil)
    }

    @Test func fixtureDaysScheduleCleanly() throws {
        let trip = EffectiveTrip(pack: try loadFixture())
        for day in trip.days {
            let result = schedule(day, in: trip)
            // Plus the landing row of the flight home, on the day it lands.
            #expect(result.entries.filter { !$0.isLanding }.count == day.itemIds.count)
            #expect(result.entries.filter(\.isLanding).count == (day.id == "d-0321" ? 1 : 0))
            #expect(result.entries.allSatisfy { $0.conflict == nil }, "conflict on \(day.id)")
        }

        // The day with one booking: reached by the stored metro leg from the stay, then free.
        let single = schedule(try #require(trip.day(id: "d-0314")), in: trip)
        #expect(single.originPlaceId == "p-stay-asakusa")
        #expect(single.entries[0].legBefore?.id == "leg-asakusa-tsukiji")
        #expect(single.entries[0].legBefore?.source == .pack)
        #expect(single.entries[0].leaveBy == t("2027-03-14T08:48").instant)
        #expect(blocks(single) == ["12:30-22:00 570"])

        // The empty day.
        #expect(blocks(schedule(try #require(trip.day(id: "d-0316")), in: trip)) == ["09:00-22:00 780"])

        // Arrival day: going to the hotel is an untimed step right after landing, reached by the
        // stored leg from the airport; the check-in time plays no part. Senso-ji follows once
        // the journey is done.
        let arrival = schedule(try #require(trip.day(id: "d-0312")), in: trip)
        let goTo = arrival.entries[1]
        #expect(goTo.isUntimed && goTo.stayRole == .goTo && !goTo.isFixed)
        #expect(goTo.legBefore?.id == "leg-hnd-asakusa")
        #expect(goTo.start == t("2027-03-12T06:30") && goTo.end == goTo.start)
        #expect(goTo.leaveBy == nil && goTo.conflict == nil && goTo.bufferMinutes == 0)
        #expect(arrival.entries[2].start.instant >= t("2027-03-12T07:22").instant)

        // Layover day: the flight keeps its own zones and the free block ends at the airport buffer.
        let layover = schedule(try #require(trip.day(id: "d-0311")), in: trip)
        let flight = try #require(layover.entries.last)
        #expect(flight.start.zone == "Asia/Singapore")
        #expect(flight.end.zone == "Asia/Tokyo")
        #expect(flight.leaveBy == t("2027-03-11T19:40", "Asia/Singapore").instant)
        #expect(layover.freeBlocks.last?.end == t("2027-03-11T19:40", "Asia/Singapore"))
    }

    @Test func reorderingChangesDerivedTimesButNeverFixedOnes() throws {
        let pack = try loadFixture()
        var edits = Edits()
        try edits.reorderItem("i-sensoji", toIndex: 1, base: pack)
        let trip = apply(edits, to: pack)
        let result = schedule(try #require(trip.day(id: "d-0312")), in: trip)
        #expect(result.entries.map(\.id) == ["i-arrive-hnd", "i-sensoji", "i-checkin-asakusa"])
        // Senso-ji is far from the airport (beyond the estimate cap), so it starts at the cursor.
        #expect(result.entries[1].start == t("2027-03-12T06:30"))
        // Going to the hotel is untimed: it comes up when Senso-ji ends, with no conflict.
        #expect(result.entries[2].isUntimed)
        #expect(result.entries[2].start == result.entries[1].end)
        #expect(result.entries[2].conflict == nil)
    }
}
