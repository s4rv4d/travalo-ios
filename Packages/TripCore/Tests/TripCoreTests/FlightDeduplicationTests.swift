import Foundation
import Testing
@testable import TripCore

@Suite struct FlightDeduplicationTests {
    func flight(
        _ id: String, _ number: String, fromIata: String = "DOH", fromCity: String = "Doha",
        depart: String = "2030-11-20T23:30", reference: String? = nil, seat: String? = nil,
        documents: [String] = [], review: BookingReview? = nil
    ) -> Booking {
        Booking(id: id, provider: "Test Air", status: .confirmed, reference: reference, documentIds: documents,
                details: .flight(FlightDetails(
                    number: number, from: Airport(iata: fromIata, city: fromCity), to: Airport(iata: "NRT", city: "Tokyo"),
                    scheduledDepart: t(depart, "Asia/Qatar"), scheduledArrive: t("2030-11-21T17:30"), seat: seat)),
                review: review)
    }

    func item(_ id: String, booking: String) -> AddedItem {
        AddedItem(item: PlanItem(
            id: id, kind: .flight, title: id, bookingId: booking,
            timing: .fixed(start: t("2030-11-20T23:30", "Asia/Qatar"), end: t("2030-11-21T17:30"))), dayId: "d1")
    }

    func trip(_ edits: Edits, documents: [Document] = []) -> (Pack, Edits) {
        let days = [Day(id: "d1", date: date("2030-11-20"), city: "Doha", zone: "Asia/Qatar"),
                    Day(id: "d2", date: date("2030-11-21"), city: "Tokyo", zone: "Asia/Tokyo")]
        return (makePack(days: days, items: [], documents: documents), edits)
    }

    @Test func keyIgnoresLeadingZerosSpacesAndCase() {
        #expect(FlightDeduplication.key(for: flight("a", "EK 0418")) == FlightDeduplication.key(for: flight("b", "ek418")))
        #expect(FlightDeduplication.key(for: flight("a", "EK 418")) != FlightDeduplication.key(for: flight("b", "EK 419")))
        #expect(FlightDeduplication.key(for: flight("a", "EK 418")) != FlightDeduplication.key(for: flight("b", "EK 418", depart: "2030-12-07T23:30")))
        #expect(FlightDeduplication.key(for: stayBooking("s", checkIn: "2030-11-21T15:00", checkOut: "2030-11-22T10:00")) == nil)
    }

    @Test func mergesTheRicherCopyAndFillsGaps() throws {
        var edits = Edits()
        edits.addedBookings = [
            flight("bk-a", "EK 0418", fromIata: "", fromCity: "Doha", reference: "REF1", documents: ["doc-a"]),
            flight("bk-b", "EK418", seat: "12A", documents: ["doc-b"]),
        ]
        edits.addedItems = [item("it-a", booking: "bk-a"), item("it-b", booking: "bk-b")]
        edits.dayOrder["d1"] = ["it-a", "it-b"]
        let (pack, _) = trip(edits, documents: [Document(id: "doc-b", kind: .pdf, title: "Ticket", file: "b.pdf", bookingId: "bk-b")])
        let outcome = try #require(FlightDeduplication.run(pack: pack, edits: edits))

        // bk-b has an airport code, a seat, so it is the richer one; it keeps its own number.
        #expect(outcome.merged == ["bk-a": "bk-b"])
        #expect(outcome.edits.addedBookings.map(\.id) == ["bk-b"])
        guard case .flight(let f) = outcome.edits.addedBookings[0].details else { Issue.record("not a flight"); return }
        #expect(f.seat == "12A")
        #expect(outcome.edits.addedBookings[0].reference == "REF1")
        #expect(Set(outcome.edits.addedBookings[0].documentIds) == ["doc-a", "doc-b"])
        #expect(outcome.edits.addedItems.map(\.item.id) == ["it-b"])
        #expect(outcome.edits.dayOrder["d1"] == ["it-b"])
        #expect(outcome.editsChanged)
    }

