import Foundation
import Testing
@testable import TripCore

/// A booked train works like a tour: the journey before it goes to its boarding station, the step
/// after it starts at its arrival station. Made-up changeover day: leave flat A in Shinjuku, a
/// 10:00 train to Kawaguchiko, then go to flat B by the lake.
@Suite struct TrainBookingTests {
    static let places = [
        Place(id: "pl-a", name: "Flat A", lat: 35.692, lon: 139.703, zone: "Asia/Tokyo"),
        Place(id: "pl-b", name: "Flat B", lat: 35.503, lon: 138.763, zone: "Asia/Tokyo"),
        Place(id: "st-from", name: "Shinjuku", lat: 35.6896, lon: 139.7006, zone: "Asia/Tokyo"),
        Place(id: "st-to", name: "Kawaguchiko", lat: 35.4983, lon: 138.7688, zone: "Asia/Tokyo"),
        Place(id: "st-bare-from", name: "Shinjuku", zone: "Asia/Tokyo"),
        Place(id: "st-bare-to", name: "Kawaguchiko", zone: "Asia/Tokyo"),
    ]
    static let days = [
        Day(id: "d3", date: date("2030-04-03"), city: "Tokyo", zone: "Asia/Tokyo"),
        Day(id: "d4", date: date("2030-04-04"), city: "Kawaguchiko", zone: "Asia/Tokyo"),
    ]
    static let stayA = Booking(id: "bk-a", provider: "Rooms", status: .confirmed, details: .stay(StayDetails(
        name: "Flat A", address: "Sample Ward", checkIn: t("2030-04-03T15:00"), checkOut: t("2030-04-04T11:00"))))
    static let stayB = Booking(id: "bk-b", provider: "Rooms", status: .confirmed, details: .stay(StayDetails(
        name: "Flat B", address: "Lake Road", checkIn: t("2030-04-04T16:00"), checkOut: t("2030-04-06T10:00"))))

    static func train(
        from: String = "st-from", to: String = "st-to", collect: Bool = false, id: String = "bk-train",
        depart: String = "2030-04-04T10:00", reference: String? = "KLOOK-1"
    ) -> Booking {
        Booking(id: id, provider: "Klook", status: .confirmed, reference: reference, details: .transport(TransportDetails(
            mode: .rail, fromPlaceId: from, toPlaceId: to, depart: t(depart), arrive: t("2030-04-04T11:56"),
            seat: "5A", trainNumber: "Fuji Excursion 7", car: "3", collectTickets: collect)))
    }

    static let goToA = PlanItem(id: "go-a", kind: .stay, title: "Go to Flat A", placeId: "pl-a", bookingId: "bk-a",
                                timing: UntimedPlans.timing, stayRole: .goTo)
    static let leaveA = PlanItem(id: "leave-a", kind: .stay, title: "Leave Flat A", placeId: "pl-a", bookingId: "bk-a",
                                 timing: UntimedPlans.timing, stayRole: .leave)
    static let goToB = PlanItem(id: "go-b", kind: .stay, title: "Go to Flat B", placeId: "pl-b", bookingId: "bk-b",
                                timing: UntimedPlans.timing, stayRole: .goTo)
    static let trainItem = PlanItem(id: "train", kind: .transport, title: "Fuji Excursion: Shinjuku to Kawaguchiko",
                                    bookingId: "bk-train",
                                    timing: .fixed(start: t("2030-04-04T10:00"), end: t("2030-04-04T11:56")))

    /// The day as the importer leaves it once the train is in: Leave A, train, Go to B.
    static func trip(train: Booking = train(), order: [String] = ["leave-a", "train", "go-b"],
                     journeys: [String: Journey] = [:]) -> EffectiveTrip {
        var days = days
        days[0].itemIds = ["go-a"]
        days[1].itemIds = order
        var pack = makePack(days: days, items: [goToA, leaveA, goToB, trainItem], bookings: [stayA, stayB, train],
                            places: places)
        pack.items = pack.items.filter { item in days.contains { $0.itemIds.contains(item.id) } }
        var trip = EffectiveTrip(pack: pack)
        trip.journeys = journeys
        return trip
    }

    static func entry(_ id: String, in trip: EffectiveTrip) throws -> ScheduledItem {
        try #require(schedule(trip.days[1], in: trip).entries.first { $0.item.id == id })
    }

    // MARK: Stations

