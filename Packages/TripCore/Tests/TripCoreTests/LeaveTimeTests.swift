import Foundation
import Testing
@testable import TripCore

/// One leave time for a step: a planned journey's departure (the step's "Leave about") when there
/// is one, else the scheduler's estimate. Reminders, the countdown, the widget snapshot and the
/// Live Activity all read it.
@Suite struct LeaveTimeTests {
    let stopA = JourneyStop(name: "A", lat: 35.0, lon: 135.0, placeId: "A")
    let stopB = JourneyStop(name: "B", lat: 35.00719, lon: 135.0, placeId: "B")

    /// The hotel at A at 07:00, then a tour meeting at B at 09:30 (arrive by 09:20).
    let items = [fixed("hotel", "2027-05-01T07:00", place: "A"),
                 fixed("walk", "2027-05-01T09:30", "2027-05-01T12:30", place: "B", kind: .activity)]
    var pack: Pack {
        makePack(days: [Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo", itemIds: items.map(\.id))],
                 items: items)
    }

    func walkLeg(_ id: String, minutes: Int?, source: JourneyLegSource = .router) -> JourneyLeg {
        JourneyLeg(id: id, kind: .walk, source: source, from: stopA, to: stopB, minutes: minutes)
    }

    func rideLeg(_ id: String, departs: String, arrives: String) -> JourneyLeg {
        JourneyLeg(id: id, kind: .ride, source: .router, line: "Ginza", departs: t(departs), arrives: t(arrives))
    }

    /// Walk 5, ride 08:50 to 09:05, walk 4: leave 08:45, arrive 09:09.
    var planned: [JourneyLeg] {
        [walkLeg("walk#1", minutes: 5), rideLeg("walk#2", departs: "2027-05-01T08:50", arrives: "2027-05-01T09:05"),
         walkLeg("walk#3", minutes: 4)]
    }

    func trip(_ legs: [JourneyLeg]?, edit: ((inout Edits) throws -> Void)? = nil) throws -> EffectiveTrip {
        var edits = Edits()
        if let legs { try edits.applyPlan(legs, origin: stopA, destination: stopB, forItem: "walk", base: pack) }
        try edit?(&edits)
        return apply(edits, to: pack)
    }

    func entry(_ trip: EffectiveTrip) throws -> ScheduledItem {
        try #require(schedule(trip.days[0], in: trip).entries.first { $0.item.id == "walk" })
    }

    // MARK: The leave time

    @Test func aPlannedJourneyDecidesTheLeaveTimeAndMatchesLeaveAbout() throws {
        let trip = try trip(planned)
        let walk = try entry(trip)
        #expect(walk.leaveBy == t("2027-05-01T08:45").instant)
        #expect(walk.journeyTiming == JourneyTiming(start: t("2027-05-01T08:45").instant, arrival: t("2027-05-01T09:09").instant))
        #expect(!walk.travelIsEstimate)
        // The step detail's "Leave about" (before the day, so no `now`) is the same moment.
        let journey = try #require(trip.journeys["walk"])
        #expect(JourneyRules.timing(of: journey, for: walk, in: trip, now: nil)?.start == walk.leaveBy)
    }

    @Test func withoutAJourneyTheEstimateStands() throws {
        let walk = try entry(try trip(nil))
        // 09:30 - 10 min estimated walk - 5 min buffer.
        #expect(walk.leaveBy == t("2027-05-01T09:15").instant)
        #expect(walk.journeyTiming == nil && walk.travelIsEstimate)
        // Removing a journey brings the estimate back.
        let removed = try entry(try trip(planned) { $0.removeJourney(ofItem: "walk") })
        #expect(removed.leaveBy == t("2027-05-01T09:15").instant && removed.journeyTiming == nil)
    }

    @Test func aWalkToAFixedTimeLeavesSoAsToArriveByTheTarget() throws {
        // No timed ride: walk 12 minutes to be there by 09:20.
        let walk = try entry(try trip([walkLeg("walk#1", minutes: 12)]))
        #expect(walk.leaveBy == t("2027-05-01T09:08").instant)
    }

    @Test func theOwnersEditsCount() throws {
        // The person says the walk to the station takes 15 minutes: leave 08:35.
        let edited = try entry(try trip(planned) {
            try $0.setLegDetails(JourneyLegDetails(minutes: 15), ofLeg: "walk#1", ofItem: "walk")
        })
        #expect(edited.leaveBy == t("2027-05-01T08:35").instant)
        // A leg they add before the ride moves it too.
        let added = try entry(try trip(planned) {
            try $0.addLeg(JourneyLeg(id: "walk#0", kind: .other, minutes: 10, text: "Coffee"), at: 0, toItem: "walk")
        })
        #expect(added.leaveBy == t("2027-05-01T08:35").instant)
    }

    @Test func theLeaveTimeDoesNotMoveOnceThePersonSetsOff() throws {
        let walking = try entry(try trip(planned) { try $0.markLegDone("walk#1", ofItem: "walk", activateNext: true) })
        #expect(walking.leaveBy == t("2027-05-01T08:45").instant)
    }

    @Test func aJourneyWithNothingToAnchorItOrPlannedForAnotherTimeLeavesTheEstimate() throws {
        // Apple Maps' ride with no minutes: no time to count back from.
        let untimed = try entry(try trip([walkLeg("walk#1", minutes: 5, source: .mapkit),
                                          JourneyLeg(id: "walk#2", kind: .ride, source: .mapkit)]))
        #expect(untimed.leaveBy == t("2027-05-01T09:15").instant && untimed.journeyTiming == nil)
        // Planned for the day before (the tour was moved): not a reminder a day early.
        let stale = try entry(try trip([rideLeg("walk#1", departs: "2027-04-30T08:50", arrives: "2027-04-30T09:05")]))
        #expect(stale.leaveBy == t("2027-05-01T09:15").instant)
        // Leaving after it starts is no leave time either.
        let after = try entry(try trip([rideLeg("walk#1", departs: "2027-05-01T09:40", arrives: "2027-05-01T09:55")]))
        #expect(after.leaveBy == t("2027-05-01T09:15").instant)
    }

    @Test func flexibleAndUntimedStepsKeepTheirOwnRules() throws {
        let flexItems = [fixed("hotel", "2027-05-01T07:00", place: "A"), flexible("walk", 60, place: "B")]
        let flexPack = makePack(days: [Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo",
                                           itemIds: flexItems.map(\.id))], items: flexItems)
        var edits = Edits()
        try edits.applyPlan([walkLeg("walk#1", minutes: 12)], origin: stopA, destination: stopB, forItem: "walk", base: flexPack)
        let trip = apply(edits, to: flexPack)
        let flex = try #require(schedule(trip.days[0], in: trip).entries.first { $0.item.id == "walk" })
        let bare = EffectiveTrip(pack: flexPack)
        let estimate = try #require(schedule(bare.days[0], in: bare).entries.first { $0.item.id == "walk" })
        #expect(flex.journeyTiming == nil && flex.leaveBy != nil && flex.leaveBy == estimate.leaveBy)
    }

