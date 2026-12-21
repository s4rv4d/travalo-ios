import Foundation
import Testing
@testable import TripCore

/// A move between stays in two cities shows EITHER the train (stay A to its departure station, the
/// ride, its arrival station to stay B) OR, with no train planned, one journey from stay A to stay
/// B, never both. Made-up stays: a flat in Tokyo, a flat in Osaka, a townhouse in Kyoto.
@Suite struct PlannedRideTests {
    static let places = [
        Place(id: "pl-tokyo", name: "Flat Kiri", lat: 35.690, lon: 139.700, zone: "Asia/Tokyo"),
        Place(id: "pl-osaka", name: "Flat Ume", lat: 34.668, lon: 135.501, zone: "Asia/Tokyo"),
        Place(id: "pl-kyoto", name: "Townhouse Sakura", lat: 35.003, lon: 135.772, zone: "Asia/Tokyo"),
        Place(id: "pl-tokyo-2", name: "Flat Momo", lat: 35.710, lon: 139.790, zone: "Asia/Tokyo"),
        Place(id: "st-tokyo", name: "Tokyo", lat: 35.6812, lon: 139.7671, zone: "Asia/Tokyo"),
        Place(id: "st-shinosaka", name: "Shin-Osaka", lat: 34.7334, lon: 135.5001, zone: "Asia/Tokyo"),
    ]
    static let days = [
        Day(id: "d1", date: date("2030-05-01"), city: "Tokyo", zone: "Asia/Tokyo"),
        Day(id: "d2", date: date("2030-05-02"), city: "Tokyo / Osaka", zone: "Asia/Tokyo"),
    ]
    static func stay(_ id: String, _ name: String, in checkIn: String, out checkOut: String) -> Booking {
        Booking(id: id, provider: "Rooms", status: .confirmed, details: .stay(StayDetails(
            name: name, address: "Sample Street", checkIn: t(checkIn), checkOut: t(checkOut))))
    }
    static let stayA = stay("bk-a", "Flat Kiri", in: "2030-05-01T15:00", out: "2030-05-02T10:00")
    static let stayB = stay("bk-b", "Flat Ume", in: "2030-05-02T16:00", out: "2030-05-05T10:00")
    static func goTo(_ id: String, place: String, booking: String) -> PlanItem {
        PlanItem(id: id, kind: .stay, title: "Go to \(place)", placeId: place, bookingId: booking,
                 timing: UntimedPlans.timing, stayRole: .goTo)
    }
    static let goToA = goTo("go-a", place: "pl-tokyo", booking: "bk-a")
    static let leaveA = PlanItem(id: "leave-a", kind: .stay, title: "Leave Flat Kiri", placeId: "pl-tokyo", bookingId: "bk-a",
                                 timing: UntimedPlans.timing, stayRole: .leave)
    static let goToB = goTo("go-b", place: "pl-osaka", booking: "bk-b")

    /// The hour-long lines an older build made from an itinerary that printed the train twice.
    static func line(_ id: String, _ title: String, kind: ItemKind = .transport, notes: String? = nil) -> PlanItem {
        PlanItem(id: id, kind: kind, title: title, notes: notes, timing: .flexible(minutes: 60, preferredStart: nil))
    }
    static let evening = PlanItem(id: "evening", kind: .plan, title: "Evening walk in the arcade", placeId: "pl-osaka",
                                  timing: .flexible(minutes: 60, preferredStart: nil))

    /// The journey "Go to Flat Ume" was planned with: straight from Flat Kiri by local lines.
    static let stayToStay = Journey(
        origin: JourneyStop(place: places[0]), destination: JourneyStop(place: places[1]),
        legs: [JourneyLeg(id: "go-b#1", kind: .ride, source: .router, from: JourneyStop(place: places[0]),
                          to: JourneyStop(place: places[1]), line: "Local")])