    @Test func stationNamesAreReadTheWayTicketsPrintThem() {
        #expect(TrainStations.searchName("Shinjuku Station") == "Shinjuku")
        #expect(TrainStations.searchName("JR Shinjuku Sta.") == "Shinjuku")
        #expect(TrainStations.searchName("新宿駅") == "Shinjuku")
        #expect(TrainStations.searchName("河口湖") == "Kawaguchiko")
        #expect(TrainStations.searchName("Kawaguchiko Station (河口湖駅)") == "Kawaguchiko")
        #expect(TrainStations.searchName("東京 Tokyo") == "Tokyo")
        #expect(TrainStations.searchName("Fujikyu Kawaguchiko") == "Kawaguchiko")
        #expect(TrainStations.searchName("（下吉田駅）") == "下吉田")
        #expect(TrainStations.key("Shin-Osaka Station") == TrainStations.key("新大阪"))
        #expect(TrainStations.key("東京駅") == "tokyo")
    }

    @Test func thePickIsTheStationOfThatNameNearestTheTrip() throws {
        let sanchome = JourneyStop(name: "Shinjuku-sanchome Station", lat: 35.6909, lon: 139.7048)
        let exit = JourneyStop(name: "Shinjuku Station South Exit", lat: 35.6880, lon: 139.7005)
        let station = JourneyStop(name: "Shinjuku Station", lat: 35.6896, lon: 139.7006)
        // Another station's name, or an exit, is never the station.
        let picked = try #require(TrainStations.pick([sanchome, exit, station], for: "新宿"))
        #expect(picked.name == "Shinjuku Station")
        #expect(picked.isStation)

        // Of two stations with the same name (one not in the pin table), the one near the trip wins.
        let nearLake = JourneyStop(name: "Shimoyoshida Station", lat: 35.4866, lon: 138.7981)
        let elsewhere = JourneyStop(name: "Shimoyoshida", lat: 34.0, lon: 131.0)
        let lake = JourneyCoordinate(lat: 35.50, lon: 138.76)
        #expect(TrainStations.pick([elsewhere, nearLake], for: "Shimoyoshida", near: [lake])?.lat == 35.4866)
        // With nothing to go by, the map's first answer.
        #expect(TrainStations.pick([elsewhere, nearLake], for: "Shimoyoshida")?.lat == 34.0)
    }

    @Test func aKnownStationFarFromItsPinIsRejectedAndNothingIsGuessed() throws {
        // "Kyoto" 20 km away is something else of that name: the pin table's station is used instead.
        let wrong = JourneyStop(name: "Kyoto Station", lat: 35.15, lon: 135.76)
        let picked = try #require(TrainStations.pick([wrong], for: "京都駅"))
        #expect(picked.name == "Kyoto Station")
        #expect(abs((picked.lat ?? 0) - 34.9858) < 0.001)
        // A station the table does not know and the map did not find stays unpinned: never a
        // city centre or a nearby landmark.
        let landmark = JourneyStop(name: "Lake Kawaguchi", lat: 35.51, lon: 138.76)
        #expect(TrainStations.pick([landmark], for: "Shimoyoshida", near: [JourneyCoordinate(lat: 35.5, lon: 138.76)]) == nil)
        #expect(TrainStations.pick([], for: "Nowhere Junction") == nil)
    }

    @Test func rideStationsAreLookedUpNearThePlacesAroundTheRide() throws {
        let trip = Self.trip(train: Self.train(from: "st-bare-from", to: "st-bare-to"))
        let needs = trip.rideStationNeeds()
        #expect(needs.map(\.placeId) == ["st-bare-from", "st-bare-to"])
        let from = try #require(needs.first)
        // Boarding: near the flat the day starts at; arrival: near the flat after the ride.
        #expect(from.near.first == JourneyCoordinate(lat: 35.692, lon: 139.703))
        #expect(needs[1].near.first == JourneyCoordinate(lat: 35.503, lon: 138.763))
        #expect(from.isDeparture && !needs[1].isDeparture)
        #expect(trip.rideStationPlaceIds == ["st-bare-from", "st-bare-to"])
    }

    // MARK: Journeys

