import Foundation
import Testing
@testable import TripCore

@Suite(.serialized) struct NowEngineTests {
    let trip: EffectiveTrip

    init() throws {
        trip = EffectiveTrip(pack: try loadFixture())
    }

    func sgt(_ local: String) -> Date { t(local, "Asia/Singapore").instant }
    func jst(_ local: String) -> Date { t(local).instant }

    @Test func statesAreOrderedContiguousAndEndFinished() {
        let now = sgt("2027-03-11T12:30")
        let states = timeline(trip: trip, now: now)
        #expect(states.first?.from == now)
        #expect(states.count > 20)
        for (earlier, later) in zip(states, states.dropFirst()) {
            #expect(earlier.from < later.from)
            #expect(earlier.until == later.from)
        }
        #expect(states.last?.until == nil)
        #expect(states.last?.phase == .finished)
        #expect(states.last?.current == nil)
        #expect(states.last?.next == nil)
        // The last thing in the trip is the flight home landing.
        #expect(states.last?.from == t("2027-03-21T00:45", "Asia/Kolkata").instant)
    }

    @Test func layoverInAnotherZoneWithAWaitlistedFlightNext() throws {
        let states = timeline(trip: trip, now: sgt("2027-03-11T12:30"))

        // 12:30 in Singapore: lunch is under way, the ride back to the airport is next.
        let lunch = try #require(states.first)
        #expect(lunch.phase == .inProgress)
        #expect(lunch.current?.id == "i-hawker-lunch")
        #expect(lunch.next?.id == "i-back-to-changi")
        #expect(lunch.nextConfirmed == nil)  // no booking on the next item

        // 15:00 in Singapore: free, the waitlisted flight is next.
        let waiting = try #require(states.state(at: sgt("2027-03-11T15:00")))
        #expect(waiting.phase == .free)
        #expect(waiting.current == nil)
        #expect(waiting.next?.id == "i-fly-sin-hnd")
        #expect(waiting.next?.bookingStatus == .waitlisted)
        #expect(waiting.nextConfirmed == false)
        // Airport buffer: 22:40 departure minus 180 minutes (no stored leg to the airport).
        #expect(waiting.next?.bufferMinutes == 180)
        #expect(waiting.leaveBy == sgt("2027-03-11T19:40"))
        #expect(waiting.countdown == .leaveBy)
        #expect(waiting.countdownTarget == sgt("2027-03-11T19:40"))
        #expect(waiting.until == sgt("2027-03-11T19:40"))

        // 20:00 in Singapore: past leave-by, counting down to departure.
        let leaving = try #require(states.state(at: sgt("2027-03-11T20:00")))
        #expect(leaving.phase == .leaveNow)
        #expect(leaving.countdown == .start)
        #expect(leaving.countdownTarget == sgt("2027-03-11T22:40"))

        // In the air, crossing into Tokyo's zone. 01:00 in Tokyo is 00:00 in Singapore.
        let flying = try #require(states.state(at: jst("2027-03-12T01:00")))
        #expect(flying.phase == .inProgress)
        #expect(flying.current?.id == "i-fly-sin-hnd")
        #expect(flying.current?.start.zone == "Asia/Singapore")
        #expect(flying.current?.end.zone == "Asia/Tokyo")
        #expect(flying.next?.id == "i-arrive-hnd")
        #expect(flying.next?.anchor == .flightArrival)
        #expect(flying.leaveBy == nil)  // an arrival has no leave-by
        #expect(flying.countdown == .end)
        #expect(flying.countdownTarget == jst("2027-03-12T06:30"))

        // Landed in Tokyo: going to the hotel is next (the check-in time plays no part), reached
        // by the stored 52-minute leg. No leave-by, no countdown.
        let landed = try #require(states.state(at: jst("2027-03-12T07:00")))
        #expect(landed.phase == .free)
        #expect(landed.next?.id == "i-checkin-asakusa")
        #expect(landed.next?.isUntimed == true)
        #expect(landed.next?.stayRole == .goTo)
        #expect(landed.nextConfirmed == true)
        #expect(landed.next?.leg?.id == "leg-hnd-asakusa")
        #expect(landed.next?.origin == .place("p-hnd"))
        #expect(landed.leaveBy == nil)
        #expect(landed.countdown == nil)
        #expect(landed.countdownTarget == nil)
    }

