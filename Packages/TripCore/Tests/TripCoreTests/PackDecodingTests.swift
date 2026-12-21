import Foundation
import Testing
@testable import TripCore

@Suite struct PackDecodingTests {
    @Test func fixtureDecodesWithNoIssues() throws {
        let decoded = try decodePack(from: loadFixtureData())
        #expect(decoded.issues.isEmpty, "decoding issues: \(decoded.issues)")
        let validation = validate(decoded.pack)
        #expect(validation.isEmpty, "validation issues: \(validation)")

        let pack = decoded.pack
        #expect(pack.schema == 1)
        #expect(pack.name == "demo")
        #expect(pack.version == 1)
        #expect(pack.builtAt == ISO8601DateFormatter().date(from: "2027-02-20T09:00:00Z")!)
        #expect(pack.trip.days.count == 12)
        #expect(pack.items.count == 28)
        #expect(pack.bookings.count == 8)
        #expect(pack.places.count == 20)
        #expect(pack.legs.count == 2)
        #expect(pack.documents.count == 2)
    }

    @Test func fixtureCoversEveryFeature() throws {
        let pack = try loadFixture()
        let bookings = Dictionary(uniqueKeysWithValues: pack.bookings.map { ($0.id, $0) })

        // A two-leg outbound journey with a long layover in another zone, second leg waitlisted.
        guard case .flight(let first) = bookings["b-flight-out-1"]?.details,
              case .flight(let second) = bookings["b-flight-out-2"]?.details else {
            Issue.record("outbound flights missing")
            return
        }
        #expect(first.scheduledArrive.zone == "Asia/Singapore")
        let layoverHours = second.scheduledDepart.instant.timeIntervalSince(first.scheduledArrive.instant) / 3600
        #expect(layoverHours > 24)
        #expect(bookings["b-flight-out-2"]?.status == .waitlisted)
        #expect(bookings["b-flight-home"]?.status == .standby)

        // Three stays, one activity with a meeting time, one booked train.
        #expect(pack.bookings.filter { $0.type == .stay }.count == 3)
        guard case .activity(let activity) = bookings["b-activity-tsukiji"]?.details else {
            Issue.record("activity missing")
            return
        }
        #expect(activity.meetAt == t("2027-03-14T09:30"))
        #expect(activity.meetingPlaceId == "p-tsukiji")
        guard case .transport(let train) = bookings["b-train-kyoto"]?.details else {
            Issue.record("train missing")
            return
        }
        #expect(train.mode == .rail)

        // Flexible items across at least six days, one day with a single booking, one empty day.
        let items = Dictionary(uniqueKeysWithValues: pack.items.map { ($0.id, $0) })
        let daysWithFlexible = pack.trip.days.filter { day in
            day.itemIds.contains { !(items[$0]?.timing.isFixed ?? true) }
        }
        #expect(daysWithFlexible.count >= 6)
        #expect(pack.trip.days.first { $0.id == "d-0314" }?.itemIds == ["i-tsukiji-walk"])
        #expect(pack.trip.days.first { $0.id == "d-0316" }?.itemIds.isEmpty == true)

        // Places have coordinates; two stored legs carry full metro guidance.
        #expect(pack.places.allSatisfy { $0.lat != nil && $0.lon != nil })
        for leg in pack.legs {
            #expect(leg.source == .pack)
            #expect(leg.mode == .metro)
            #expect(Set(leg.steps.map(\.kind)).isSuperset(of: [.walk, .board, .ride, .transfer, .exit]))
            #expect(leg.steps.contains { $0.line != nil && $0.direction != nil && $0.platform != nil && $0.car != nil })
            #expect(leg.steps.contains { $0.kind == .exit && $0.exit != nil })
            #expect(leg.steps.compactMap(\.minutes).reduce(0, +) == leg.minutes)
        }
    }

    @Test func fixtureSurvivesAnEncodeDecodeRoundTrip() throws {
        let pack = try loadFixture()
        let encoded = try JSONEncoder().encode(pack)
        let again = try decodePack(from: encoded)
        #expect(again.issues.isEmpty)
        #expect(again.pack == pack)
    }