    @Test func theJourneyBeforeTheTrainLeadsToItsBoardingStation() throws {
        let trip = Self.trip()
        let train = try Self.entry("train", in: trip)
        #expect(trip.destinationPlace(of: train.item)?.id == "st-from")
        #expect(train.origin == .place("pl-a"))
        #expect(JourneyRules.needsJourney(train, in: trip))
        // The step after the train starts at the arrival station.
        let goToB = try Self.entry("go-b", in: trip)
        #expect(goToB.origin == .place("st-to"))
        #expect(JourneyRules.needsJourney(goToB, in: trip))
        // The plan for the train arrives by its departure minus the train buffer.
        #expect(JourneyRules.planTime(for: train, in: trip) == .arriveBy(t("2030-04-04T09:45").instant))
    }

    @Test func stationsWithoutCoordinatesGetNoJourneyYet() throws {
        let trip = Self.trip(train: Self.train(from: "st-bare-from", to: "st-bare-to"))
        #expect(!JourneyRules.needsJourney(try Self.entry("train", in: trip), in: trip))
        let goToB = try Self.entry("go-b", in: trip)
        #expect(goToB.origin == .place("st-bare-to"))
        #expect(!JourneyRules.needsJourney(goToB, in: trip))
    }

    @Test func anArrivalItemOfARideLeadsNowhereNew() {
        let trip = Self.trip()
        let arrival = PlanItem(id: "arr", kind: .transport, title: "Arrive", bookingId: "bk-train",
                               timing: .fixed(start: t("2030-04-04T11:56"), end: nil))
        #expect(trip.anchor(of: arrival) == .transportArrival)
        #expect(trip.destinationPlace(of: arrival) == nil)
    }

    // MARK: Stale journeys

    static func journey(from: Place, to: Place, status: JourneyLegStatus = .upcoming) -> Journey {
        Journey(origin: JourneyStop(place: from), destination: JourneyStop(place: to), legs: [
            JourneyLeg(id: "j#1", kind: .ride, status: status, source: .router, from: JourneyStop(place: from), to: JourneyStop(place: to)),
        ])
    }

    @Test func aJourneyThatSkippedTheTrainIsDroppedAndOneFromTheStationKept() throws {
        let a = Self.places[0], b = Self.places[1], to = Self.places[3]
        // "Go to Flat B" was planned from flat A (its own train) before the ticket was added.
        var trip = Self.trip(journeys: ["go-b": Self.journey(from: a, to: b)])
        #expect(trip.staleRideJourneys() == ["go-b"])
        // Planned again from the arrival station: it fits.
        trip.journeys["go-b"] = Self.journey(from: to, to: b)
        #expect(trip.staleRideJourneys().isEmpty)
        // A journey under way is never dropped.
        trip.journeys["go-b"] = Self.journey(from: a, to: b, status: .active)
        #expect(trip.staleRideJourneys().isEmpty)
    }

    @Test func droppingStaleJourneysLeavesTheOthers() throws {
        var days = Self.days
        days[0].itemIds = ["go-a"]
        days[1].itemIds = ["leave-a", "go-b"]
        let pack = makePack(days: days, items: [Self.goToA, Self.leaveA, Self.goToB], bookings: [Self.stayA, Self.stayB],
                            places: Self.places)
        var edits = Edits()
        try edits.setJourney(Self.journey(from: Self.places[0], to: Self.places[1]), forItem: "go-b", base: pack)
        // Before the train: nothing is stale.
        #expect(edits.dropStaleRideJourneys(base: pack).isEmpty)
        // The ticket is imported: the train goes between "Leave A" and "Go to B".
        try edits.addBooking(Self.train(), base: pack)
        try edits.addItem(Self.trainItem, toDay: "d4", base: pack)
        try edits.placeTimedItem("train", base: pack)
        #expect(apply(edits, to: pack).day(id: "d4")?.itemIds == ["leave-a", "train", "go-b"])
        #expect(edits.dropStaleRideJourneys(base: pack) == ["go-b"])
        #expect(edits.journeys["go-b"] == nil)
    }

    @Test func aChangedBoardingStationMakesTheTrainsJourneyStale() {
        let a = Self.places[0], other = Self.places[2]
        var moved = other
        moved.id = "st-other"
        var trip = Self.trip(journeys: ["train": Self.journey(from: a, to: moved)])
        trip.places["st-other"] = moved
        #expect(trip.staleRideJourneys() == ["train"])
        trip.journeys["train"] = Self.journey(from: a, to: other)
        #expect(trip.staleRideJourneys().isEmpty)
    }

    // MARK: Ordering

