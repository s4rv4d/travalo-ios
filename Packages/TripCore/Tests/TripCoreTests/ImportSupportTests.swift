import Foundation
import Testing
@testable import TripCore

@Suite struct StayNamingTests {
    let longTitle = "Quiet room with fast Wi-Fi, a short walk to the station and many cafes"

    @Test func shortNameUsesWardFromRomajiAddress() {
        let name = StayNaming.displayName(
            title: longTitle, provider: "Airbnb", address: "2-14-5 Example-cho, Shibuya City, Tokyo 150-0000, Japan")
        #expect(name == "Airbnb · Shibuya")
    }

    @Test func shortNameUsesNeighbourhoodAfterBlockNumbers() {
        let name = StayNaming.displayName(title: longTitle, provider: "Airbnb", address: "1-2-3 Shibuya, Tokyo")
        #expect(name == "Airbnb · Shibuya")
    }

    @Test func shortNameUsesCityWhenThatIsAllThereIs() {
        #expect(StayNaming.displayName(title: longTitle, provider: "Airbnb", address: "Osaka, Japan") == "Airbnb · Osaka")
    }

    @Test func fallsBackToTitlePrefixWithoutAddress() {
        let name = StayNaming.displayName(title: longTitle, provider: "Airbnb", address: "")
        #expect(name.hasPrefix(String(longTitle.prefix(32))))
        #expect(name.count <= 33)
    }

    @Test func shortRealNamesAreKept() {
        #expect(StayNaming.displayName(title: "Hotel Sakura Shibuya", provider: "Booking", address: "1 Road, Tokyo") == "Hotel Sakura Shibuya")
    }

    @Test func providerThatIsTheTitleBecomesStay() {
        let name = StayNaming.displayName(title: longTitle, provider: longTitle, address: "Osaka")
        #expect(name == "Stay · Osaka")
    }
}

@Suite struct CityZoneTests {
    @Test func knownCities() {
        #expect(CityZones.zone(forCity: "Doha") == "Asia/Qatar")
        #expect(CityZones.zone(forCity: " Tokyo (Haneda)") == "Asia/Tokyo")
        #expect(CityZones.zone(forCity: "Bengaluru") == "Asia/Kolkata")
        #expect(CityZones.zone(forCity: "Hong Kong") == "Asia/Hong_Kong")
        #expect(CityZones.zone(forCity: "London") == "Europe/London")
        #expect(CityZones.zone(forCity: "Nowhere") == nil)
    }
}

@Suite struct ItineraryFoldingTests {
    func activity(_ id: String = "bk-a") -> Booking {
        Booking(id: id, provider: "Tour", status: .confirmed,
                details: .activity(ActivityDetails(meetAt: t("2026-11-24T06:45"), endsAt: t("2026-11-24T20:00"))))
    }

    @Test func entriesInsideTheSpanFold() {
        let entries = [
            ItineraryEntry(title: "Meet", time: t("2026-11-24T06:45")),
            ItineraryEntry(title: "Depart", time: t("2026-11-24T07:00")),
            ItineraryEntry(title: "Arrive back", time: t("2026-11-24T20:00")),
            ItineraryEntry(title: "Late dinner", time: t("2026-11-24T21:30")),
            ItineraryEntry(title: "Lunch", time: nil),
            ItineraryEntry(title: "Other day", time: t("2026-11-25T08:00")),
        ]
        let result = ItineraryFolding.fold(entries, into: [activity()])
        #expect(result.steps["bk-a"]?.map(\.title) == ["Meet", "Depart", "Arrive back"])
        #expect(result.rest.map(\.title) == ["Late dinner", "Lunch", "Other day"])
    }

    @Test func activityWithoutEndOnlyMatchesMeetingTime() {
        let booking = Booking(id: "x", provider: "T", status: .confirmed,
                              details: .activity(ActivityDetails(meetAt: t("2026-11-24T18:30"))))
        #expect(ItineraryFolding.belongs(t("2026-11-24T18:30"), to: booking))
        #expect(!ItineraryFolding.belongs(t("2026-11-24T19:00"), to: booking))
    }

    @Test func staysNeverFold() {
        let stay = stayBooking("s", checkIn: "2026-11-21T15:00", checkOut: "2026-11-24T11:00")
        #expect(!ItineraryFolding.belongs(t("2026-11-22T10:00"), to: stay))
    }

    @Test func stepsRoundTripAndOldJSONStillDecodes() throws {
        let booking = activity().addingSteps([BookingStep(time: t("2026-11-24T07:00"), title: "Depart", place: "Station")])
        let data = try JSONEncoder().encode(booking)
        #expect(try JSONDecoder().decode(Booking.self, from: data).steps.count == 1)
        let plain = try JSONEncoder().encode(activity())
        #expect(!String(decoding: plain, as: UTF8.self).contains("steps"))
        #expect(try JSONDecoder().decode(Booking.self, from: plain).steps.isEmpty)
    }