    @Test func meetingPointUsesTheTenMinuteBuffer() throws {
        let states = timeline(trip: trip, now: jst("2027-03-14T07:00"))
        let morning = try #require(states.first)
        #expect(morning.next?.id == "i-tsukiji-walk")
        #expect(morning.next?.anchor == .activityMeeting)
        #expect(morning.next?.bufferMinutes == 10)
        #expect(morning.next?.leg?.minutes == 32)
        #expect(morning.leaveBy == jst("2027-03-14T08:48"))  // 09:30 - 32 - 10
        #expect(morning.nextConfirmed == true)

        // During the walk the countdown runs to its end; the next thing is tomorrow's train
        // (leaving the hotel only orders the day, it is not a step of its own).
        let during = try #require(states.state(at: jst("2027-03-14T10:00")))
        #expect(during.current?.id == "i-tsukiji-walk")
        #expect(during.countdown == .end)
        #expect(during.countdownTarget == jst("2027-03-14T12:30"))
        #expect(during.next?.id == "i-train-kyoto")
    }

    @Test func beforeAndAfterTheTrip() {
        let before = timeline(trip: trip, now: jst("2027-03-01T12:00"))
        #expect(before.first?.phase == .upcoming)
        #expect(before.first?.current == nil)
        #expect(before.first?.next?.id == "i-fly-bom-sin")
        #expect(before.first?.nextConfirmed == true)
        #expect(before.first?.leaveBy == t("2027-03-10T08:30", "Asia/Kolkata").instant)

        let after = timeline(trip: trip, now: jst("2027-04-01T12:00"))
        #expect(after.count == 1)
        #expect(after.first?.phase == .finished)
        #expect(after.first?.countdownTarget == nil)
    }

    @Test func ownerEditsChangeTheTimeline() throws {
        let pack = try loadFixture()
        var edits = Edits()
        try edits.setBookingStatus(.confirmed, ofBooking: "b-flight-out-2", base: pack)
        let confirmed = timeline(trip: apply(edits, to: pack), now: sgt("2027-03-11T15:00"))
        #expect(confirmed.first?.next?.id == "i-fly-sin-hnd")
        #expect(confirmed.first?.nextConfirmed == true)

        // A cancelled flight is skipped altogether: the next thing is the hotel check-in.
        try edits.setBookingStatus(.cancelled, ofBooking: "b-flight-out-2", base: pack)
        let cancelled = timeline(trip: apply(edits, to: pack), now: sgt("2027-03-11T15:00"))
        #expect(cancelled.first?.next?.id == "i-checkin-asakusa")
    }

    @Test func resultDoesNotDependOnTheMachineTimeZone() throws {
        let now = sgt("2027-03-11T12:30")
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }

        NSTimeZone.default = TimeZone(identifier: "Pacific/Kiritimati")!  // UTC+14
        let east = timeline(trip: trip, now: now)
        let eastNotes = notifications(for: trip, now: now)
        let eastSchedule = trip.days.map { schedule($0, in: trip) }

        NSTimeZone.default = TimeZone(identifier: "Pacific/Pago_Pago")!  // UTC-11
        let west = timeline(trip: trip, now: now)
        let westNotes = notifications(for: trip, now: now)
        let westSchedule = trip.days.map { schedule($0, in: trip) }

        #expect(east == west)
        #expect(eastNotes == westNotes)
        #expect(eastSchedule == westSchedule)
    }

    @Test func itemWithNoLengthIsNeverCurrent() {
        let (trip, _) = oneDayTrip([
            fixed("point", "2027-05-01T10:00", place: "A"),
            flexible("after", 60, place: "A"),
        ])
        let states = timeline(trip: trip, now: t("2027-05-01T08:00").instant)
        #expect(states.allSatisfy { $0.current?.id != "point" })
        #expect(states.first?.next?.id == "point")
        #expect(states.first?.nextConfirmed == nil)
        #expect(states.first?.leaveBy == t("2027-05-01T09:55").instant)  // default 5-minute buffer
        #expect(states.first?.phase == .upcoming)
        let phases = states.map(\.phase)
        #expect(phases == [.upcoming, .leaveNow, .inProgress, .finished])
    }
}