    /// A pack and an overlay holding the move day: the overlay adds `added` to day 2 in `order`.
    static func trip(
        added: [PlanItem], order: [String], bookings: [Booking] = [], journeys: [String: Journey] = ["go-b": stayToStay]
    ) -> (Pack, Edits) {
        var days = days
        days[0].itemIds = ["go-a"]
        days[1].itemIds = ["leave-a", "go-b"]
        let pack = makePack(days: days, items: [goToA, leaveA, goToB], bookings: [stayA, stayB], places: places)
        var edits = Edits()
        edits.addedItems = added.map { AddedItem(item: $0, dayId: "d2") }
        edits.addedBookings = bookings
        edits.dayOrder["d2"] = order
        edits.journeys = journeys
        return (pack, edits)
    }

    static func entries(_ pack: Pack, _ edits: Edits) -> [ScheduledItem] {
        let trip = apply(edits, to: pack)
        return schedule(trip.day(id: "d2")!, in: trip).entries
    }

    /// The items that get a journey on the move day, as (item, from place, to place).
    static func journeyEnds(_ pack: Pack, _ edits: Edits) -> [(item: String, from: String, to: String)] {
        let trip = apply(edits, to: pack)
        return entries(pack, edits).compactMap { entry in
            guard JourneyRules.needsJourney(entry, in: trip), case .place(let from)? = entry.origin,
                  let to = trip.destinationPlace(of: entry.item)?.id else { return nil }
            return (entry.item.id, from, to)
        }
    }

    // MARK: Titles

    @Test func rideTitlesAreReadWhateverTheirWording() throws {
        func route(_ title: String) -> [String?] {
            guard let r = PlannedRides.route(inTitle: title) else { return [] }
            return [r.from, r.to]
        }
        #expect(route("Shinkansen: Tokyo to Osaka") == ["Tokyo", "Osaka"])
        #expect(route("Shinkansen Tokyo to Osaka") == ["Tokyo", "Osaka"])
        #expect(route("Train: Kyoto to Tokyo") == ["Kyoto", "Tokyo"])
        #expect(route("Train Kyoto to Tokyo") == ["Kyoto", "Tokyo"])
        #expect(route("Bullet train Osaka → Kyoto") == ["Osaka", "Kyoto"])
        #expect(route("JR Osaka to Kyoto (Nozomi 21)") == ["Osaka", "Kyoto"])
        #expect(route("Train back to Tokyo") == [nil, "Tokyo"])
        #expect(route("Shinkansen") == [])
        // The Shinkansen stops at Shin-Osaka, not Osaka; Tokyo and Kyoto are their own stations.
        #expect(PlannedRides.station(named: "Osaka")?.name == "Shin-Osaka Station")
        #expect(PlannedRides.station(named: "Tokyo")?.name == "Tokyo Station")
        #expect(PlannedRides.station(named: "Kyoto")?.name == "Kyoto Station")
        #expect(PlannedRides.station(named: "Osaka", bus: true)?.name == "Osaka Station")
        #expect(PlannedRides.cityKey("Shin-Osaka Station") == PlannedRides.cityKey("大阪"))
        #expect(PlannedRides.looksLikeRide(Self.line("x", "Shinkansen Tokyo to Osaka", kind: .plan)))
        #expect(PlannedRides.looksLikeRide(Self.line("x", "JR Osaka to Kyoto", kind: .plan)))
        #expect(!PlannedRides.looksLikeRide(Self.line("x", "Evening Namba", kind: .plan)))
    }

    // MARK: A booked ticket

    @Test func aBookedShinkansenReplacesTheStayToStayJourney() throws {
        let ticket = Booking(id: "bk-ticket", provider: "Sample Rail", status: .confirmed, reference: "RAIL-1", details: .transport(
            TransportDetails(mode: .rail, fromPlaceId: "st-tokyo", toPlaceId: "st-shinosaka",
                             depart: t("2030-05-02T11:00"), arrive: t("2030-05-02T13:30"))))
        let ride = PlanItem(id: "ride", kind: .transport, title: "Shinkansen: Tokyo to Shin-Osaka", bookingId: "bk-ticket",
                            timing: .fixed(start: t("2030-05-02T11:00"), end: t("2030-05-02T13:30")))
        var (pack, edits) = Self.trip(added: [ride], order: ["leave-a", "ride", "go-b"], bookings: [ticket])
        // The stay-to-stay journey planned before the ticket no longer fits, and is dropped.
        #expect(edits.dropStaleRideJourneys(base: pack) == ["go-b"])
        #expect(!consolidatePlannedRides(base: &pack, edits: &edits))
        let ends = Self.journeyEnds(pack, edits)
        #expect(ends.map(\.item) == ["ride", "go-b"])
        #expect(ends[0].from == "pl-tokyo" && ends[0].to == "st-tokyo")
        #expect(ends[1].from == "st-shinosaka" && ends[1].to == "pl-osaka")
        #expect(!ends.contains { $0.from == "pl-tokyo" && $0.to == "pl-osaka" })
    }