    @Test func theTrainGoesBetweenLeaveAndGoToTheNextStay() throws {
        var days = Self.days
        days[0].itemIds = ["go-a"]
        days[1].itemIds = ["leave-a", "go-b"]
        let pack = makePack(days: days, items: [Self.goToA, Self.leaveA, Self.goToB], bookings: [Self.stayA, Self.stayB],
                            places: Self.places)
        var edits = Edits()
        try edits.addBooking(Self.train(), base: pack)
        // Added at the end of the day, as the importer used to leave an untimed day.
        try edits.addItem(Self.trainItem, toDay: "d4", base: pack)
        #expect(apply(edits, to: pack).day(id: "d4")?.itemIds == ["leave-a", "go-b", "train"])
        try edits.placeTimedItem("train", base: pack)
        #expect(apply(edits, to: pack).day(id: "d4")?.itemIds == ["leave-a", "train", "go-b"])

        // A later timed plan stays after the train, and "Go to" follows the last timed item.
        let lunch = fixed("lunch", "2030-04-04T13:00", "2030-04-04T14:00")
        try edits.addItem(lunch, toDay: "d4", at: 0, base: pack)
        try edits.placeTimedItem("lunch", base: pack)
        #expect(apply(edits, to: pack).day(id: "d4")?.itemIds == ["leave-a", "train", "lunch", "go-b"])
    }

    @Test func aTrainStoredAfterGoToIsMovedBeforeItOnLaunch() throws {
        var days = Self.days
        days[0].itemIds = ["go-a"]
        days[1].itemIds = ["leave-a", "go-b"]
        let pack = makePack(days: days, items: [Self.goToA, Self.leaveA, Self.goToB], bookings: [Self.stayA, Self.stayB],
                            places: Self.places)
        var edits = Edits()
        try edits.addBooking(Self.train(), base: pack)
        try edits.addItem(Self.trainItem, toDay: "d4", base: pack)
        let moved = edits.placeRidesAmongStaySteps(base: pack)
        #expect(moved)
        #expect(apply(edits, to: pack).day(id: "d4")?.itemIds == ["leave-a", "train", "go-b"])
        // A second run changes nothing.
        let again = edits.placeRidesAmongStaySteps(base: pack)
        #expect(!again)
    }

    // MARK: Leave-by

    @Test func leaveByKeepsTheTrainBufferAndTimeToCollectTickets() throws {
        let trip = Self.trip()
        let train = try Self.entry("train", in: trip)
        #expect(train.bufferMinutes == JourneyRules.trainArrivalBufferMinutes)
        let walk = try #require(train.legBefore?.minutes)
        #expect(train.leaveBy == t("2030-04-04T10:00").instant.addingTimeInterval(-Double(walk + 15) * 60))

        let collecting = Self.trip(train: Self.train(collect: true))
        let entry = try Self.entry("train", in: collecting)
        #expect(entry.bufferMinutes == 25)
        #expect(JourneyRules.arrivalBufferMinutes(for: entry, in: collecting) == 25)
        #expect(entry.leaveBy == t("2030-04-04T10:00").instant.addingTimeInterval(-Double(walk + 25) * 60))
    }

    @Test func aPlannedJourneyToTheStationSetsTheLeaveBy() throws {
        let a = Self.places[0], station = Self.places[2]
        // A 6-minute walk then a 12-minute metro ride, timed by the arrive-by target.
        let journey = Journey(origin: JourneyStop(place: a), destination: JourneyStop(place: station), legs: [
            JourneyLeg(id: "t#1", kind: .walk, source: .mapkit, from: JourneyStop(place: a), minutes: 6),
            JourneyLeg(id: "t#2", kind: .ride, source: .mapkit, to: JourneyStop(place: station), minutes: 12),
        ])
        let trip = Self.trip(train: Self.train(collect: true), journeys: ["train": journey])
        let entry = try Self.entry("train", in: trip)
        // Be at the station by 09:35 (15 + 10 minutes to collect the tickets), so leave at 09:17.
        #expect(entry.journeyTiming != nil)
        #expect(entry.leaveBy == t("2030-04-04T09:17").instant)
        #expect(!entry.travelIsEstimate)
    }

    // MARK: Stored data