@Suite struct NotificationTests {
    let pack: Pack
    let trip: EffectiveTrip
    let beforeTrip = t("2027-03-09T00:00").instant

    init() throws {
        pack = try loadFixture()
        trip = EffectiveTrip(pack: pack)
    }

    func byId(_ notifications: [PlannedNotification]) -> [String: PlannedNotification] {
        Dictionary(uniqueKeysWithValues: notifications.map { ($0.id, $0) })
    }

    @Test func idsAndInstantsAreStableAcrossRecomputation() throws {
        let first = notifications(for: trip, now: beforeTrip)
        let second = notifications(for: trip, now: beforeTrip)
        #expect(first == second)
        #expect(Set(first.map(\.id)).count == first.count)

        // Rebuilt from scratch (fresh decode, fresh merge): same ids, same instants.
        let rebuilt = notifications(for: apply(Edits(), to: try loadFixture()), now: beforeTrip)
        #expect(rebuilt.map(\.id) == first.map(\.id))
        #expect(rebuilt.map(\.fireAt) == first.map(\.fireAt))

        // Recomputed later in the trip: what is still ahead keeps its id and instant.
        let later = notifications(for: trip, now: t("2027-03-14T00:00").instant)
        let earlier = byId(first)
        #expect(!later.isEmpty && later.count < first.count)
        for notification in later {
            #expect(earlier[notification.id]?.fireAt == notification.fireAt)
            #expect(earlier[notification.id] == notification)
        }

        // An unrelated edit (notes, reordering another day) leaves the rest untouched.
        var edits = Edits()
        try edits.setNotes("Window seat", ofItem: "i-fly-home", base: pack)
        try edits.reorderItem("i-akihabara", toIndex: 0, base: pack)
        #expect(notifications(for: apply(edits, to: pack), now: beforeTrip) == first)
    }

    @Test func leaveRemindersForFixedItemsOnly() throws {
        let all = byId(notifications(for: trip, now: beforeTrip))

        // The food walk: leave-by 08:48 (09:30 - 32 min metro - 10 min meeting buffer).
        let ready = try #require(all["i-tsukiji-walk.getReady"])
        let leave = try #require(all["i-tsukiji-walk.leaveNow"])
        #expect(ready.kind == .getReady)
        #expect(ready.fireAt == t("2027-03-14T08:33").instant)
        #expect(leave.kind == .leaveNow)
        #expect(leave.fireAt == t("2027-03-14T08:48").instant)
        #expect(leave.itemId == "i-tsukiji-walk")
        #expect(leave.bookingId == "b-activity-tsukiji")
        #expect(!leave.isSoftened)
        #expect(leave.title == "Leave now: Tsukiji food walk: meet the guide")
        #expect(ready.body == "Leave by 8:48 AM. 32 min by metro. Starts 9:30 AM.")

        // Flexible items and arrivals get none.
        #expect(all["i-ueno.leaveNow"] == nil)
        #expect(all["i-gardens.getReady"] == nil)
        #expect(all["i-arrive-hnd.leaveNow"] == nil)

        // Every reminder belongs to a fixed item that is not a stay.
        for notification in all.values {
            let itemId = try #require(notification.itemId)
            let item = try #require(trip.items[itemId])
            #expect(item.timing.isFixed)
            #expect(item.kind != .stay)
        }
    }

    @Test func staysGetNoReminders() throws {
        let all = notifications(for: trip, now: beforeTrip)
        #expect(!all.contains { $0.kind == .checkInOpens })
        #expect(!all.contains { $0.bookingId?.hasPrefix("b-stay-") == true })
    }