    @Test func idempotent() throws {
        var edits = Edits()
        edits.addedBookings = [flight("bk-a", "EK 0418"), flight("bk-b", "EK418")]
        edits.addedItems = [item("it-a", booking: "bk-a"), item("it-b", booking: "bk-b")]
        let (pack, _) = trip(edits)
        let once = try #require(FlightDeduplication.run(pack: pack, edits: edits))
        #expect(FlightDeduplication.run(pack: once.pack, edits: once.edits) == nil)
    }

    @Test func twoDevicesGetTheSameResult() throws {
        var edits = Edits()
        edits.addedBookings = [flight("bk-a", "EK 0418"), flight("bk-b", "EK418", seat: "1A")]
        edits.addedItems = [item("it-a", booking: "bk-a"), item("it-b", booking: "bk-b")]
        var reversed = edits
        reversed.addedBookings.reverse()
        reversed.addedItems.reverse()
        let (pack, _) = trip(edits)
        let a = try #require(FlightDeduplication.run(pack: pack, edits: edits))
        let b = try #require(FlightDeduplication.run(pack: pack, edits: reversed))
        #expect(a.edits.addedBookings == b.edits.addedBookings)
        #expect(a.edits.addedItems.map(\.item.id) == b.edits.addedItems.map(\.item.id))
    }

    @Test func repointsDocumentsJourneyStatusAndNotes() throws {
        var edits = Edits()
        edits.addedBookings = [flight("bk-a", "EK 0418", seat: "1A"), flight("bk-b", "EK418")]
        var itemA = item("it-a", booking: "bk-a")
        var itemB = item("it-b", booking: "bk-b")
        itemB.item.notes = "Window seat please"
        itemA.item.notes = nil
        edits.addedItems = [itemA, itemB]
        let journey = Journey(
            origin: JourneyStop(name: "Home"), destination: JourneyStop(name: "Airport"),
            legs: [JourneyLeg(id: "l1", kind: .walk, status: .done)])
        edits.journeys["it-b"] = journey
        edits.stepStatuses["it-b"] = .done
        edits.stepStatuses[LandingRow.itemId(forBooking: "bk-b")] = .done
        edits.dayOrder["d1"] = ["it-b", "it-a"]
        let (pack, _) = trip(edits, documents: [Document(id: "doc-b", kind: .pdf, title: "T", file: "b.pdf", bookingId: "bk-b")])
        let outcome = try #require(FlightDeduplication.run(pack: pack, edits: edits))

        #expect(outcome.merged == ["bk-b": "bk-a"])
        #expect(outcome.pack.documents[0].bookingId == "bk-a")
        #expect(outcome.edits.journeys["it-a"] == journey)
        #expect(outcome.edits.journeys["it-b"] == nil)
        #expect(outcome.edits.stepStatuses["it-a"] == JourneyLegStatus.done)
        #expect(outcome.edits.stepStatuses["it-b"] == nil)
        #expect(outcome.edits.stepStatuses[LandingRow.itemId(forBooking: "bk-a")] == JourneyLegStatus.done)
        #expect(outcome.edits.stepStatuses[LandingRow.itemId(forBooking: "bk-b")] == nil)
        #expect(outcome.edits.addedItems.first?.item.notes == "Window seat please")
        #expect(outcome.edits.dayOrder["d1"] == ["it-a"])
    }

    @Test func keepsTheSurvivorsOwnJourneyAndStatus() throws {
        var edits = Edits()
        edits.addedBookings = [flight("bk-a", "EK 0418", seat: "1A"), flight("bk-b", "EK418")]
        edits.addedItems = [item("it-a", booking: "bk-a"), item("it-b", booking: "bk-b")]
        let own = Journey(origin: JourneyStop(name: "Home"), destination: JourneyStop(name: "Airport"),
                          legs: [JourneyLeg(id: "x", kind: .walk, source: .owner)])
        let other = Journey(origin: JourneyStop(name: "Home"), destination: JourneyStop(name: "Airport"), legs: [])
        edits.journeys["it-a"] = own
        edits.journeys["it-b"] = other
        edits.stepStatuses["it-a"] = .active
        edits.stepStatuses["it-b"] = .done
        let (pack, _) = trip(edits)
        let outcome = try #require(FlightDeduplication.run(pack: pack, edits: edits))
        #expect(outcome.edits.journeys["it-a"] == own)
        #expect(outcome.edits.stepStatuses["it-a"] == JourneyLegStatus.active)
    }