    @Test func linesATicketCoversAreRemoved() throws {
        let ticket = Booking(id: "bk-ticket", provider: "Sample Rail", status: .confirmed, reference: "RAIL-1", details: .transport(
            TransportDetails(mode: .rail, fromPlaceId: "st-tokyo", toPlaceId: "st-shinosaka",
                             depart: t("2030-05-02T11:00"), arrive: t("2030-05-02T13:30"))))
        let ride = PlanItem(id: "ride", kind: .transport, title: "Shinkansen: Tokyo to Shin-Osaka", bookingId: "bk-ticket",
                            timing: .fixed(start: t("2030-05-02T11:00"), end: t("2030-05-02T13:30")))
        var (pack, edits) = Self.trip(added: [ride, Self.line("l1", "Train Tokyo to Osaka")],
                                      order: ["leave-a", "go-b", "ride", "l1"], bookings: [ticket])
        #expect(consolidatePlannedRides(base: &pack, edits: &edits))
        #expect(Self.entries(pack, edits).map(\.item.id) == ["leave-a", "ride", "go-b"])
        #expect(apply(edits, to: pack).bookings.values.filter { $0.type == .transport }.count == 1)
    }

    // MARK: A train not booked yet

    @Test func duplicateTrainLinesBecomeOnePlannedRideAtTheMainStations() throws {
        var (pack, edits) = Self.trip(
            added: [Self.line("l1", "Shinkansen: Tokyo to Osaka", notes: "Seats on the right for Fuji"),
                    Self.line("l2", "Shinkansen Tokyo to Osaka", kind: .plan), Self.evening],
            order: ["leave-a", "go-b", "l1", "l2", "evening"],
            journeys: ["go-b": Self.stayToStay, "l1": Self.stayToStay])
        #expect(consolidatePlannedRides(base: &pack, edits: &edits))
        let trip = apply(edits, to: pack)

        // One ride, at Tokyo and Shin-Osaka, time not set, before "Go to".
        let rides = trip.bookings.values.filter { $0.type == .transport }
        #expect(rides.count == 1)
        let booking = try #require(rides.first)
        #expect(booking.isPlannedRide)
        guard case .transport(let ride) = booking.details else { Issue.record("not a ride"); return }
        #expect(ride.depart == nil && ride.mode == .rail)
        #expect(trip.places[ride.fromPlaceId ?? ""]?.name == "Tokyo")
        #expect(trip.places[ride.toPlaceId ?? ""]?.name == "Shin-Osaka")
        let order = Self.entries(pack, edits).map(\.item.id)
        #expect(order.count == 4)
        #expect(order[0] == "leave-a" && order[2] == "go-b" && order[3] == "evening")
        let item = try #require(trip.items[order[1]])
        #expect(item.awaitsTime && item.bookingId == booking.id)
        #expect(item.title == "Shinkansen: Tokyo to Shin-Osaka")
        #expect(item.notes == "Seats on the right for Fuji")
        #expect(trip.items["l1"] == nil && trip.items["l2"] == nil && edits.journeys["l1"] == nil)

        // The stored stay-to-stay journey is dropped; the day plans A -> station and station -> B.
        #expect(edits.dropStaleRideJourneys(base: pack) == ["go-b"])
        let ends = Self.journeyEnds(pack, edits)
        #expect(ends.count == 2)
        #expect(ends[0].item == item.id && ends[0].from == "pl-tokyo" && ends[0].to == ride.fromPlaceId)
        #expect(ends[1].item == "go-b" && ends[1].from == ride.toPlaceId && ends[1].to == "pl-osaka")

        // A second run changes nothing.
        let before = (pack, edits)
        #expect(!consolidatePlannedRides(base: &pack, edits: &edits))
        #expect(pack == before.0 && edits == before.1)
    }

