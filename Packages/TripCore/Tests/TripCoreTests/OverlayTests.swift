import Foundation
import Testing
@testable import TripCore

@Suite struct OverlayTests {
    let pack: Pack

    init() throws {
        pack = try loadFixture()
    }

    func order(_ dayId: String, _ edits: Edits, in pack: Pack? = nil) -> [String] {
        apply(edits, to: pack ?? self.pack).day(id: dayId)?.itemIds ?? []
    }

    /// The fixture with changes applied, as a later pack version.
    func nextPack(version: Int, _ change: (inout Pack) -> Void) -> Pack {
        var next = pack
        next.version = version
        change(&next)
        return next
    }

    @Test func noEditsGivesThePackUnchanged() {
        let trip = apply(Edits(), to: pack)
        #expect(trip.days.map(\.itemIds) == pack.trip.days.map(\.itemIds))
        #expect(trip.items.count == pack.items.count)
        #expect(trip.unplacedItemIds.isEmpty)
        #expect(trip.packVersion == 1)
        #expect(trip == EffectiveTrip(pack: pack))
    }

    @Test func reorderWithinADay() throws {
        var edits = Edits()
        #expect(order("d-0313", edits) == ["i-ueno", "i-akihabara", "i-note-transit-card"])
        try edits.reorderItem("i-akihabara", toIndex: 0, base: pack)
        #expect(order("d-0313", edits) == ["i-akihabara", "i-ueno", "i-note-transit-card"])
        try edits.reorderItem("i-akihabara", toIndex: 2, base: pack)
        #expect(order("d-0313", edits) == ["i-ueno", "i-note-transit-card", "i-akihabara"])

        // A fixed item may be reordered inside its own day; its clock time does not change.
        try edits.reorderItem("i-checkin-asakusa", toIndex: 2, base: pack)
        let trip = apply(edits, to: pack)
        #expect(trip.day(id: "d-0312")?.itemIds == ["i-arrive-hnd", "i-sensoji", "i-checkin-asakusa"])
        #expect(trip.items["i-checkin-asakusa"]?.timing.fixedStart == t("2027-03-12T15:00"))

        #expect(throws: EditError.indexOutOfRange(3)) { try edits.reorderItem("i-ueno", toIndex: 3, base: pack) }
        #expect(throws: EditError.itemNotFound("nope")) { try edits.reorderItem("nope", toIndex: 0, base: pack) }
    }

