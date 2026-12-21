import Foundation
import Testing
@testable import TripCore

/// Plans with a date but no time yet: made-up trip, a changeover day in Kyoto with a train to
/// Tokyo that is not booked yet.
@Suite struct UntimedPlanTests {
    let days = [
        Day(id: "d-1203", date: date("2030-12-03"), city: "Kyoto", zone: "Asia/Tokyo"),
        Day(id: "d-1204", date: date("2030-12-04"), city: "Kyoto", zone: "Asia/Tokyo"),
        Day(id: "d-1205", date: date("2030-12-05"), city: "Tokyo", zone: "Asia/Tokyo"),
    ]
    let places = [
        Place(id: "pl-kyoto", name: "Kyoto Station", lat: 34.985, lon: 135.758, zone: "Asia/Tokyo"),
        Place(id: "pl-tokyo", name: "Tokyo Station", lat: 35.681, lon: 139.767, zone: "Asia/Tokyo"),
        Place(id: "pl-flat-a", name: "Flat A", lat: 34.99, lon: 135.76, zone: "Asia/Tokyo"),
        Place(id: "pl-flat-b", name: "Flat B", lat: 35.68, lon: 139.76, zone: "Asia/Tokyo"),
    ]
    let train = Booking(
        id: "bk-train", provider: "Shinkansen", status: .confirmed,
        details: .transport(TransportDetails(mode: .rail, fromPlaceId: "pl-kyoto", toPlaceId: "pl-tokyo")))
    let stayA = Booking(
        id: "bk-a", provider: "Rooms", status: .confirmed,
        details: .stay(StayDetails(name: "Flat A", address: "Kyoto", checkIn: t("2030-12-03T15:00"), checkOut: t("2030-12-04T11:00"))))
    let stayB = Booking(
        id: "bk-b", provider: "Rooms", status: .confirmed,
        details: .stay(StayDetails(name: "Flat B", address: "Tokyo", checkIn: t("2030-12-04T16:00"), checkOut: t("2030-12-05T11:00"))))

    func untimedTrain(id: String = "owner-train") -> PlanItem {
        PlanItem(id: id, kind: .transport, title: "Shinkansen: Kyoto to Tokyo", bookingId: "bk-train",
                 timing: UntimedPlans.timing, timeNotSet: true)
    }

    /// The changeover day as an import leaves it: "Leave Flat A", a timed 11:00 check-out plan,
    /// the train with no time, and "Go to Flat B", each placed by its rule.
    func changeover() throws -> (Pack, Edits) {
        let pack = makePack(days: days, items: [], places: places)
        var edits = Edits()
        for booking in [train, stayA, stayB] { try edits.addBooking(booking, base: pack) }
        try edits.addItem(PlanItem(id: "owner-leave-a", kind: .stay, title: "Leave Flat A", placeId: "pl-flat-a",
                                   bookingId: "bk-a", timing: UntimedPlans.timing, stayRole: .leave), toDay: "d-1204", base: pack)
        try edits.addItem(untimedTrain(), toDay: "d-1204", base: pack)
        try edits.addItem(PlanItem(id: "owner-goto-b", kind: .stay, title: "Go to Flat B", placeId: "pl-flat-b",
                                   bookingId: "bk-b", timing: UntimedPlans.timing, stayRole: .goTo), toDay: "d-1204", base: pack)
        // The itinerary's timed line comes in last, as the importer adds it.
        try edits.addItem(fixed("owner-checkout", "2030-12-04T11:00", place: "pl-flat-a"), toDay: "d-1204", base: pack)
        try edits.placeUntimedPlan("owner-train", base: pack)
        try edits.placeStayStep("owner-leave-a", base: pack)
        try edits.placeStayStep("owner-goto-b", base: pack)
        return (pack, edits)
    }

    // MARK: Model

    @Test func awaitsTimeOnlyWhileTheTimingIsFlexible() {
        var item = untimedTrain()
        #expect(item.awaitsTime)
        item.timing = .fixed(start: t("2030-12-04T13:00"), end: nil)
        #expect(!item.awaitsTime)
        #expect(!PlanItem(id: "x", kind: .plan, title: "x", timing: UntimedPlans.timing).awaitsTime)
        #expect(!PlanItem(id: "s", kind: .stay, title: "s", timing: UntimedPlans.timing, stayRole: .goTo, timeNotSet: true).awaitsTime)
    }

    @Test func timeNotSetRoundTripsAndIsAbsentWhenNil() throws {
        let encoded = try JSONEncoder().encode(untimedTrain())
        let json = try #require(String(data: encoded, encoding: .utf8))
        #expect(json.contains("\"timeNotSet\":true"))
        #expect(try JSONDecoder().decode(PlanItem.self, from: encoded) == untimedTrain())
        let plain = try JSONEncoder().encode(flexible("p", 30))
        #expect(!(String(data: plain, encoding: .utf8) ?? "").contains("timeNotSet"))
    }