    @Test func aLineNamingOnlyTheDestinationLeavesFromTheStationNearTheStay() throws {
        var (pack, edits) = Self.trip(added: [Self.line("l1", "Train back to Osaka")], order: ["leave-a", "go-b", "l1"])
        #expect(consolidatePlannedRides(base: &pack, edits: &edits))
        let trip = apply(edits, to: pack)
        guard case .transport(let ride)? = trip.bookings.values.first(where: { $0.type == .transport })?.details else {
            Issue.record("no ride"); return
        }
        #expect(trip.places[ride.fromPlaceId ?? ""]?.name == "Tokyo")
        #expect(trip.places[ride.toPlaceId ?? ""]?.name == "Shin-Osaka")
    }

    @Test func aMoveDayWithNoTrainKeepsOneStayToStayJourney() throws {
        var (pack, edits) = Self.trip(added: [Self.evening], order: ["leave-a", "go-b", "evening"])
        #expect(!consolidatePlannedRides(base: &pack, edits: &edits))
        #expect(edits.dropStaleRideJourneys(base: pack).isEmpty)
        #expect(edits.journeys["go-b"] == Self.stayToStay)
        // One journey, straight from Flat Kiri to Flat Ume (the evening walk is at Flat Ume's door).
        let ends = Self.journeyEnds(pack, edits)
        #expect(ends.count == 1)
        #expect(ends.first?.item == "go-b" && ends.first?.from == "pl-tokyo" && ends.first?.to == "pl-osaka")
    }

    // MARK: Rides that are not an intercity move stay as they are

    @Test func ridesWithinACityAndAirportTransfersAreUnchanged() throws {
        // A move between two Tokyo flats with a train across town: not intercity.
        var days = Self.days
        days[0].itemIds = ["go-a"]
        days[1].itemIds = ["leave-a", "across", "go-c"]
        let stayC = Self.stay("bk-c", "Flat Momo", in: "2030-05-02T16:00", out: "2030-05-04T10:00")
        let goToC = Self.goTo("go-c", place: "pl-tokyo-2", booking: "bk-c")
        let across = Self.line("across", "Train Shinjuku to Tokyo")
        var pack = makePack(days: days, items: [Self.goToA, Self.leaveA, across, goToC], bookings: [Self.stayA, stayC],
                            places: Self.places)
        var edits = Edits()
        #expect(!consolidatePlannedRides(base: &pack, edits: &edits))
        #expect(edits == Edits())

        // Landing day: the flight, the ride from the airport, "Go to" the stay. Departure day:
        // "Leave", the ride to the airport, the flight. Nothing changes, and the journeys still
        // run from the airport to the stay and from the stay to the flight.
        let inbound = flightBooking("bk-in", status: .confirmed, depart: "2030-04-30T22:00", arrive: "2030-05-01T07:00")
        let outbound = flightBooking("bk-out", status: .confirmed, depart: "2030-05-02T18:00", arrive: "2030-05-02T23:00")
        let land = PlanItem(id: "land", kind: .flight, title: "Arrive", bookingId: "bk-in", timing: .fixed(start: t("2030-05-01T07:00"), end: nil))
        let toTown = PlanItem(id: "to-town", kind: .transport, title: "Train to Shinjuku", timing: UntimedPlans.timing, timeNotSet: true)
        let toAirport = PlanItem(id: "to-airport", kind: .transport, title: "Train to Haneda", timing: UntimedPlans.timing, timeNotSet: true)
        let fly = PlanItem(id: "fly", kind: .flight, title: "Fly home", placeId: "pl-airport", bookingId: "bk-out",
                           timing: .fixed(start: t("2030-05-02T18:00"), end: t("2030-05-02T23:00")))
        days[0].itemIds = ["land", "to-town", "go-a"]
        days[1].itemIds = ["leave-a", "to-airport", "fly"]
        let airport = Place(id: "pl-airport", name: "Sample Airport", lat: 35.55, lon: 139.78, zone: "Asia/Tokyo")
        pack = makePack(days: days, items: [land, toTown, Self.goToA, Self.leaveA, toAirport, fly],
                        bookings: [inbound, outbound, Self.stayA], places: Self.places + [airport])
        edits = Edits()
        #expect(!consolidatePlannedRides(base: &pack, edits: &edits))
        #expect(edits == Edits())

        // The airport journeys themselves: landing, then "Go to" from the airport; "Leave", then
        // the flight, reached from the stay.
        days[0].itemIds = ["land", "go-a"]
        days[1].itemIds = ["leave-a", "fly"]
        pack = makePack(days: days, items: [land, Self.goToA, Self.leaveA, fly],
                        bookings: [inbound, outbound, Self.stayA], places: Self.places + [airport])
        #expect(!consolidatePlannedRides(base: &pack, edits: &edits))
        #expect(edits == Edits())
        let trip = apply(edits, to: pack)
        let arrival = schedule(trip.days[0], in: trip).entries
        #expect(arrival.first { $0.item.id == "go-a" }?.origin == .airport(Airport(iata: "BBB", city: "B")))
        let departure = schedule(trip.days[1], in: trip).entries
        let flight = try #require(departure.first { $0.item.id == "fly" })
        #expect(flight.origin == .place("pl-tokyo"))
        #expect(JourneyRules.needsJourney(flight, in: trip))
    }

