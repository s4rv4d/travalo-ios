import Foundation
import Testing
@testable import TripCore

@Suite struct DuplicateBookingTests {
    @Test func flightNumbersNormalise() {
        #expect(DuplicateBookings.normalizedFlightNumber("EA 108") == "EA108")
        #expect(DuplicateBookings.normalizedFlightNumber("ea0108") == "EA108")
        #expect(DuplicateBookings.normalizedFlightNumber("EA-0108") == "EA108")
        #expect(DuplicateBookings.normalizedFlightNumber(" jl 005 ") == "JL5")
        #expect(DuplicateBookings.normalizedFlightNumber("6E 0123") == "6E123")
        #expect(DuplicateBookings.normalizedFlightNumber("6E0123") == "6E123")
        #expect(DuplicateBookings.normalizedFlightNumber("QR 0") == "QR0")
        #expect(DuplicateBookings.normalizedFlightNumber("U2 0123") == "U2123")
    }

    func flight(_ id: String, _ number: String, _ depart: String, reference: String? = nil) -> Booking {
        Booking(id: id, provider: "Test Air", status: .confirmed, reference: reference,
                details: .flight(FlightDetails(
                    number: number, from: Airport(iata: "DOH", city: "Doha"), to: Airport(iata: "HND", city: "Tokyo"),
                    scheduledDepart: t(depart, "Asia/Qatar"), scheduledArrive: t("2030-11-21T17:00"))))
    }

    @Test func aFlightRepeatsByNumberAndDate() {
        let existing = [flight("bk-1", "EK 0416", "2030-11-21T01:20")]
        #expect(DuplicateBookings.existing(matching: flight("new", "ek416", "2030-11-21T01:25"), in: existing)?.id == "bk-1")
        // Same number on another day is another flight; the same reference is not enough for flights.
        #expect(DuplicateBookings.existing(matching: flight("new", "EK416", "2030-12-07T01:20"), in: existing) == nil)
        let returnLeg = flight("new", "EK 417", "2030-12-07T20:00", reference: "ABC123")
        #expect(DuplicateBookings.existing(matching: returnLeg, in: [flight("bk-1", "EK 416", "2030-11-21T01:20", reference: "ABC123")]) == nil)
    }

    @Test func staysRepeatByReferenceOrNameAndCheckIn() {
        let stay = Booking(id: "bk-s", provider: "Rooms", status: .confirmed, reference: "HX 9",
                           details: .stay(StayDetails(name: "Flat A", address: "", checkIn: t("2030-11-21T15:00"), checkOut: t("2030-11-26T11:00"))))
        var byReference = stay; byReference.id = "n1"
        if case .stay(var details) = byReference.details { details.name = "Other name"; byReference.details = .stay(details) }
        byReference.reference = "hx9"
        #expect(DuplicateBookings.existing(matching: byReference, in: [stay])?.id == "bk-s")
        var byName = stay; byName.id = "n2"; byName.reference = nil
        #expect(DuplicateBookings.existing(matching: byName, in: [stay])?.id == "bk-s")
        var otherStay = byName
        if case .stay(var details) = otherStay.details { details.checkIn = t("2030-11-27T15:00"); otherStay.details = .stay(details) }
        #expect(DuplicateBookings.existing(matching: otherStay, in: [stay]) == nil)
    }

    @Test func activitiesRepeatByProviderAndMeetingTime() {
        let tour = Booking(id: "bk-a", provider: "Example Tours", status: .confirmed,
                           details: .activity(ActivityDetails(meetAt: t("2030-11-24T06:45"))))
        var again = tour; again.id = "n"; again.provider = "example tours"
        #expect(DuplicateBookings.existing(matching: again, in: [tour])?.id == "bk-a")
        again.details = .activity(ActivityDetails(meetAt: t("2030-11-25T06:45")))
        #expect(DuplicateBookings.existing(matching: again, in: [tour]) == nil)
    }

    @Test func transportRepeatsByReferenceOnTheSameDay() {
        let train = Booking(id: "bk-t", provider: "JR", status: .confirmed, reference: "T-1",
                            details: .transport(TransportDetails(mode: .rail, depart: t("2030-12-04T13:00"))))
        var again = train; again.id = "n"; again.details = .transport(TransportDetails(mode: .rail))
        #expect(DuplicateBookings.existing(matching: again, in: [train])?.id == "bk-t")
        var noReference = again; noReference.reference = nil
        #expect(DuplicateBookings.existing(matching: noReference, in: [train]) == nil)
    }
}

@Suite struct BookingReviewTests {
    let review = BookingReview(fields: [.init(key: "scheduledDepart", label: "Departs", reason: "zone_unknown", snippet: "21 Nov 01:20")],
                               documentId: "doc-1")

    @Test func reviewRoundTripsOnTheBookingAndIsAbsentWhenNil() throws {
        var booking = Booking(id: "bk", provider: "P", status: .confirmed,
                              details: .transport(TransportDetails(mode: .rail)))
        let plain = String(data: try JSONEncoder().encode(booking), encoding: .utf8) ?? ""
        #expect(!plain.contains("review"))
        booking.review = review
        let decoded = try JSONDecoder().decode(Booking.self, from: JSONEncoder().encode(booking))
        #expect(decoded.review == review)
        // A broken review never stops the booking from loading.
        let json = #"{"id":"bk","type":"transport","provider":"P","status":"confirmed","documentIds":[],"transport":{"mode":"rail"},"review":{"fields":"nope"}}"#
        #expect(try JSONDecoder().decode(Booking.self, from: Data(json.utf8)).review == nil)
    }

    func trip() throws -> (Pack, Edits) {
        let day = Day(id: "d1", date: date("2030-12-04"), city: "Kyoto", zone: "Asia/Tokyo")
        let pack = makePack(days: [day], items: [], places: [])
        var edits = Edits()
        try edits.addBooking(Booking(id: "bk-t", provider: "JR", status: .confirmed,
                                     details: .transport(TransportDetails(mode: .rail)), review: review), base: pack)
        try edits.addItem(PlanItem(id: "owner-t", kind: .transport, title: "Train", bookingId: "bk-t",
                                   timing: UntimedPlans.timing, timeNotSet: true), toDay: "d1", base: pack)
        try edits.addItem(flexible("owner-lunch", 60), toDay: "d1", base: pack)
        edits.stepStatuses["owner-t"] = .done
        return (pack, edits)
    }

    @Test func bookingsNeedingCheckAndClearing() throws {
        var (pack, edits) = try trip()
        #expect(apply(edits, to: pack).bookingsNeedingCheck.map(\.id) == ["bk-t"])
        try edits.setReview(BookingReview(fields: []), ofBooking: "bk-t")
        #expect(apply(edits, to: pack).bookingsNeedingCheck.isEmpty)
        #expect(throws: EditError.bookingNotFound("nope")) { try edits.setReview(review, ofBooking: "nope") }
        _ = pack
    }

    @Test func removingAnOwnerBookingTakesItsItemsWithIt() throws {
        var (pack, edits) = try trip()
        try edits.removeOwnerBooking("bk-t")
        let trip = apply(edits, to: pack)
        #expect(trip.bookings["bk-t"] == nil)
        #expect(trip.items["owner-t"] == nil)
        #expect(trip.day(id: "d1")?.itemIds == ["owner-lunch"])
        #expect(edits.stepStatuses["owner-t"] == nil)
        #expect(throws: EditError.bookingNotFound("bk-t")) { try edits.removeOwnerBooking("bk-t") }
        _ = pack
    }
}