    static let brokenPack = #"""
    {
      "schema": 1, "name": "broken", "version": 7, "builtAt": "2027-01-01T00:00:00Z",
      "futureTopLevelField": {"anything": [1, 2, 3]},
      "trip": {
        "title": "Broken",
        "days": [
          {"id": "d1", "date": "2027-05-01", "city": "Tokyo", "zone": "Asia/Tokyo", "itemIds": ["good", "ferry", 42]},
          {"id": "d-bad-date", "date": "1 May", "city": "Tokyo", "zone": "Asia/Tokyo", "itemIds": []},
          {"id": "d2", "date": "2027-05-02", "city": "Tokyo", "zone": "Asia/Tokyo"}
        ]
      },
      "items": [
        {"id": "good", "kind": "plan", "title": "Good item", "futureField": true,
         "timing": {"flexible": {"minutes": 60}}},
        {"id": "no-title", "kind": "plan", "timing": {"flexible": {"minutes": 60}}},
        {"id": "bad-timing", "kind": "plan", "title": "Bad timing", "timing": {"window": {"from": "09:00"}}},
        {"id": "bad-time", "kind": "plan", "title": "Bad time",
         "timing": {"fixed": {"start": {"local": "3:00 PM", "zone": "Asia/Tokyo"}}}},
        17,
        {"id": "ferry", "kind": "ferry", "title": "A kind from the future",
         "timing": {"fixed": {"start": {"local": "2027-05-01T10:00", "zone": "Asia/Tokyo"}}}}
      ],
      "bookings": [
        {"id": "b-no-payload", "type": "flight", "provider": "Air", "status": "confirmed"},
        {"id": "b-cruise", "type": "cruise", "provider": "Sea", "status": "pending",
         "cruise": {"ship": "Unknown payloads are ignored"}},
        {"id": "b-train", "type": "transport", "provider": "Rail", "status": "confirmed",
         "transport": {"mode": "hovercraft"}}
      ],
      "places": [
        {"id": "p-ok", "name": "Fine", "lat": 35.0, "lon": 135.0, "zone": "Asia/Tokyo"},
        {"id": "p-bad", "name": "Bad latitude", "lat": "north", "lon": 135.0, "zone": "Asia/Tokyo"},
        {"id": "p-no-coords", "name": "No coordinates", "zone": "Asia/Tokyo", "lat": null}
      ],
      "legs": [
        {"id": "l1", "fromPlaceId": "p-ok", "toPlaceId": "p-no-coords", "mode": "gondola", "minutes": 9,
         "source": "pack",
         "steps": [
           {"kind": "walk", "text": "Fine"},
           {"kind": "ride"},
           {"kind": "teleport", "text": "A step kind from the future"}
         ]}
      ]
    }
    """#

    @Test func brokenPackReportsIssuesAndKeepsTheGoodItems() throws {
        // Must not throw: every problem is inside a collection.
        let decoded = try decodePack(from: Data(Self.brokenPack.utf8))
        let pack = decoded.pack

        // Good elements survive, in order.
        #expect(pack.trip.days.map(\.id) == ["d1", "d2"])
        #expect(pack.trip.days[0].itemIds == ["good", "ferry"])
        #expect(pack.trip.days[1].itemIds.isEmpty)  // missing collection decodes as empty
        #expect(pack.items.map(\.id) == ["good", "ferry"])
        #expect(pack.bookings.map(\.id) == ["b-cruise", "b-train"])
        #expect(pack.places.map(\.id) == ["p-ok", "p-no-coords"])
        #expect(pack.legs.count == 1)
        #expect(pack.legs[0].steps.count == 2)
        #expect(pack.documents.isEmpty)  // key absent
        #expect(pack.places[0].tips.isEmpty)

        // Unknown strings become .unknown instead of failing.
        #expect(pack.items[1].kind == .unknown("ferry"))
        #expect(pack.items[1].kind.isUnknown)
        #expect(pack.bookings[0].type == .unknown("cruise"))
        #expect(pack.bookings[0].status == .unknown)
        guard case .transport(let transport) = pack.bookings[1].details else {
            Issue.record("transport payload missing")
            return
        }
        #expect(transport.mode == .unknown("hovercraft"))
        #expect(pack.legs[0].mode == .unknown("gondola"))
        #expect(pack.legs[0].steps[1].kind == .unknown("teleport"))

        // Every dropped element is reported with where it was and, when readable, its id.
        let issues = decoded.issues
        #expect(issues.allSatisfy { $0.code == .malformedElement && $0.severity == .error })
        #expect(issues.containsErrors)
        let byPath = Dictionary(uniqueKeysWithValues: issues.map { ($0.path, $0) })
        #expect(Set(byPath.keys) == [
            "trip.days[0].itemIds[2]", "trip.days[1]",
            "items[1]", "items[2]", "items[3]", "items[4]",
            "bookings[0]", "places[1]", "legs[0].steps[1]",
        ])
        #expect(byPath["items[1]"]?.entityId == "no-title")
        #expect(byPath["items[1]"]?.message.contains("title") == true)
        #expect(byPath["items[2]"]?.entityId == "bad-timing")
        #expect(byPath["items[3]"]?.entityId == "bad-time")
        #expect(byPath["items[4]"]?.entityId == nil)
        #expect(byPath["bookings[0]"]?.entityId == "b-no-payload")
        #expect(byPath["bookings[0]"]?.message.contains("flight") == true)
        #expect(byPath["places[1]"]?.entityId == "p-bad")
        #expect(byPath["trip.days[1]"]?.entityId == "d-bad-date")

        // The surviving pack is internally consistent.
        #expect(validate(pack).filter { $0.severity == .error }.isEmpty)
    }

    @Test func plainJSONDecoderIsJustAsTolerant() throws {
        let pack = try JSONDecoder().decode(Pack.self, from: Data(Self.brokenPack.utf8))
        #expect(pack.items.map(\.id) == ["good", "ferry"])
    }

    @Test func collectionThatIsNotAnArrayDecodesAsEmptyWithAnIssue() throws {
        let json = #"{"schema":1,"name":"x","version":1,"builtAt":"2027-01-01T00:00:00Z","trip":{"title":"T","days":[]},"items":{"oops":true}}"#
        let decoded = try decodePack(from: Data(json.utf8))
        #expect(decoded.pack.items.isEmpty)
        #expect(decoded.issues.map(\.code) == [.malformedCollection])
        #expect(decoded.issues.first?.path == "items")
    }

    @Test func aPackWithNoPackInsideThrows() {
        #expect(throws: PackDecodingError.self) { try decodePack(from: Data("not json".utf8)) }
        #expect(throws: PackDecodingError.unsupportedSchema(2)) {
            try decodePack(from: Data(#"{"schema":2,"name":"x","version":1,"builtAt":"2027-01-01T00:00:00Z","trip":{"title":"T","days":[]}}"#.utf8))
        }
        do {
            _ = try decodePack(from: Data(#"{"schema":1,"version":1,"builtAt":"2027-01-01T00:00:00Z","trip":{"title":"T","days":[]}}"#.utf8))
            Issue.record("expected a throw for the missing name")
        } catch {
            guard case .invalidEnvelope(let detail) = error else {
                Issue.record("expected invalidEnvelope, got \(error)")
                return
            }
            #expect(detail.contains("name"))
        }
    }

    @Test func timingKeepsTheContractShape() throws {
        let fixedItem = fixed("f", "2027-05-01T10:00", "2027-05-01T11:00")
        let fixedJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fixedItem.timing)) as? [String: Any]
        let fixedBody = fixedJSON?["fixed"] as? [String: Any]
        #expect(fixedJSON?.keys.sorted() == ["fixed"])
        #expect((fixedBody?["start"] as? [String: String]) == ["local": "2027-05-01T10:00", "zone": "Asia/Tokyo"])
        #expect((fixedBody?["end"] as? [String: String]) == ["local": "2027-05-01T11:00", "zone": "Asia/Tokyo"])

        let flexibleJSON = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(Timing.flexible(minutes: 90, preferredStart: nil))) as? [String: Any]
        #expect(flexibleJSON?.keys.sorted() == ["flexible"])
        #expect((flexibleJSON?["flexible"] as? [String: Any])?["minutes"] as? Int == 90)
        #expect((flexibleJSON?["flexible"] as? [String: Any])?["preferredStart"] == nil)
    }

    @Test func bookingPayloadSitsUnderTheKeyNamedByItsType() throws {
        let booking = flightBooking("b", status: .waitlisted, depart: "2027-05-01T10:00", arrive: "2027-05-01T12:00")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(booking)) as? [String: Any]
        #expect(json?["type"] as? String == "flight")
        #expect(json?["status"] as? String == "waitlisted")
        #expect((json?["flight"] as? [String: Any])?["number"] as? String == "TA 1")
        #expect(json?["stay"] == nil)
        #expect(try JSONDecoder().decode(Booking.self, from: JSONEncoder().encode(booking)) == booking)
    }
}