    @Test func wordingIsSoftenedForWaitlistedAndStandbyFlights() throws {
        let all = byId(notifications(for: trip, now: beforeTrip))

        let waitlisted = try #require(all["i-fly-sin-hnd.leaveNow"])
        #expect(waitlisted.isSoftened)
        #expect(waitlisted.fireAt == t("2027-03-11T19:40", "Asia/Singapore").instant)
        #expect(waitlisted.title == "LM 632 is still waitlisted")
        #expect(waitlisted.body.contains("If you are travelling"))
        #expect(!waitlisted.title.contains("Leave now"))
        let waitlistedReady = try #require(all["i-fly-sin-hnd.getReady"])
        #expect(waitlistedReady.isSoftened)
        #expect(waitlistedReady.body.contains("If your seat clears, leave by 7:40 PM"))

        let standby = try #require(all["i-fly-home.leaveNow"])
        #expect(standby.isSoftened)
        #expect(standby.title == "LM 871 is still on standby")

        // The confirmed flight is told plainly, three hours ahead.
        let confirmed = try #require(all["i-fly-bom-sin.leaveNow"])
        #expect(!confirmed.isSoftened)
        #expect(confirmed.title == "Leave now: Fly Mumbai to Singapore (LM 214)")
        #expect(confirmed.body == "Departs 11:30 AM.")
        #expect(confirmed.fireAt == t("2027-03-10T08:30", "Asia/Kolkata").instant)

        // Once the owner marks the seat confirmed, the same ids fire at the same instants with
        // plain wording.
        var edits = Edits()
        try edits.setBookingStatus(.confirmed, ofBooking: "b-flight-out-2", base: pack)
        let cleared = try #require(byId(notifications(for: apply(edits, to: pack), now: beforeTrip))["i-fly-sin-hnd.leaveNow"])
        #expect(!cleared.isSoftened)
        #expect(cleared.fireAt == waitlisted.fireAt)
        #expect(cleared.title == "Leave now: Fly Singapore to Tokyo (LM 632)")
    }

    @Test func cancelledBookingsGetNoReminders() throws {
        var edits = Edits()
        try edits.setBookingStatus(.cancelled, ofBooking: "b-activity-tsukiji", base: pack)
        try edits.setBookingStatus(.cancelled, ofBooking: "b-stay-kyoto", base: pack)
        let all = byId(notifications(for: apply(edits, to: pack), now: beforeTrip))
        #expect(all["i-tsukiji-walk.getReady"] == nil)
        #expect(all["i-tsukiji-walk.leaveNow"] == nil)
        #expect(all["i-checkin-kyoto.leaveNow"] == nil)
        #expect(all["i-fly-home.leaveNow"] != nil)
    }

    @Test func onlyFutureRemindersSoonestFirstCappedAtForty() {
        let all = notifications(for: trip, now: beforeTrip)
        #expect(all.count == 10)  // 5 fixed items with a leave-by (not stays), twice
        #expect(all.map(\.fireAt) == all.map(\.fireAt).sorted())

        let now = t("2027-03-14T08:40").instant
        let ahead = notifications(for: trip, now: now)
        #expect(ahead.allSatisfy { $0.fireAt > now })
        #expect(ahead.first?.id == "i-tsukiji-walk.leaveNow")

        // A long trip: 30 fixed items give 60 reminders; only the next 40 come back.
        let days = (0..<30).map { offset in
            Day(id: "d\(offset)", date: date("2027-06-01").adding(days: offset), city: "X", zone: "Asia/Tokyo",
                itemIds: ["f\(offset)"])
        }
        let items = days.map { day in
            PlanItem(id: day.itemIds[0], kind: .plan, title: day.itemIds[0],
                     timing: .fixed(start: day.time(hour: 12), end: nil))
        }
        let long = EffectiveTrip(pack: makePack(days: days, items: items))
        let capped = notifications(for: long, now: t("2027-05-31T00:00").instant)
        #expect(capped.count == 40)
        #expect(capped.first?.id == "f0.getReady")
        #expect(capped.last?.id == "f19.leaveNow")

        var options = NowOptions.standard
        options.notificationLimit = 5
        #expect(notifications(for: long, now: t("2027-05-31T00:00").instant, options: options).count == 5)
    }
}