    @Test func anActivityWithoutAMeetingTimeDecodesAndHasNoAnchor() throws {
        let json = #"{"id":"bk-tour","type":"activity","provider":"Tours","status":"confirmed","documentIds":[],"activity":{"redemption":"Show e-ticket"}}"#
        let booking = try JSONDecoder().decode(Booking.self, from: Data(json.utf8))
        guard case .activity(let activity) = booking.details else { Issue.record("not an activity"); return }
        #expect(activity.meetAt == nil)
        #expect(booking.anchors.isEmpty)
    }

    // MARK: Placement and scheduling

    @Test func theTrainComesAfterTheCheckOutAndBeforeGoingToTheNextStay() throws {
        let (pack, edits) = try changeover()
        let trip = apply(edits, to: pack)
        #expect(trip.day(id: "d-1204")?.itemIds == ["owner-leave-a", "owner-checkout", "owner-train", "owner-goto-b"])
    }

    @Test func goToAStayIsPlacedAfterAPlanWhoseTimeIsNotSet() throws {
        let pack = makePack(days: days, items: [], places: places)
        var edits = Edits()
        for booking in [train, stayB] { try edits.addBooking(booking, base: pack) }
        try edits.addItem(PlanItem(id: "owner-goto-b", kind: .stay, title: "Go to Flat B", placeId: "pl-flat-b",
                                   bookingId: "bk-b", timing: UntimedPlans.timing, stayRole: .goTo), toDay: "d-1204", base: pack)
        try edits.addItem(untimedTrain(), toDay: "d-1204", base: pack)
        try edits.placeStayStep("owner-goto-b", base: pack)
        #expect(apply(edits, to: pack).day(id: "d-1204")?.itemIds == ["owner-train", "owner-goto-b"])
    }

    @Test func scheduleListsItUntimedWithNoLeaveByOrConflict() throws {
        let (pack, edits) = try changeover()
        let trip = apply(edits, to: pack)
        let plan = schedule(try #require(trip.day(id: "d-1204")), in: trip)
        let entry = try #require(plan.entries.first { $0.id == "owner-train" })
        #expect(entry.isUntimed)
        #expect(entry.isTimeNotSet)
        #expect(!entry.isFixed)
        #expect(entry.leaveBy == nil)
        #expect(entry.conflict == nil)
        #expect(entry.bufferMinutes == 0)
        // It comes up when the check-out (11:00, no length) is over and takes no time.
        #expect(entry.start == t("2030-12-04T11:00"))
        #expect(entry.end == entry.start)
        // Stay steps are untimed too, but they are not "time not set".
        #expect(plan.entries.filter(\.isTimeNotSet).map(\.id) == ["owner-train"])
        // After the train the traveller is in Tokyo, so "Go to Flat B" starts from Tokyo Station.
        let goTo = try #require(plan.entries.first { $0.id == "owner-goto-b" })
        #expect(goTo.origin == .place("pl-tokyo"))
    }

    @Test func noRemindersAndNoCountdownForIt() throws {
        let (pack, edits) = try changeover()
        let trip = apply(edits, to: pack)
        let reminders = notifications(for: trip, now: t("2030-12-01T00:00").instant)
        #expect(!reminders.contains { $0.itemId == "owner-train" })
        let states = timeline(trip: trip, now: t("2030-12-04T11:30").instant)
        let state = try #require(states.state(at: t("2030-12-04T11:30").instant))
        #expect(state.next?.id == "owner-train")
        #expect(state.next?.isUntimed == true)
        #expect(state.leaveBy == nil)
        #expect(state.countdown == nil)
        #expect(state.phase != .leaveNow)
        // It is never the target of a countdown or a leave-by anywhere in the timeline.
        #expect(!states.contains { $0.next?.id == "owner-train" && ($0.countdown != nil || $0.leaveBy != nil) })
    }

    @Test func itIsListedAsAwaitingTime() throws {
        let (pack, edits) = try changeover()
        #expect(apply(edits, to: pack).itemsAwaitingTime.map(\.id) == ["owner-train"])
    }

    // MARK: Setting the time

    @Test func settingTheTimeMakesItATimedBookedStepInClockOrder() throws {
        var (pack, edits) = try changeover()
        // A timed lunch at 12:30 on the same day: the 14:10 train goes after it.
        try edits.addItem(fixed("owner-lunch", "2030-12-04T12:30", "2030-12-04T13:15"), toDay: "d-1204", base: pack)
        try edits.setTime(ofUntimedPlan: "owner-train", start: t("2030-12-04T14:10"), base: pack)
        let trip = apply(edits, to: pack)

        let item = try #require(trip.items["owner-train"])
        #expect(item.timing == .fixed(start: t("2030-12-04T14:10"), end: nil))
        #expect(item.timeNotSet == nil)
        #expect(!item.awaitsTime)
        guard case .transport(let details)? = trip.bookings["bk-train"]?.details else { Issue.record("no train"); return }
        #expect(details.depart == t("2030-12-04T14:10"))
        #expect(trip.anchor(of: item) == .transportDeparture)
        #expect(trip.isBookingFixed(item))
        #expect(trip.day(id: "d-1204")?.itemIds
                == ["owner-leave-a", "owner-checkout", "owner-lunch", "owner-train", "owner-goto-b"])

        let plan = schedule(try #require(trip.day(id: "d-1204")), in: trip)
        let entry = try #require(plan.entries.first { $0.id == "owner-train" })
        #expect(!entry.isUntimed && !entry.isTimeNotSet && entry.isFixed)
        #expect(entry.leaveBy != nil)
        // Now it has reminders like any booked departure.
        let reminders = notifications(for: trip, now: t("2030-12-01T00:00").instant)
        #expect(reminders.contains { $0.id == "owner-train.leaveNow" })
        #expect(trip.itemsAwaitingTime.isEmpty)
    }

    @Test func settingAnEarlyTimeMovesItBeforeLaterItems() throws {
        var (pack, edits) = try changeover()
        try edits.setTime(ofUntimedPlan: "owner-train", start: t("2030-12-04T09:05"), base: pack)
        // Before the 11:00 check-out plan, still after "Leave"; "Go to Flat B" after the last timed item.
        #expect(apply(edits, to: pack).day(id: "d-1204")?.itemIds
                == ["owner-leave-a", "owner-train", "owner-checkout", "owner-goto-b"])
    }