    @Test func theFreeBlockBeforeTheItemEndsWhenTheJourneySetsOff() throws {
        let trip = try trip(planned)
        let plan = schedule(trip.days[0], in: trip)
        let block = try #require(plan.freeBlocks.first { $0.beforeItemId == "walk" })
        #expect(block.end.instant == t("2027-05-01T08:45").instant)
    }

    // MARK: Everything that shows it

    @Test func remindersFireAtTheJourneysDepartureWithStableIds() throws {
        let now = t("2027-05-01T06:00").instant
        func reminders(_ trip: EffectiveTrip) -> [PlannedNotification] {
            notifications(for: trip, now: now).filter { $0.itemId == "walk" }
        }
        let first = reminders(try trip(planned))
        #expect(first.map(\.id) == ["walk.getReady", "walk.leaveNow"])
        #expect(first.map(\.fireAt) == [t("2027-05-01T08:30").instant, t("2027-05-01T08:45").instant])
        #expect(first[0].title == "Get ready: walk")
        #expect(first[0].body == "Leave by 8:45 AM. 24 min of travel. Starts 9:30 AM.")
        #expect(first[1].title == "Leave now: walk" && first[1].body == "Starts 9:30 AM. 24 min of travel.")

        // Planned again (a later train): the same ids move to the new time.
        let replanned = reminders(try trip([walkLeg("walk#1", minutes: 5),
                                            rideLeg("walk#2", departs: "2027-05-01T09:00", arrives: "2027-05-01T09:12"),
                                            walkLeg("walk#3", minutes: 4)]))
        #expect(replanned.map(\.id) == ["walk.getReady", "walk.leaveNow"])
        #expect(replanned.map(\.fireAt) == [t("2027-05-01T08:40").instant, t("2027-05-01T08:55").instant])

        // A walk only: "on foot".
        let onFoot = reminders(try trip([walkLeg("walk#1", minutes: 12)]))
        #expect(onFoot[0].body == "Leave by 9:08 AM. 12 min on foot. Starts 9:30 AM.")

        // Removed: back to the estimate, same ids.
        let removed = reminders(try trip(planned) { $0.removeJourney(ofItem: "walk") })
        #expect(removed.map(\.id) == ["walk.getReady", "walk.leaveNow"])
        #expect(removed.last?.fireAt == t("2027-05-01T09:15").instant)

        // Set off already: no reminder for it.
        #expect(reminders(try trip(planned) { try $0.activateLeg("walk#1", ofItem: "walk") }).isEmpty)
    }

    @Test func theCountdownRunsToTheJourneysDeparture() throws {
        let trip = try trip(planned)
        let states = timeline(trip: trip, now: t("2027-05-01T07:30").instant)
        let waiting = try #require(states.state(at: t("2027-05-01T08:00").instant))
        #expect(waiting.next?.id == "walk")
        #expect(waiting.leaveBy == t("2027-05-01T08:45").instant)
        #expect(waiting.countdown == .leaveBy && waiting.countdownTarget == t("2027-05-01T08:45").instant)
        #expect(!waiting.travelIsEstimate)
        let late = try #require(states.state(at: t("2027-05-01T08:50").instant))
        #expect(late.phase == .leaveNow)
    }

    @Test func theWidgetAndLiveActivityShowTheSameTime() throws {
        // A walk only, where the old estimate would have started the leg at 09:15.
        let trip = try trip([walkLeg("walk#1", minutes: 12)])
        let snapshot = try #require(WidgetSnapshot.make(from: trip, generatedAt: t("2027-05-01T06:00").instant))
        let leg = try #require(snapshot.days[0].steps.first { $0.id == "walk#1" })
        #expect(leg.leaveBy == t("2027-05-01T09:08").instant && leg.start == t("2027-05-01T09:08").instant)
        #expect(WidgetText.countdown(for: leg, at: t("2027-05-01T08:58").instant) == "Leave in 10 min")

        var edits = Edits()
        try edits.applyPlan([walkLeg("walk#1", minutes: 12)], origin: stopA, destination: stopB, forItem: "walk", base: pack)
        try edits.activateLeg("walk#1", ofItem: "walk")
        let live = try #require(LiveLegContent.make(trip: apply(edits, to: pack), now: t("2027-05-01T09:00").instant))
        #expect(live.arrives == t("2027-05-01T09:20").instant)
    }
}
