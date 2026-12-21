import Foundation
import Testing
@testable import TripCore

@Suite struct ValidationTests {
    @Test func catchesEveryKindOfBrokenReference() {
        let days = [
            Day(id: "d1", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo", itemIds: ["a", "ghost-item"]),
            Day(id: "d2", date: date("2027-05-02"), city: "X", zone: "Asia/Tokyo", itemIds: ["b"]),
        ]
        let items = [
            flexible("a", 30, place: "ghost-place"),
            PlanItem(id: "b", kind: .flight, title: "b", bookingId: "ghost-booking", timing: .flexible(minutes: 10, preferredStart: nil)),
        ]
        let bookings = [
            Booking(
                id: "act", provider: "P", status: .confirmed, documentIds: ["ghost-doc"],
                details: .activity(ActivityDetails(meetAt: t("2027-05-01T09:00"), meetingPlaceId: "ghost-meet"))),
            Booking(
                id: "train", provider: "P", status: .confirmed,
                details: .transport(TransportDetails(mode: .rail, fromPlaceId: "ghost-from", toPlaceId: "ghost-to"))),
        ]
        let legs = [TransitLeg(id: "l", fromPlaceId: "A", toPlaceId: "ghost-leg-end", mode: .walk, minutes: 5)]
        let documents = [Document(id: "doc", kind: .pdf, title: "D", file: "d.pdf", bookingId: "ghost-doc-booking")]
        let pack = makePack(days: days, items: items, bookings: bookings, legs: legs, documents: documents)

        let issues = validate(pack)
        let missing = issues.filter { $0.code == .missingReference }
        #expect(missing.allSatisfy { $0.severity == .error })
        let paths = Set(missing.map(\.path))
        #expect(paths == [
            "trip.days[0].itemIds[1]",
            "items[0].placeId",
            "items[1].bookingId",
            "bookings[0].documentIds[0]",
            "bookings[0].activity.meetingPlaceId",
            "bookings[1].transport.fromPlaceId",
            "bookings[1].transport.toPlaceId",
            "legs[0].toPlaceId",
            "documents[0].bookingId",
        ])
        #expect(missing.first { $0.path == "items[0].placeId" }?.entityId == "a")
        #expect(issues.containsErrors)
    }

    @Test func catchesDuplicateIds() {
        let day = Day(id: "d1", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo", itemIds: ["a"])
        let pack = makePack(
            days: [day, Day(id: "d1", date: date("2027-05-02"), city: "X", zone: "Asia/Tokyo")],
            items: [flexible("a", 30), flexible("a", 45)],
            places: [testPlaces[0], testPlaces[0]])
        let duplicates = validate(pack).filter { $0.code == .duplicateId }
        #expect(Set(duplicates.map(\.path)) == ["trip.days[1]", "items[1]", "places[1]"])
        #expect(duplicates.allSatisfy { $0.severity == .error })
    }

    @Test func catchesDaysOutOfOrderAndRepeatedDates() {
        let pack = makePack(
            days: [
                Day(id: "d1", date: date("2027-05-02"), city: "X", zone: "Asia/Tokyo"),
                Day(id: "d2", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo"),
                Day(id: "d3", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo"),
            ],
            items: [])
        let issues = validate(pack).filter { $0.code == .daysNotOrdered }
        #expect(issues.map(\.entityId) == ["d2", "d3"])
    }

    @Test func catchesAnItemListedTwiceAndAnItemListedNowhere() {
        let pack = makePack(
            days: [
                Day(id: "d1", date: date("2027-05-01"), city: "X", zone: "Asia/Tokyo", itemIds: ["a"]),
                Day(id: "d2", date: date("2027-05-02"), city: "X", zone: "Asia/Tokyo", itemIds: ["a"]),
            ],
            items: [flexible("a", 30), flexible("orphan", 30)])
        let issues = validate(pack)
        #expect(issues.first { $0.code == .itemInMultipleDays }?.severity == .error)
        #expect(issues.first { $0.code == .itemNotInAnyDay }?.entityId == "orphan")
        #expect(issues.first { $0.code == .itemNotInAnyDay }?.severity == .warning)
    }

    @Test func catchesUnknownZonesAndBookingTimeMismatches() {
        let booking = stayBooking("s", checkIn: "2027-05-01T15:00", checkOut: "2027-05-03T11:00")
        let pack = makePack(
            days: [Day(id: "d1", date: date("2027-05-01"), city: "X", zone: "Not/AZone", itemIds: ["in", "odd"])],
            items: [
                fixed("in", "2027-05-01T15:00", booking: "s", kind: .stay),
                fixed("odd", "2027-05-01T16:30", booking: "s", kind: .stay),
            ],
            bookings: [booking])
        let issues = validate(pack)
        #expect(issues.first { $0.code == .invalidZone }?.path == "trip.days[0].zone")
        let mismatch = issues.filter { $0.code == .bookingTimeMismatch }
        #expect(mismatch.map(\.entityId) == ["odd"])
        #expect(mismatch.first?.severity == .warning)
    }
}

@Suite struct SchemaTests {
    func validator() throws -> SchemaValidator {
        try SchemaValidator(data: Data(contentsOf: RepoFiles.schema))
    }

    func fixtureObject() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: loadFixtureData()) as? [String: Any])
    }

    @Test func schemaDeclaresDraft2020_12() throws {
        #expect(try validator().root["$schema"] as? String == "https://json-schema.org/draft/2020-12/schema")
    }

    @Test func fixtureValidatesAgainstTheSchema() throws {
        let errors = try validator().validate(try fixtureObject())
        #expect(errors.isEmpty, "schema errors: \(errors)")
    }

    @Test func whatTheEncoderWritesValidatesAgainstTheSchema() throws {
        // The schema must match the encoder exactly, not only the hand-written fixture.
        let encoded = try JSONEncoder().encode(try loadFixture())
        let errors = try validator().validate(try JSONSerialization.jsonObject(with: encoded))
        #expect(errors.isEmpty, "schema errors: \(errors)")
    }

    @Test func unknownFieldsAreAllowedEverywhere() throws {
        var object = try fixtureObject()
        object["futureField"] = ["nested": true]
        var items = try #require(object["items"] as? [[String: Any]])
        items[0]["somethingNew"] = 1
        object["items"] = items
        #expect(try validator().validate(object).isEmpty)
    }

    @Test func requiredFieldsAreStrict() throws {
        let schema = try validator()

        var noName = try fixtureObject()
        noName["name"] = nil
        #expect(schema.validate(noName).contains { $0.contains("'name'") })

        var items = try #require(try fixtureObject()["items"] as? [[String: Any]])
        items[0]["title"] = nil
        var noTitle = try fixtureObject()
        noTitle["items"] = items
        #expect(schema.validate(noTitle).contains { $0.contains("$.items[0]") && $0.contains("'title'") })

        // A flight booking without its flight payload.
        var bookings = try #require(try fixtureObject()["bookings"] as? [[String: Any]])
        bookings[0]["flight"] = nil
        var noPayload = try fixtureObject()
        noPayload["bookings"] = bookings
        #expect(schema.validate(noPayload).contains { $0.contains("$.bookings[0]") && $0.contains("'flight'") })

        // Timing must be exactly one of fixed or flexible.
        items = try #require(try fixtureObject()["items"] as? [[String: Any]])
        items[0]["timing"] = ["window": ["from": "09:00"]]
        var badTiming = try fixtureObject()
        badTiming["items"] = items
        #expect(schema.validate(badTiming).contains { $0.contains("$.items[0].timing") })

        // A local time in the wrong format.
        items = try #require(try fixtureObject()["items"] as? [[String: Any]])
        items[1]["timing"] = ["fixed": ["start": ["local": "3:00 PM", "zone": "Asia/Tokyo"]]]
        var badTime = try fixtureObject()
        badTime["items"] = items
        #expect(!schema.validate(badTime).isEmpty)

        var wrongSchema = try fixtureObject()
        wrongSchema["schema"] = 2
        #expect(schema.validate(wrongSchema).contains { $0.contains("$.schema") })
    }
}