    @Test func transportDetailsReadOldDataAndRoundTripTheNewFields() throws {
        let old = #"{"mode":"rail","fromPlaceId":"a","toPlaceId":"b","depart":{"local":"2030-04-04T10:00","zone":"Asia/Tokyo"},"seat":"5A"}"#
        let decoded = try JSONDecoder().decode(TransportDetails.self, from: Data(old.utf8))
        #expect(decoded.seat == "5A" && decoded.trainNumber == nil && decoded.car == nil && decoded.platform == nil)
        #expect(!decoded.collectTickets && decoded.ticketNote == nil)
        // Encoded as before when nothing new is set: no collectTickets key at all.
        let again = String(data: try JSONEncoder().encode(decoded), encoding: .utf8) ?? ""
        #expect(!again.contains("collectTickets") && !again.contains("platform"))

        var full = decoded
        full.trainNumber = "Fuji Excursion 7"
        full.car = "3"
        full.platform = "9"
        full.collectTickets = true
        full.ticketNote = "Exchange your voucher at the ticket office."
        #expect(try JSONDecoder().decode(TransportDetails.self, from: JSONEncoder().encode(full)) == full)

        // A value of the wrong type in a new field is read as absent, not as a broken booking.
        let odd = #"{"mode":"rail","platform":9,"collectTickets":"yes","car":["3"]}"#
        let tolerant = try JSONDecoder().decode(TransportDetails.self, from: Data(odd.utf8))
        #expect(tolerant.platform == nil && tolerant.car == nil && !tolerant.collectTickets)
        let booking = #"{"id":"bk","type":"transport","provider":"P","status":"confirmed","documentIds":[],"transport":{"mode":"rail","collectTickets":true}}"#
        guard case .transport(let ride) = try JSONDecoder().decode(Booking.self, from: Data(booking.utf8)).details else {
            Issue.record("not a transport"); return
        }
        #expect(ride.collectTickets)
    }

    @Test func theTicketSentenceSaysWhetherToCollectFirst() {
        #expect(TransportDetails.ticketCollectionIsNeeded("Please exchange this voucher for a ticket at a JR ticket office."))
        #expect(TransportDetails.ticketCollectionIsNeeded("Collect your tickets from the ticket machine"))
        #expect(TransportDetails.ticketCollectionIsNeeded("みどりの窓口で引換えてください"))
        #expect(!TransportDetails.ticketCollectionIsNeeded("No need to exchange: scan the QR code directly at the gate."))
        #expect(!TransportDetails.ticketCollectionIsNeeded("引換不要"))
        #expect(!TransportDetails.ticketCollectionIsNeeded("  "))
        #expect(!TransportDetails.ticketCollectionIsNeeded("No"))
    }

    @Test func thePlatformIsTheOwnersToSet() throws {
        let pack = makePack(days: Self.days, items: [], places: Self.places)
        var edits = Edits()
        try edits.addBooking(Self.train(), base: pack)
        try edits.setRidePlatform(" 9 ", ofBooking: "bk-train")
        func platform() -> String? {
            guard case .transport(let ride)? = apply(edits, to: pack).bookings["bk-train"]?.details else { return "none" }
            return ride.platform
        }
        #expect(platform() == "9")
        try edits.setRidePlatform("  ", ofBooking: "bk-train")
        #expect(platform() == nil)
        var refused = false
        do { try edits.setRidePlatform("1", ofBooking: "bk-a") } catch { refused = true }
        #expect(refused)
    }

    // MARK: Duplicates

    @Test func twoTrainsOnOneReferenceAreTwoBookings() {
        let outward = Self.train()
        var back = Self.train(from: "st-to", to: "st-from", id: "new", depart: "2030-04-06T15:00")
        #expect(DuplicateBookings.existing(matching: back, in: [outward]) == nil)
        // The same train again (same reference, time and stations) is a duplicate.
        back = Self.train(id: "new")
        #expect(DuplicateBookings.existing(matching: back, in: [outward])?.id == "bk-train")
        // Same reference and time, but read with fresh place ids: the station names decide.
        let names = ["st-from": "Shinjuku", "st-to": "Kawaguchiko", "x-from": "新宿駅", "x-to": "Kawaguchiko Station",
                     "x-other": "Otsuki"]
        let reread = Self.train(from: "x-from", to: "x-to", id: "new")
        #expect(DuplicateBookings.existing(matching: reread, in: [outward], placeName: { names[$0] })?.id == "bk-train")
        let elsewhere = Self.train(from: "x-from", to: "x-other", id: "new")
        #expect(DuplicateBookings.existing(matching: elsewhere, in: [outward], placeName: { names[$0] }) == nil)
        // Another time on the same reference is another train.
        let later = Self.train(id: "new", depart: "2030-04-04T12:00")
        #expect(DuplicateBookings.existing(matching: later, in: [outward]) == nil)
    }
}
