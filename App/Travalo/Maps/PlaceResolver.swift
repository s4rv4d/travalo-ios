import Foundation
import Observation
import TripCore

/// Finds coordinates for the places the trip leads to (each stay and each activity's meeting
/// place) when they have none, for trips imported before lookups existed and for anything added
/// by hand. Also remembers arrival airports, for "how long from the airport" estimates.
/// Results are kept in `User/place-lookups.json`; coordinates go onto the trip's places.
@MainActor
@Observable
final class PlaceResolver {
    /// Matches by place id, and by `airport:<code or city>` for airports.
    private(set) var matches: [String: PlaceMatch] = [:]
    /// What the lookup learnt about each place besides its pin (the station its text names), and
    /// with which version of the lookup rules. Kept in `User/place-checks.json`.
    private(set) var facts: [String: PlaceFacts] = [:]
    private(set) var isWorking = false
    private var attempted: Set<String> = []
    private var rechecked = false
    private let file: URL?
    private let factsFile: URL?

    init(file: URL? = (try? TripFiles.standard())?.userDirectory.appendingPathComponent("place-lookups.json")) {
        self.file = file
        factsFile = file?.deletingLastPathComponent().appendingPathComponent("place-checks.json")
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String: PlaceMatch].self, from: data) {
            matches = stored
        }
        if let factsFile, let data = try? Data(contentsOf: factsFile),
           let stored = try? JSONDecoder().decode([String: PlaceFacts].self, from: data) {
            facts = stored
        }
    }

    /// The station a place's text names, where it is, when a lookup found it.
    func station(for placeId: String) -> NamedStation? { facts[placeId]?.station }

    struct Need: Equatable {
        var placeId: String
        var address: String?
        var addressJapanese: String?
        var name: String
        var city: String?
        var inJapan: Bool
        var isStay: Bool
        /// A booked ride's boarding or arrival station: looked up as a station by its name
        /// (`TrainStationLookup`), near `near`.
        var isStation = false
        var near: [JourneyCoordinate] = []
    }

    /// Places used by stay steps, activities and booked rides that have no coordinates yet.
    static func needs(in trip: EffectiveTrip) -> [Need] {
        lookups(in: trip).filter { trip.places[$0.placeId]?.hasCoordinates == false }
    }

    /// Every place a stay step, an activity or a booked ride leads to, with what to look it up by.
    /// A ride's stations come first, so a train's boarding station is never looked up as an
    /// ordinary venue.
    static func lookups(in trip: EffectiveTrip) -> [Need] {
        var result: [Need] = trip.rideStationNeeds().compactMap { need in
            guard let place = trip.places[need.placeId] else { return nil }
            return Need(placeId: need.placeId, address: nil, addressJapanese: nil, name: need.name, city: nil,
                        inJapan: PlaceLookup.isJapan(zone: place.zone), isStay: false, isStation: true, near: need.near)
        }
        for day in trip.days {
            for item in trip.items(on: day) {
                guard let place = DirectionsTarget.place(for: item, in: trip),
                      !result.contains(where: { $0.placeId == place.id }) else { continue }
                let booking = trip.booking(for: item)
                if trip.stayRole(of: item) != nil, case .stay(let stay)? = booking?.details {
                    result.append(Need(
                        placeId: place.id, address: stay.address.nonEmpty ?? place.address,
                        addressJapanese: stay.addressJapanese ?? place.addressJapanese, name: stay.name,
                        city: day.city.nonEmpty, inJapan: PlaceLookup.isJapan(zone: place.zone), isStay: true))
                } else if case .activity? = booking?.details {
                    result.append(Need(
                        placeId: place.id, address: place.address, addressJapanese: place.addressJapanese, name: place.name,
                        city: day.city.nonEmpty, inJapan: PlaceLookup.isJapan(zone: place.zone), isStay: false))
                }
            }
        }
        return result
    }

    /// Looks up every place still without coordinates (once per launch each) and stores what is found.
    func resolveMissing(store: TripStore) async {
        guard !isWorking, let trip = store.trip else { return }
        let needs = Self.needs(in: trip).filter { !attempted.contains($0.placeId) }
        guard !needs.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        var updates: [TripStore.PlaceLocation] = []
        for need in needs {
            attempted.insert(need.placeId)
            let found = await lookUp(need)
            facts[need.placeId] = PlaceFacts(station: found.station, rules: Self.rulesVersion)
            guard let match = found.match else { continue }
            matches[need.placeId] = match
            updates.append(.init(placeId: need.placeId, match: match))
        }
        save()
        if !updates.isEmpty { store.setPlaceLocations(updates) }
        // A ride's stations now on the map: a journey that skipped the ride is planned again
        // from its arrival station (the day views plan it).
        store.dropStaleRideJourneys()
    }

    /// Records a match chosen elsewhere (the Confirm screen) so its name can be shown later.
    func record(_ match: PlaceMatch, forPlaceId placeId: String) {
        matches[placeId] = match
        save()
    }

    /// `airport:NRT:t2` (see `Airport.placeKey`).
    static func airportKey(_ airport: Airport) -> String { airport.placeKey }

    /// The stored match for an airport. One that lies somewhere else (an older build held every
    /// airport lookup to Japan, so Changi Terminal 3 was stored as Haneda Terminal 3) counts as
    /// none, so it is looked up again; it is judged by the airport's listed pin, or by the zone
    /// its flight lands in when given (`AirportPins.accepts`).
    func airport(_ airport: Airport, arrivalZone: String? = nil) -> PlaceMatch? {
        guard let match = matches[Self.airportKey(airport)] else { return nil }
        guard AirportPins.pin(for: airport) != nil || arrivalZone != nil else { return match }
        let at = JourneyCoordinate(lat: match.latitude, lon: match.longitude)
        return AirportPins.accepts(at, for: airport, arrivalZone: arrivalZone) ? match : nil
    }

    /// Finds an airport once per launch; later calls use the stored match. Whether to search in
    /// Japan comes from the airport (its code, else the zone its flight lands in); `inJapan` is
    /// only the caller's guess for an airport neither tells.
    func resolveAirport(_ airport: Airport, inJapan: Bool, arrivalZone: String? = nil) async {
        let key = Self.airportKey(airport)
        guard self.airport(airport, arrivalZone: arrivalZone) == nil, !attempted.contains(key) else { return }
        attempted.insert(key)
        let japan = AirportPins.pin(for: airport) != nil || arrivalZone != nil
            ? AirportPins.isInJapan(airport, arrivalZone: arrivalZone) : inJapan
        if let match = await PlaceLookup.lookUpAirport(airport, inJapan: japan, arrivalZone: arrivalZone) {
            matches[key] = match
            save()
        }
    }

    private func lookUp(_ need: Need) async -> PlaceLookup.Resolution {
        if need.isStation {
            return PlaceLookup.Resolution(match: await TrainStationLookup.find(need.name, near: need.near), station: nil)
        }
        if need.inJapan {
            return await PlaceLookup.resolve(address: need.address, addressJapanese: need.addressJapanese, name: need.name,
                                             city: need.city, nameIsSearchable: !need.isStay)
        }
        let match = await PlaceLookup.lookUp(address: need.address, addressJapanese: need.addressJapanese, name: need.name,
                                             city: need.city, inJapan: false, nameIsSearchable: !need.isStay)
        return PlaceLookup.Resolution(match: match, station: nil)
    }

    // MARK: Checking stored pins again

    /// The version of the lookup rules. A place last looked up with older rules is looked up
    /// again once (`recheckStored`). 2: hyphenated towns, stations, exits and landmarks (Nov 2026).
    static let rulesVersion = 2
    /// A new answer replaces a stored pin only when it is at least this far from it.
    static let replaceMeters = 500.0

    /// What the check needs to know about one place's pin.
    func pinCheck(for place: Place, label: String, city: String?, coordinate: JourneyCoordinate? = nil,
                  match candidate: PlaceMatch? = nil) -> RoutePlaceCheck {
        let match = candidate ?? matches[place.id]
        var areas: [String] = []
        if let address = place.address, let area = PlaceLookup.area(fromAddress: address) { areas.append(area) }
        if let city, !city.isEmpty { areas.append(city) }
        return RoutePlaceCheck(
            label: label, name: place.name,
            coordinate: coordinate ?? place.lat.flatMap { lat in place.lon.map { JourneyCoordinate(lat: lat, lon: $0) } },
            query: [match?.query, place.name].compactMap { $0 }.joined(separator: " "), matchedName: match?.name,
            expectedAreas: areas, station: station(for: place.id), isOwnerSet: place.isOwnerSet)
    }

    /// Once per launch: places whose pin came from a lookup with older rules (never one the
    /// owner set) are looked up again. A new answer that is more than 500 m from the stored pin
    /// and passes the pin check replaces it, and the journeys to and from the place are planned
    /// again (one the owner changed is only checked again). Either way the station the text names
    /// is remembered, so the route check can say "Check this pin". First, a journey whose start
    /// is not at the airport its key names (`EffectiveTrip.journeysFromWrongAirport`) is planned again.
    func recheckStored(store: TripStore, coordinator: JourneyCoordinator) async {
        guard !rechecked else { return }
        rechecked = true
        // After any lookup still running (places without coordinates come first).
        for _ in 0..<60 where isWorking { try? await Task.sleep(for: .seconds(1)) }
        guard !isWorking, let trip = store.trip else { rechecked = false; return }
        // Journeys planned from a wrong airport pin (Haneda T3 for a landing at Changi T3) are
        // planned again from the right one; one the person changed is only checked again.
        for itemId in trip.journeysFromWrongAirport() {
            if store.trip?.journeys[itemId]?.hasOwnerLegs == true {
                await coordinator.recheck(itemId, store: store, resolver: self)
            } else {
                await coordinator.replan(itemId, store: store, resolver: self)
            }
        }
        // Ride stations are found by their own rules (`TrainStations`), not checked as venues.
        let due = Self.lookups(in: trip).filter { need in
            guard !need.isStation, let place = trip.places[need.placeId], place.hasCoordinates, !place.isOwnerSet else { return false }
            return (facts[need.placeId]?.rules ?? 0) < Self.rulesVersion
        }
        guard !due.isEmpty else { return }
        isWorking = true
        var moved: [String] = []
        var checked: [String] = []
        for need in due {
            let found = await lookUp(need)
            facts[need.placeId] = PlaceFacts(station: found.station, rules: Self.rulesVersion)
            checked.append(need.placeId)
            guard let latest = store.trip, let place = latest.places[need.placeId], !place.isOwnerSet,
                  let lat = place.lat, let lon = place.lon, let match = found.match, !match.isApproximate else { continue }
            let new = JourneyCoordinate(lat: match.latitude, lon: match.longitude)
            let distance = JourneyCoordinate(lat: lat, lon: lon).distance(to: new)
            let check = pinCheck(for: place, label: need.isStay ? "stay" : "meeting point", city: need.city, coordinate: new,
                                 match: match)
            guard distance > Self.replaceMeters, RouteCheck.pinLooksRight(check) else { continue }
            matches[need.placeId] = match
            store.setPlaceLocations([.init(placeId: need.placeId, match: match)])
            moved.append(need.placeId)
        }
        save()
        isWorking = false
        // Plan again what leads to or from a moved pin; check again what touches any looked-at place.
        var replanned: Set<String> = []
        for placeId in moved {
            for itemId in store.trip?.journeyItemIds(touching: placeId) ?? [] where replanned.insert(itemId).inserted {
                if store.trip?.journeys[itemId]?.hasOwnerLegs == true {
                    await coordinator.recheck(itemId, store: store, resolver: self)
                } else {
                    await coordinator.replan(itemId, store: store, resolver: self)
                }
            }
        }
        for placeId in checked {
            for itemId in store.trip?.journeyItemIds(touching: placeId) ?? [] where !replanned.contains(itemId) {
                replanned.insert(itemId)
                await coordinator.recheck(itemId, store: store, resolver: self)
            }
        }
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(matches).write(to: file, options: .atomic)
        if let factsFile { try? JSONEncoder().encode(facts).write(to: factsFile, options: .atomic) }
    }
}

/// What a lookup learnt about a place besides its pin.
struct PlaceFacts: Codable, Equatable, Sendable {
    /// The station the place's text names, where it is.
    var station: NamedStation?
    /// The version of the lookup rules (`PlaceResolver.rulesVersion`).
    var rules: Int
}