    @Test func theDemoTripsUnbookedTrainBecomesAPlannedRideBetweenTheStations() throws {
        var pack = try loadFixture()
        var edits = Edits()
        #expect(consolidatePlannedRides(base: &pack, edits: &edits))
        let trip = apply(edits, to: pack)
        // "Train back to Tokyo" (no booking, no time) leaves from Kyoto Station, by the townhouse.
        let day = try #require(trip.day(id: "d-0318"))
        let entries = schedule(day, in: trip).entries
        #expect(entries.map(\.item.id).first == "i-checkout-kyoto")
        #expect(entries.last?.item.id == "i-checkin-shinjuku")
        let ride = try #require(entries.first { trip.booking(for: $0.item)?.isPlannedRide == true })
        #expect(ride.item.title == "Shinkansen: Kyoto to Tokyo")
        #expect(trip.destinationPlace(of: ride.item)?.id == "p-kyoto-station")
        #expect(entries.last?.origin != .place("p-stay-kyoto"))
        // The day with a booked train is left as it was.
        #expect(trip.items(on: try #require(trip.day(id: "d-0315"))).map(\.id)
                == ["i-checkout-asakusa", "i-train-kyoto", "i-checkin-kyoto", "i-pontocho"])
    }

    // MARK: Buying the ticket

    static func plannedTrip() -> (Pack, Edits, String) {
        var (pack, edits) = trip(added: [line("l1", "Shinkansen Tokyo to Osaka")], order: ["leave-a", "go-b", "l1"])
        consolidatePlannedRides(base: &pack, edits: &edits)
        _ = edits.dropStaleRideJourneys(base: pack)
        let id = edits.addedBookings.first { $0.isPlannedRide }!.id
        return (pack, edits, id)
    }

    @Test func anImportedTicketForTheSameHopFillsThePlannedRide() throws {
        var (pack, edits, plannedId) = Self.plannedTrip()
        let rideItem = try #require(edits.addedItems.first { $0.item.bookingId == plannedId }?.item.id)
        // Journeys planned while the ride had no time.
        let stale = Journey(origin: JourneyStop(name: "x"), destination: JourneyStop(name: "y"),
                            legs: [JourneyLeg(id: "j#1", kind: .walk, source: .mapkit)])
        edits.journeys[rideItem] = stale
        edits.journeys["go-b"] = stale

        // The ticket, as read from a confirmation: its own station places, printed in Japanese.
        pack.places += [Place(id: "tk-from", name: "東京", zone: "Asia/Tokyo"), Place(id: "tk-to", name: "新大阪", zone: "Asia/Tokyo")]
        let ticket = Booking(id: "bk-new", provider: "Sample Rail", status: .confirmed, reference: "RAIL-9", documentIds: ["doc-1"],
                             details: .transport(TransportDetails(
                                mode: .rail, fromPlaceId: "tk-from", toPlaceId: "tk-to",
                                depart: t("2030-05-02T11:03"), arrive: t("2030-05-02T13:30"), seat: "12E",
                                trainNumber: "Nozomi 21", car: "7", collectTickets: true, ticketNote: "Exchange at the office")))
        let trip = apply(edits, to: pack)
        #expect(PlannedRides.plannedRide(absorbedBy: ticket, in: trip)?.id == plannedId)
        // Another day, or another hop, is not the same ride.
        var otherDay = ticket
        otherDay.details = .transport(TransportDetails(mode: .rail, fromPlaceId: "tk-from", toPlaceId: "tk-to",
                                                       depart: t("2030-05-03T11:03")))
        #expect(PlannedRides.plannedRide(absorbedBy: otherDay, in: trip) == nil)
        var otherHop = ticket
        otherHop.details = .transport(TransportDetails(mode: .rail, fromPlaceId: "tk-to", toPlaceId: "tk-from",
                                                       depart: t("2030-05-02T11:03")))
        #expect(PlannedRides.plannedRide(absorbedBy: otherHop, in: trip) == nil)

        try edits.fillPlannedRide(plannedId, with: ticket, base: pack)
        let filled = apply(edits, to: pack)
        // One ride, with the ticket's details, at the planned stations (which have coordinates).
        let rides = filled.bookings.values.filter { $0.type == .transport }
        #expect(rides.count == 1)
        let booking = try #require(filled.bookings[plannedId])
        #expect(!booking.isPlannedRide)
        #expect(booking.reference == "RAIL-9" && booking.status == .confirmed && booking.documentIds == ["doc-1"])
        guard case .transport(let ride) = booking.details else { Issue.record("not a ride"); return }
        #expect(ride.trainNumber == "Nozomi 21" && ride.car == "7" && ride.seat == "12E" && ride.collectTickets)
        #expect(filled.places[ride.fromPlaceId ?? ""]?.hasCoordinates == true)
        #expect(filled.places[ride.toPlaceId ?? ""]?.hasCoordinates == true)
        // The step has the ticket's time, in clock order, and the walks around it are planned again.
        let item = try #require(filled.items[rideItem])
        #expect(item.timing == .fixed(start: t("2030-05-02T11:03"), end: t("2030-05-02T13:30")))
        #expect(!item.awaitsTime)
        #expect(Self.entries(pack, edits).map(\.item.id) == ["leave-a", rideItem, "go-b"])
        #expect(edits.journeys[rideItem] == nil && edits.journeys["go-b"] == nil)
        let ends = Self.journeyEnds(pack, edits)
        #expect(ends.map(\.item) == [rideItem, "go-b"])
        #expect(ends[1].from == ride.toPlaceId)
    }

    @Test func aPlannedRideTakesAboutItsUsualTimeUntilTheTicketSaysOtherwise() throws {
        // The table for the main hops, either way; elsewhere straight-line distance.
        func place(_ name: String, _ lat: Double, _ lon: Double) -> Place {
            Place(id: name, name: name, lat: lat, lon: lon, zone: "Asia/Tokyo")
        }
        let tokyo = place("Tokyo Station", 35.6812, 139.7671), kyoto = place("Kyoto Station", 34.9858, 135.7588)
        let shinOsaka = place("Shin-Osaka Station", 34.7334, 135.5001)
        #expect(PlannedRides.estimatedMinutes(from: tokyo, to: shinOsaka) == 150)
        #expect(PlannedRides.estimatedMinutes(from: kyoto, to: tokyo) == 135)
        #expect(PlannedRides.estimatedMinutes(from: shinOsaka, to: kyoto) == 15)
        // 2.7 km of straight line a minute, plus 10: about 270 km gives 110 minutes.
        let north = place("Sample North", 35.0, 135.0), south = place("Sample South", 32.5717, 135.0)
        #expect(PlannedRides.estimatedMinutes(from: north, to: south) == 110)

        // On the day: the ride (time not set) holds the day about 2 h 30, then "Go to Flat Ume".
        var (pack, edits, plannedId) = Self.plannedTrip()
        let rideItem = try #require(edits.addedItems.first { $0.item.bookingId == plannedId }?.item.id)
        var entries = Self.entries(pack, edits)
        var ride = try #require(entries.first { $0.item.id == rideItem })
        #expect(ride.isTimeNotSet)
        #expect(ride.estimatedRideMinutes == 150)
        #expect(ride.end.instant.timeIntervalSince(ride.start.instant) == 150 * 60)
        var goTo = try #require(entries.first { $0.item.id == "go-b" })
        #expect(goTo.start.instant == ride.end.instant)

        // A departure set but no arrival yet: still about 2 h 30 after it.
        try edits.setTime(ofUntimedPlan: rideItem, start: t("2030-05-02T10:00"), base: pack)
        entries = Self.entries(pack, edits)
        ride = try #require(entries.first { $0.item.id == rideItem })
        #expect(ride.estimatedRideMinutes == 150 && ride.end.instant == t("2030-05-02T12:30").instant)

        // The ticket's times replace the estimate.
        let ticket = Booking(id: "bk-new", provider: "Sample Rail", status: .confirmed, reference: "RAIL-9", details: .transport(
            TransportDetails(mode: .rail, fromPlaceId: "st-tokyo", toPlaceId: "st-shinosaka",
                             depart: t("2030-05-02T10:00"), arrive: t("2030-05-02T12:24"))))
        try edits.fillPlannedRide(plannedId, with: ticket, base: pack)
        entries = Self.entries(pack, edits)
        ride = try #require(entries.first { $0.item.id == rideItem })
        #expect(ride.estimatedRideMinutes == nil)
        #expect(ride.end == t("2030-05-02T12:24"))
        goTo = try #require(entries.first { $0.item.id == "go-b" })
        #expect(goTo.start.instant == t("2030-05-02T12:24").instant)

        // Any other plan whose time is not set still takes no time.
        let later = PlanItem(id: "later", kind: .activity, title: "Tea ceremony", timing: UntimedPlans.timing, timeNotSet: true)
        let (other, day) = oneDayTrip([later])
        let entry = try #require(schedule(day, in: other).entries.first)
        #expect(entry.estimatedRideMinutes == nil && entry.start == entry.end)
    }

    @Test func settingThePlannedRidesTimeLaterPlansItsStationWalksAgain() throws {
        var (pack, edits, plannedId) = Self.plannedTrip()
        let rideItem = try #require(edits.addedItems.first { $0.item.bookingId == plannedId }?.item.id)
        let started = Journey(origin: JourneyStop(name: "x"), destination: JourneyStop(name: "y"),
                              legs: [JourneyLeg(id: "s#1", kind: .walk, status: .done, source: .mapkit)])
        let fresh = Journey(origin: JourneyStop(name: "x"), destination: JourneyStop(name: "y"),
                            legs: [JourneyLeg(id: "f#1", kind: .walk, source: .mapkit)])
        edits.journeys[rideItem] = fresh
        edits.journeys["go-b"] = started

        try edits.setTime(ofUntimedPlan: rideItem, start: t("2030-05-02T09:30"), base: pack)
        let trip = apply(edits, to: pack)
        guard case .transport(let ride)? = trip.bookings[plannedId]?.details else { Issue.record("no ride"); return }
        #expect(ride.depart == t("2030-05-02T09:30"))
        #expect(trip.items[rideItem]?.timing.isFixed == true)
        #expect(Self.entries(pack, edits).map(\.item.id) == ["leave-a", rideItem, "go-b"])
        // Planned for no time: forgotten. Under way: kept.
        #expect(edits.journeys[rideItem] == nil)
        #expect(edits.journeys["go-b"] == started)
    }
}