    @Test func cityOnlyAirportShowsCity() {
        #expect(Airport(iata: "", city: "Doha").label == "Doha")
        #expect(Airport(iata: "DOH", city: "Doha").label == "DOH")
    }
}

@Suite struct ImportedEditsTests {
    let day = Day(id: "d-2026-11-24", date: date("2026-11-24"), city: "Tokyo", zone: "Asia/Tokyo")

    func pack() -> Pack { makePack(days: [day], items: []) }

    @Test func renameStayKeepsPrintedTitleAndRetitlesItems() throws {
        let pack = pack()
        var edits = Edits()
        let stay = Booking(id: "bk-s", provider: "Airbnb", status: .confirmed, details: .stay(StayDetails(
            name: "Airbnb · Shibuya", address: "x", checkIn: t("2026-11-24T15:00"), checkOut: t("2026-11-24T23:00"))))
        try edits.addBooking(stay, base: pack)
        try edits.addItem(PlanItem(id: "owner-1", kind: .stay, title: "Check in · Airbnb · Shibuya", bookingId: "bk-s",
                                   timing: .fixed(start: t("2026-11-24T15:00"), end: nil)), toDay: day.id, base: pack)
        try edits.renameStay("Mum's flat", ofBooking: "bk-s")
        guard case .stay(let renamed) = edits.addedBookings[0].details else { Issue.record("not a stay"); return }
        #expect(renamed.name == "Mum's flat")
        #expect(renamed.listingTitle == "Airbnb · Shibuya")
        #expect(edits.addedItems[0].item.title == "Check in · Mum's flat")
    }

    @Test func migrationShortensStayAndFoldsOldItineraryItems() throws {
        let pack = pack()
        var edits = Edits()
        let long = "Quiet room with fast Wi-Fi, a short walk to the station and many cafes"
        try edits.addBooking(Booking(id: "bk-s", provider: "Airbnb", status: .confirmed, details: .stay(StayDetails(
            name: long, address: "1-2-3 Shibuya, Tokyo", checkIn: t("2026-11-23T15:00"), checkOut: t("2026-11-25T11:00")))), base: pack)
        try edits.addItem(PlanItem(id: "owner-in", kind: .stay, title: "Check in: " + long, bookingId: "bk-s",
                                   timing: .fixed(start: t("2026-11-23T15:00"), end: nil)), toDay: "d-2026-11-24", base: pack)
        try edits.addBooking(Booking(id: "bk-a", provider: "Tour", status: .confirmed, details: .activity(ActivityDetails(
            meetAt: t("2026-11-24T06:45"), endsAt: t("2026-11-24T20:00")))), base: pack)
        for (index, time) in ["06:45", "07:00", "20:00"].enumerated() {
            try edits.addItem(PlanItem(id: "owner-\(index)", kind: .plan, title: "Step \(index)",
                                       timing: .flexible(minutes: 60, preferredStart: t("2026-11-24T\(time)"))),
                              toDay: "d-2026-11-24", base: pack)
        }
        try edits.addItem(PlanItem(id: "owner-keep", kind: .plan, title: "Dinner",
                                   timing: .flexible(minutes: 60, preferredStart: t("2026-11-24T21:00"))),
                          toDay: "d-2026-11-24", base: pack)

        let changed = edits.migrateImported(base: pack)
        #expect(changed)
        guard case .stay(let stay) = edits.addedBookings[0].details else { Issue.record("not a stay"); return }
        #expect(stay.name == "Airbnb · Shibuya")
        #expect(stay.listingTitle == long)
        #expect(edits.addedItems.first { $0.item.id == "owner-in" }?.item.title == "Check in · Airbnb · Shibuya")
        #expect(edits.addedBookings[1].steps.map(\.title) == ["Step 0", "Step 1", "Step 2"])
        #expect(edits.addedItems.map(\.item.id).sorted() == ["owner-in", "owner-keep"])
        let trip = apply(edits, to: pack)
        #expect(trip.day(id: "d-2026-11-24")?.itemIds.contains("owner-0") == false)
        let again = edits.migrateImported(base: pack)
        #expect(!again)
    }

    /// A timed imported item that stays an item keeps its time on the schedule.
    @Test func fixedItemWithoutBookingKeepsItsTime() throws {
        let pack = pack()
        var edits = Edits()
        try edits.addItem(PlanItem(id: "owner-a", kind: .plan, title: "Late dinner",
                                   timing: .fixed(start: t("2026-11-24T21:00"), end: nil)), toDay: day.id, base: pack)
        try edits.addItem(PlanItem(id: "owner-b", kind: .plan, title: "Untimed",
                                   timing: .flexible(minutes: 60, preferredStart: nil)), toDay: day.id, base: pack)
        let trip = apply(edits, to: pack)
        let plan = schedule(trip.day(id: day.id)!, in: trip)
        #expect(plan.entries.first { $0.item.id == "owner-a" }?.start.timeText == "9:00 PM")
    }
}