    @Test func setWholeDayOrder() throws {
        var edits = Edits()
        try edits.setOrder(["i-note-transit-card", "i-akihabara", "i-ueno"], forDay: "d-0313", base: pack)
        #expect(order("d-0313", edits) == ["i-note-transit-card", "i-akihabara", "i-ueno"])
        #expect(throws: EditError.orderMismatch(dayId: "d-0313")) {
            try edits.setOrder(["i-ueno", "i-akihabara"], forDay: "d-0313", base: pack)
        }
        #expect(throws: EditError.orderMismatch(dayId: "d-0313")) {
            try edits.setOrder(["i-ueno", "i-akihabara", "i-sensoji"], forDay: "d-0313", base: pack)
        }
    }

    @Test func moveBetweenDays() throws {
        var edits = Edits()
        try edits.moveItem("i-sensoji", toDay: "d-0316", base: pack)
        #expect(order("d-0312", edits) == ["i-arrive-hnd", "i-checkin-asakusa"])
        #expect(order("d-0316", edits) == ["i-sensoji"])

        // Move again, into a chosen position.
        try edits.moveItem("i-sensoji", toDay: "d-0313", at: 1, base: pack)
        #expect(order("d-0316", edits).isEmpty)
        #expect(order("d-0313", edits) == ["i-ueno", "i-sensoji", "i-akihabara", "i-note-transit-card"])
        #expect(apply(edits, to: pack).editedItemIds == ["i-sensoji"])

        #expect(throws: EditError.dayNotFound("d-none")) { try edits.moveItem("i-sensoji", toDay: "d-none", base: pack) }
    }

    @Test func movingAnItemWithAPreferredStartKeepsItsClockTimeOnTheNewDate() throws {
        var edits = Edits()
        try edits.moveItem("i-fushimi", toDay: "d-0319", at: 0, base: pack)
        let moved = apply(edits, to: pack).items["i-fushimi"]
        #expect(moved?.timing == .flexible(minutes: 150, preferredStart: t("2027-03-19T07:00")))
    }

    @Test func movingAFixedItemWithoutABookingRedatesIt() throws {
        let days = [
            Day(id: "d1", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo", itemIds: ["dinner"]),
            Day(id: "d2", date: date("2027-05-04"), city: "Y", zone: "Asia/Singapore"),
        ]
        let base = makePack(days: days, items: [fixed("dinner", "2027-05-01T19:00", "2027-05-01T20:30")])
        var edits = Edits()
        try edits.moveItem("dinner", toDay: "d2", base: base)
        let trip = apply(edits, to: base)
        #expect(trip.day(id: "d2")?.itemIds == ["dinner"])
        #expect(trip.items["dinner"]?.timing == .fixed(
            start: t("2027-05-04T19:00", "Asia/Singapore"), end: t("2027-05-04T20:30", "Asia/Singapore")))
    }

    @Test func movingABookingFixedItemIsRefused() {
        var edits = Edits()
        for itemId in ["i-checkin-asakusa", "i-fly-sin-hnd", "i-tsukiji-walk", "i-train-kyoto", "i-checkout-kyoto"] {
            #expect(throws: EditError.bookingFixed(itemId: itemId)) {
                try edits.moveItem(itemId, toDay: "d-0316", base: pack)
            }
        }
        #expect(edits.isEmpty)
        #expect(throws: EditError.bookingFixed(itemId: "i-tsukiji-walk")) {
            try edits.setTiming(.flexible(minutes: 30, preferredStart: nil), ofItem: "i-tsukiji-walk", base: pack)
        }
        #expect(throws: EditError.bookingFixed(itemId: "i-fly-home")) {
            try edits.deleteItem("i-fly-home", base: pack)
        }
        #expect(edits.isEmpty)
        #expect(apply(edits, to: pack).isBookingFixed(itemId: "i-checkin-asakusa"))
        #expect(!apply(edits, to: pack).isBookingFixed(itemId: "i-sensoji"))
    }

    @Test func aHandWrittenMoveOfABookingFixedItemIsIgnoredByTheMerge() {
        // Even if edits.json says so, the pack wins on where a booking sits.
        var edits = Edits()
        edits.items["i-checkin-asakusa"] = ItemEdit(
            timing: .flexible(minutes: 5, preferredStart: nil), dayId: "d-0316")
        let trip = apply(edits, to: pack)
        #expect(trip.day(containing: "i-checkin-asakusa")?.id == "d-0312")
        #expect(trip.items["i-checkin-asakusa"]?.timing.fixedStart == t("2027-03-12T15:00"))
    }

    @Test func addAnItemAndABooking() throws {
        var edits = Edits()
        let ramen = PlanItem(id: "own-ramen", kind: .plan, title: "Ramen", placeId: "p-akihabara",
                             timing: .flexible(minutes: 45, preferredStart: nil))
        try edits.addItem(ramen, toDay: "d-0313", at: 1, base: pack)
        try edits.addItem(flexible("own-rest", 120), toDay: "d-0316", base: pack)

        let dinner = Booking(
            id: "own-dinner", provider: "Restaurant", status: .confirmed,
            details: .activity(ActivityDetails(meetAt: t("2027-03-16T19:00"))))
        try edits.addBooking(dinner, base: pack)
        try edits.addItem(
            fixed("own-dinner-item", "2027-03-16T19:00", booking: "own-dinner", kind: .activity),
            toDay: "d-0316", base: pack)

        let trip = apply(edits, to: pack)
        #expect(trip.day(id: "d-0313")?.itemIds == ["i-ueno", "own-ramen", "i-akihabara", "i-note-transit-card"])
        #expect(trip.day(id: "d-0316")?.itemIds == ["own-rest", "own-dinner-item"])
        #expect(trip.items["own-ramen"] == ramen)
        #expect(trip.ownerItemIds == ["own-ramen", "own-rest", "own-dinner-item"])
        #expect(trip.ownerBookingIds == ["own-dinner"])
        #expect(trip.bookings["own-dinner"] == dinner)
        #expect(trip.isBookingFixed(itemId: "own-dinner-item"))

        #expect(throws: EditError.duplicateId("own-ramen")) { try edits.addItem(ramen, toDay: "d-0314", base: pack) }
        #expect(throws: EditError.duplicateId("i-ueno")) { try edits.addItem(flexible("i-ueno", 5), toDay: "d-0314", base: pack) }
        #expect(throws: EditError.duplicateId("b-stay-kyoto")) {
            try edits.addBooking(stayBooking("b-stay-kyoto", checkIn: "2027-03-15T16:00", checkOut: "2027-03-18T10:00"), base: pack)
        }
        #expect(throws: EditError.dayNotFound("d-none")) { try edits.addItem(flexible("own-x", 5), toDay: "d-none", base: pack) }

        // Owner items can be edited in place and moved.
        try edits.setTitle("Late ramen", ofItem: "own-ramen", base: pack)
        try edits.moveItem("own-ramen", toDay: "d-0314", base: pack)
        let after = apply(edits, to: pack)
        #expect(after.items["own-ramen"]?.title == "Late ramen")
        #expect(after.day(id: "d-0314")?.itemIds == ["i-tsukiji-walk", "own-ramen"])
        #expect(after.day(id: "d-0313")?.itemIds == ["i-ueno", "i-akihabara", "i-note-transit-card"])

        // An owner booking's time can be changed; its fixed item follows.
        try edits.setBookingTime(t("2027-03-16T19:30"), for: .meetAt, ofBooking: "own-dinner", base: pack)
        #expect(apply(edits, to: pack).items["own-dinner-item"]?.timing.fixedStart == t("2027-03-16T19:30"))
    }

    @Test func deleteAndRestore() throws {
        var edits = Edits()
        try edits.setNotes("Bring the camera", ofItem: "i-akihabara", base: pack)
        try edits.deleteItem("i-akihabara", base: pack)
        var trip = apply(edits, to: pack)
        #expect(trip.items["i-akihabara"] == nil)
        #expect(trip.day(id: "d-0313")?.itemIds == ["i-ueno", "i-note-transit-card"])
        #expect(trip.unplacedItemIds.isEmpty)
        #expect(throws: EditError.itemNotFound("i-akihabara")) { try edits.deleteItem("i-akihabara", base: pack) }

        edits.restoreItem("i-akihabara")
        trip = apply(edits, to: pack)
        #expect(trip.day(id: "d-0313")?.itemIds == ["i-ueno", "i-akihabara", "i-note-transit-card"])
        #expect(trip.items["i-akihabara"]?.notes == "Bring the camera")

        // Deleting an owner item removes it for good.
        try edits.addItem(flexible("own-x", 30), toDay: "d-0313", at: 0, base: pack)
        try edits.deleteItem("own-x", base: pack)
        #expect(edits.addedItems.isEmpty)
        #expect(apply(edits, to: pack).day(id: "d-0313")?.itemIds == ["i-ueno", "i-akihabara", "i-note-transit-card"])
    }

    @Test func editTitleNotesAndTime() throws {
        var edits = Edits()
        try edits.setTitle("Ueno, slowly", ofItem: "i-ueno", base: pack)
        try edits.setNotes("Start at the pond", ofItem: "i-ueno", base: pack)
        try edits.setTiming(.flexible(minutes: 240, preferredStart: t("2027-03-13T10:00")), ofItem: "i-ueno", base: pack)
        var item = apply(edits, to: pack).items["i-ueno"]
        #expect(item?.title == "Ueno, slowly")
        #expect(item?.notes == "Start at the pond")
        #expect(item?.timing == .flexible(minutes: 240, preferredStart: t("2027-03-13T10:00")))

        // Notes on a booking-fixed item are the owner's to change; clearing them works too.
        try edits.setNotes("Seat 14A if it clears", ofItem: "i-fly-sin-hnd", base: pack)
        #expect(apply(edits, to: pack).items["i-fly-sin-hnd"]?.notes == "Seat 14A if it clears")
        try edits.setNotes(nil, ofItem: "i-fly-sin-hnd", base: pack)
        #expect(apply(edits, to: pack).items["i-fly-sin-hnd"]?.notes == nil)

        // Pinning a flexible item to a time.
        try edits.setTiming(.fixed(start: t("2027-03-13T11:00"), end: nil), ofItem: "i-ueno", base: pack)
        item = apply(edits, to: pack).items["i-ueno"]
        #expect(item?.timing.fixedStart == t("2027-03-13T11:00"))

        #expect(throws: EditError.itemNotFound("nope")) { try edits.setNotes("x", ofItem: "nope", base: pack) }
    }

    @Test func overridesSurviveANewPackVersion() throws {
        var edits = Edits()
        try edits.setNotes("Start at the pond", ofItem: "i-ueno", base: pack)
        try edits.setTitle("Ueno, slowly", ofItem: "i-ueno", base: pack)
        try edits.reorderItem("i-akihabara", toIndex: 0, base: pack)
        try edits.moveItem("i-sensoji", toDay: "d-0313", base: pack)
        try edits.deleteItem("i-note-transit-card", base: pack)
        try edits.addItem(flexible("own-coffee", 30), toDay: "d-0313", at: 0, base: pack)
        #expect(order("d-0313", edits) == ["own-coffee", "i-akihabara", "i-ueno", "i-sensoji"])

        // Version 2: the pack renames Ueno, retimes it, adds an item after it, and moves check-in.
        let v2 = nextPack(version: 2) { next in
            let ueno = next.items.firstIndex { $0.id == "i-ueno" }!
            next.items[ueno].title = "Ueno Park (pack retitled)"
            next.items[ueno].notes = "Pack notes"
            next.items[ueno].timing = .flexible(minutes: 200, preferredStart: nil)
            next.items.append(flexible("i-yanaka", 60))
            let day = next.trip.days.firstIndex { $0.id == "d-0313" }!
            next.trip.days[day].itemIds = ["i-ueno", "i-yanaka", "i-akihabara", "i-note-transit-card"]
        }
        let trip = apply(edits, to: v2)
        #expect(trip.packVersion == 2)
        // The owner wins on title, notes, order, day, additions and deletions ...
        #expect(trip.items["i-ueno"]?.title == "Ueno, slowly")
        #expect(trip.items["i-ueno"]?.notes == "Start at the pond")
        #expect(trip.items["i-note-transit-card"] == nil)
        #expect(trip.day(containing: "i-sensoji")?.id == "d-0313")
        // ... the pack's new timing shows because the owner never touched timing ...
        #expect(trip.items["i-ueno"]?.timing == .flexible(minutes: 200, preferredStart: nil))
        // ... and the pack's new item lands right after its pack predecessor in the owner's order.
        #expect(trip.day(id: "d-0313")?.itemIds == ["own-coffee", "i-akihabara", "i-ueno", "i-yanaka", "i-sensoji"])
        #expect(trip.unplacedItemIds.isEmpty)
    }

    @Test func aVanishedTargetBecomesAnUnplacedItem() throws {
        var edits = Edits()
        try edits.setNotes("Start at the pond", ofItem: "i-ueno", base: pack)
        try edits.reorderItem("i-akihabara", toIndex: 0, base: pack)
        try edits.addItem(flexible("own-rest", 60), toDay: "d-0316", base: pack)
        try edits.moveItem("i-kiyomizu", toDay: "d-0316", base: pack)

        // Version 2 drops the Ueno item and the whole empty day.
        let v2 = nextPack(version: 2) { next in
            next.items.removeAll { $0.id == "i-ueno" }
            let day = next.trip.days.firstIndex { $0.id == "d-0313" }!
            next.trip.days[day].itemIds.removeAll { $0 == "i-ueno" }
            next.trip.days.removeAll { $0.id == "d-0316" }
        }
        #expect(validate(v2).isEmpty)
        var trip = apply(edits, to: v2)

        // The edited item is kept, with the owner's notes, on its last known content.
        #expect(trip.unplacedItemIds == ["own-rest", "i-ueno"])
        #expect(trip.orphanedItemIds == ["i-ueno"])
        #expect(trip.items["i-ueno"]?.title == "Ueno Park and the museums")
        #expect(trip.items["i-ueno"]?.notes == "Start at the pond")
        #expect(trip.unplacedItems.map(\.id) == ["own-rest", "i-ueno"])
        #expect(trip.day(id: "d-0313")?.itemIds == ["i-akihabara", "i-note-transit-card"])
        // A pack item moved to a day that vanished falls back to the pack's day.
        #expect(trip.day(containing: "i-kiyomizu")?.id == "d-0317")
        // Nothing was lost from the overlay itself.
        #expect(edits.items["i-ueno"]?.notes == "Start at the pond")

        // Unplaced items can be placed again.
        try edits.moveItem("i-ueno", toDay: "d-0314", base: v2)
        try edits.moveItem("own-rest", toDay: "d-0317", at: 0, base: v2)
        trip = apply(edits, to: v2)
        #expect(trip.unplacedItemIds.isEmpty)
        #expect(trip.day(id: "d-0314")?.itemIds == ["i-tsukiji-walk", "i-ueno"])
        #expect(trip.day(id: "d-0317")?.itemIds.first == "own-rest")

        // And if a later pack brings the item back, the edit applies to the pack's item again.
        let v3 = nextPack(version: 3) { _ in }
        let restored = apply(edits, to: v3)
        #expect(restored.orphanedItemIds.isEmpty)
        #expect(restored.items["i-ueno"]?.notes == "Start at the pond")
    }

    @Test func bookingStatusOverrideHoldsUntilThePackChangesTheFact() throws {
        var edits = Edits()
        try edits.setBookingStatus(.confirmed, ofBooking: "b-flight-out-2", base: pack)
        #expect(apply(edits, to: pack).bookings["b-flight-out-2"]?.status == .confirmed)

        // A new pack that still says "waitlisted" has learned nothing new: the owner's value stays.
        let stale = nextPack(version: 2) { _ in }
        #expect(apply(edits, to: stale).bookings["b-flight-out-2"]?.status == .confirmed)

        // A new pack that changes the status is a booking fact: the pack wins.
        let cancelled = nextPack(version: 3) { next in
            let index = next.bookings.firstIndex { $0.id == "b-flight-out-2" }!
            next.bookings[index].status = .cancelled
        }
        #expect(apply(edits, to: cancelled).bookings["b-flight-out-2"]?.status == .cancelled)

        // Setting the pack's own value removes the override.
        try edits.setBookingStatus(.waitlisted, ofBooking: "b-flight-out-2", base: pack)
        #expect(edits.bookings.isEmpty)
        #expect(throws: EditError.bookingNotFound("b-none")) {
            try edits.setBookingStatus(.confirmed, ofBooking: "b-none", base: pack)
        }
    }

    @Test func bookingTimeOverrideMovesTheItemsThatStandOnIt() throws {
        var edits = Edits()
        let newDeparture = t("2027-03-11T23:10", "Asia/Singapore")
        let newArrival = t("2027-03-12T07:00")
        try edits.setBookingTime(newDeparture, for: .scheduledDepart, ofBooking: "b-flight-out-2", base: pack)
        try edits.setBookingTime(newArrival, for: .scheduledArrive, ofBooking: "b-flight-out-2", base: pack)

        let trip = apply(edits, to: pack)
        #expect(trip.bookings["b-flight-out-2"]?.time(.scheduledDepart) == newDeparture)
        #expect(trip.items["i-fly-sin-hnd"]?.timing == .fixed(start: newDeparture, end: newArrival))
        #expect(trip.items["i-arrive-hnd"]?.timing == .fixed(start: newArrival, end: nil))
        #expect(trip.anchor(of: trip.items["i-arrive-hnd"]!) == .flightArrival)

        // The pack retimes the departure itself: the pack wins for that field only.
        let retimed = nextPack(version: 2) { next in
            let index = next.bookings.firstIndex { $0.id == "b-flight-out-2" }!
            next.bookings[index].setTime(t("2027-03-11T21:00", "Asia/Singapore"), for: .scheduledDepart)
            let item = next.items.firstIndex { $0.id == "i-fly-sin-hnd" }!
            next.items[item].timing = .fixed(start: t("2027-03-11T21:00", "Asia/Singapore"), end: t("2027-03-12T06:30"))
        }
        let after = apply(edits, to: retimed)
        #expect(after.items["i-fly-sin-hnd"]?.timing == .fixed(
            start: t("2027-03-11T21:00", "Asia/Singapore"), end: newArrival))

        #expect(throws: EditError.fieldNotApplicable(.checkIn)) {
            try edits.setBookingTime(newArrival, for: .checkIn, ofBooking: "b-flight-out-2", base: pack)
        }
    }

    @Test func editsRoundTripThroughJSON() throws {
        var edits = Edits()
        try edits.setNotes("Start at the pond", ofItem: "i-ueno", base: pack)
        try edits.reorderItem("i-akihabara", toIndex: 0, base: pack)
        try edits.moveItem("i-sensoji", toDay: "d-0316", base: pack)
        try edits.deleteItem("i-nishiki", base: pack)
        try edits.addItem(flexible("own-rest", 60), toDay: "d-0316", base: pack)
        try edits.addBooking(stayBooking("own-stay", checkIn: "2027-03-16T15:00", checkOut: "2027-03-17T10:00"), base: pack)
        try edits.setBookingStatus(.confirmed, ofBooking: "b-flight-out-2", base: pack)
        try edits.setBookingTime(t("2027-03-15T12:45"), for: .depart, ofBooking: "b-train-kyoto", base: pack)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(edits)
        let decoded = try JSONDecoder().decode(Edits.self, from: data)
        #expect(decoded == edits)
        #expect(apply(decoded, to: pack) == apply(edits, to: pack))

        // An empty object is a valid, empty overlay; unknown keys are ignored.
        let empty = try JSONDecoder().decode(Edits.self, from: Data(#"{"futureKey": 1}"#.utf8))
        #expect(empty.isEmpty)

        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["schema", "items", "bookings", "addedItems", "addedBookings", "deletedItemIds", "dayOrder"])
    }

    @Test func applyNeverChangesItsInputsAndIsDeterministic() throws {
        var edits = Edits()
        try edits.moveItem("i-sensoji", toDay: "d-0316", base: pack)
        try edits.addItem(flexible("own-a", 10), toDay: "d-0316", base: pack)
        try edits.addItem(flexible("own-b", 10), toDay: "d-0316", base: pack)
        let before = edits
        let first = apply(edits, to: pack)
        let second = apply(edits, to: pack)
        #expect(first == second)
        #expect(edits == before)
    }
}