    @Test func theTimeKeepsTheZoneTheOwnerChose() throws {
        var (pack, edits) = try changeover()
        let start = t("2030-12-04T13:00", "Asia/Seoul")
        try edits.setTime(ofUntimedPlan: "owner-train", start: start, base: pack)
        #expect(apply(edits, to: pack).items["owner-train"]?.timing.fixedStart?.zone == "Asia/Seoul")
    }

    @Test func aTimedActivityBookingGetsItsMeetingTime() throws {
        let pack = makePack(days: days, items: [], places: places)
        var edits = Edits()
        let tour = Booking(id: "bk-tour", provider: "Tours", status: .confirmed,
                           details: .activity(ActivityDetails(meetAt: nil, endsAt: t("2030-12-05T17:00"))))
        try edits.addBooking(tour, base: pack)
        try edits.addItem(PlanItem(id: "owner-tour", kind: .activity, title: "Tour", bookingId: "bk-tour",
                                   timing: UntimedPlans.timing, timeNotSet: true), toDay: "d-1205", base: pack)
        try edits.setTime(ofUntimedPlan: "owner-tour", start: t("2030-12-05T10:00"), base: pack)
        let trip = apply(edits, to: pack)
        guard case .activity(let activity)? = trip.bookings["bk-tour"]?.details else { Issue.record("no tour"); return }
        #expect(activity.meetAt == t("2030-12-05T10:00"))
        #expect(trip.items["owner-tour"]?.timing == .fixed(start: t("2030-12-05T10:00"), end: t("2030-12-05T17:00")))
        #expect(trip.anchor(of: try #require(trip.items["owner-tour"])) == .activityMeeting)
    }

    @Test func aPackItemTakesItsTimeThroughTheOverlayAndKeepsItAcrossPackRefreshes() throws {
        let day = Day(id: "d-1204", date: date("2030-12-04"), city: "Kyoto", zone: "Asia/Tokyo",
                      itemIds: ["p-train"])
        let packItem = PlanItem(id: "p-train", kind: .transport, title: "Train", timing: UntimedPlans.timing, timeNotSet: true)
        var pack = makePack(days: [day], items: [packItem], places: places)
        var edits = Edits()
        try edits.setTime(ofUntimedPlan: "p-train", start: t("2030-12-04T15:00"), base: pack)
        #expect(edits.items["p-train"]?.timing == .fixed(start: t("2030-12-04T15:00"), end: nil))
        #expect(apply(edits, to: pack).items["p-train"]?.awaitsTime == false)
        // A new pack version that still says "time not set" does not undo the owner's time.
        pack.version += 1
        edits.refreshSnapshots(from: pack)
        let after = try #require(apply(edits, to: pack).items["p-train"])
        #expect(after.timing.fixedStart == t("2030-12-04T15:00"))
        #expect(!after.awaitsTime)
    }

    @Test func anItemFixedByABookingIsRefused() throws {
        var (pack, edits) = try changeover()
        try edits.setTime(ofUntimedPlan: "owner-train", start: t("2030-12-04T14:10"), base: pack)
        #expect(throws: EditError.bookingFixed(itemId: "owner-train")) {
            try edits.setTime(ofUntimedPlan: "owner-train", start: t("2030-12-04T15:10"), base: pack)
        }
        _ = pack
    }
}
