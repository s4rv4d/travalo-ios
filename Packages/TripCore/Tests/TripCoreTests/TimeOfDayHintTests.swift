import Foundation
import Testing
@testable import TripCore

@Suite struct TimeOfDayHintTests {
    func plan(_ id: String, _ title: String, notes: String? = nil, preferred: LocalTime? = nil) -> PlanItem {
        PlanItem(id: id, kind: .plan, title: title, notes: notes,
                 timing: .flexible(minutes: 60, preferredStart: preferred))
    }
    func starts(_ items: [PlanItem]) -> [String] {
        let (trip, day) = oneDayTrip(items)
        return schedule(day, in: trip).entries.map { "\($0.item.id) \(hhmm($0.start))-\(hhmm($0.end))" }
    }

    @Test func eveningNambaLandsAfterSixOnADayWithMorningSteps() {
        let result = starts([
            plan("a", "Morning walk"), plan("b", "Osaka Castle"), plan("c", "Evening Namba / Dotonbori"),
        ])
        #expect(result == ["a 09:00-10:00", "b 10:00-11:00", "c 18:00-19:00"])
    }

    @Test func eveningPlanStillFollowsEarlierStepsThatRunLate() {
        let result = starts([
            plan("a", "Day trip", preferred: t("2027-05-01T17:30")), plan("b", "Dinner at Ichiran"),
        ])
        #expect(result == ["a 17:30-18:30", "b 18:30-19:30"])
    }

    @Test func dinnerLandsInTheEvening() {
        #expect(starts([plan("a", "Dinner at Ichiran")]) == ["a 18:00-19:00"])
        #expect(starts([plan("a", "Yakiniku dinner")]) == ["a 18:00-19:00"])
        #expect(starts([plan("a", "Shibuya night view")]) == ["a 18:00-19:00"])
        #expect(starts([plan("a", "Shinjuku nightlife")]) == ["a 18:00-19:00"])
    }

    @Test func nightAloneIsHalfPastSeven() {
        #expect(starts([plan("a", "Night out")]) == ["a 19:30-20:30"])
    }

    @Test func lunchLandsAroundNoon() {
        #expect(starts([plan("a", "Temple"), plan("b", "Lunch at Nishiki Market")]) == ["a 09:00-10:00", "b 12:00-13:00"])
    }

    @Test func afternoonAndMorningHints() {
        #expect(starts([plan("a", "Afternoon tea")]) == ["a 14:00-15:00"])
        // A morning hint is earlier than the cursor, so it changes nothing.
        #expect(starts([plan("a", "Breakfast")]) == ["a 09:00-10:00"])
        #expect(TimeOfDayHint.hint(title: "Sunrise hike")?.period == .morning)
        #expect(TimeOfDayHint.hint(title: "Early start")?.minutesFromMidnight == 8 * 60)
    }

    @Test func noHintBehavesAsBefore() {
        #expect(starts([plan("a", "Golden Gai"), plan("b", "Nightingale Cafe"), plan("c", "Barbecue")])
            == ["a 09:00-10:00", "b 10:00-11:00", "c 11:00-12:00"])
    }

    @Test func wholeWordMatchingAndCase() {
        #expect(TimeOfDayHint.hint(title: "Nightingale") == nil)
        #expect(TimeOfDayHint.hint(title: "Barbecue") == nil)
        #expect(TimeOfDayHint.hint(title: "Golden Gai") == nil)
        #expect(TimeOfDayHint.hint(title: "Eveningwear shop") == nil)
        #expect(TimeOfDayHint.hint(title: "Craft BAR hopping")?.period == .evening)
        #expect(TimeOfDayHint.hint(title: "EVENING stroll")?.hour == 18)
        #expect(TimeOfDayHint.hint(title: "Lunch then dinner")?.period == .lunch)
        #expect(TimeOfDayHint.hint(title: "Early dinner")?.period == .evening)
    }

    @Test func noteIsReadWhenTheTitleSaysNothing() {
        #expect(TimeOfDayHint.hint(title: "Namba", notes: "Go for dinner")?.period == .evening)
        #expect(TimeOfDayHint.hint(title: "Lunch spot", notes: "dinner later")?.period == .lunch)
        #expect(starts([plan("a", "Namba", notes: "Evening")]) == ["a 18:00-19:00"])
    }

    @Test func userSetTimesAreNeverMoved() {
        // A preferred start the user set wins over the title's words.
        #expect(starts([plan("a", "Evening Namba", preferred: t("2027-05-01T10:00"))]) == ["a 10:00-11:00"])
        // A fixed time is never touched.
        let item = PlanItem(id: "f", kind: .plan, title: "Evening Namba",
                            timing: .fixed(start: t("2027-05-01T11:00"), end: t("2027-05-01T12:00")))
        #expect(starts([item]) == ["f 11:00-12:00"])
    }

    @Test func bookedAndUntimedPlansAreLeftAlone() {
        let flex = Timing.flexible(minutes: 60, preferredStart: nil)
        #expect(TimeOfDayHint.hint(for: PlanItem(id: "r", kind: .transport, title: "Night train", timing: flex)) == nil)
        #expect(TimeOfDayHint.hint(for: PlanItem(id: "b", kind: .activity, title: "Dinner cruise", bookingId: "bk", timing: flex)) == nil)
        #expect(TimeOfDayHint.hint(for: PlanItem(id: "u", kind: .activity, title: "Dinner", timing: UntimedPlans.timing, timeNotSet: true)) == nil)
    }
}