    @Test func differentDaysNumbersOrAirportsAreNotMerged() {
        var edits = Edits()
        edits.addedBookings = [
            flight("bk-a", "EK 418"),
            flight("bk-b", "EK 418", depart: "2030-12-07T23:30"),
            flight("bk-c", "EK 419"),
            flight("bk-d", "EK 418", fromIata: "DXB", fromCity: "Dubai"),
        ]
        let (pack, _) = trip(edits)
        let outcome = FlightDeduplication.run(pack: pack, edits: edits)
        // bk-d has a different departure airport than bk-a: not the same flight.
        #expect(outcome == nil)
    }

    @Test func cancelledBookingsAreLeftAlone() {
        var edits = Edits()
        var cancelled = flight("bk-b", "EK418")
        cancelled.status = .cancelled
        edits.addedBookings = [flight("bk-a", "EK 0418"), cancelled]
        let (pack, _) = trip(edits)
        #expect(FlightDeduplication.run(pack: pack, edits: edits) == nil)
    }

    @Test func aPackFlightSurvivesAndOwnerCopyIsDropped() throws {
        let packFlight = flight("pk-1", "EK 0418")
        var edits = Edits()
        edits.addedBookings = [flight("bk-b", "EK418", seat: "9C")]
        edits.addedItems = [item("it-b", booking: "bk-b")]
        var (pack, _) = trip(edits)
        pack.bookings = [packFlight]
        pack.items = [PlanItem(id: "pi-1", kind: .flight, title: "pk", bookingId: "pk-1",
                               timing: .fixed(start: t("2030-11-20T23:30", "Asia/Qatar"), end: nil))]
        let outcome = try #require(FlightDeduplication.run(pack: pack, edits: edits))
        #expect(outcome.merged == ["bk-b": "pk-1"])
        #expect(outcome.pack.bookings == [packFlight])
        #expect(outcome.edits.addedBookings.isEmpty)
        #expect(outcome.edits.addedItems.isEmpty)
    }

    @Test func aBookingWithoutAPendingCheckIsPreferred() throws {
        let review = BookingReview(fields: [.init(key: "scheduledDepart", label: "Departs")])
        var edits = Edits()
        edits.addedBookings = [
            flight("bk-a", "EK 0418", reference: "R", seat: "1A", review: review),
            flight("bk-b", "EK418"),
        ]
        let (pack, _) = trip(edits)
        let outcome = try #require(FlightDeduplication.run(pack: pack, edits: edits))
        #expect(outcome.merged == ["bk-a": "bk-b"])
        guard case .flight(let f) = outcome.edits.addedBookings[0].details else { return }
        // It took the reviewed copy's values, so it carries the marker for them.
        #expect(f.seat == "1A")
        #expect(outcome.edits.addedBookings[0].review?.field("scheduledDepart") != nil)
    }

    @Test func steps() throws {
        var edits = Edits()
        var a = flight("bk-a", "EK 0418", seat: "1A")
        a.steps = [BookingStep(time: t("2030-11-20T20:00", "Asia/Qatar"), title: "Check in")]
        var b = flight("bk-b", "EK418")
        b.steps = [BookingStep(time: t("2030-11-21T18:00"), title: "Meet driver")]
        edits.addedBookings = [a, b]
        let (pack, _) = trip(edits)
        let outcome = try #require(FlightDeduplication.run(pack: pack, edits: edits))
        #expect(outcome.edits.addedBookings[0].steps.map(\.title).sorted() == ["Check in", "Meet driver"])
    }
}
