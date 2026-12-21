import CoreLocation
import Foundation
import MapKit
import TripCore

// Finding a place in Japan the way a person would check it. The questions come from
// `PlaceText.queries` (the address written the way Apple's search reads it, the station and its
// exit, the landmark "in front of" which people meet, the name with the city); each answer is
// judged by `PlacePick` (an address answer in another town, an answer far from the station the
// text names or far from the day's city, another campus); the first good answer wins, and the
// named station itself is the last resort.
//
// Why: "1-24-2 Nishi-Shinjuku, Shinjuku-ku, Tokyo" (the Fuji-Q bus stop at Shinjuku's West Exit)
// was answered with 24-2 Shinjuku 1-chōme, 1.7 km east near Akebonobashi, because Apple's address
// search drops the "Nishi-" of a hyphenated town. Asked as "1-24-2 Nishishinjuku, Shinjuku, Tokyo"
// it answers the bus stop.

extension PlaceLookup {
    /// What a lookup found: the match, and the station the place's text names (kept for the
    /// "Check this pin" rule).
    struct Resolution {
        var match: PlaceMatch?
        var station: NamedStation?
    }

    /// Looks a place in Japan up with the checks above. `nameIsSearchable` is false for a stay
    /// (its listing title is no place name): its station is not looked for and a match by name is
    /// approximate.
    static func resolve(address: String?, addressJapanese: String?, name: String, city: String?,
                        nameIsSearchable: Bool) async -> Resolution {
        let text = [name, address ?? ""].joined(separator: " ")
        let cityArea = city.flatMap { TransitNames.area(in: [$0]) }
        var station: NamedStation?
        if nameIsSearchable, let stationName = PlaceText.stationName(in: text) {
            station = await StationFinder.named(stationName, near: cityArea?.center.cl).map {
                NamedStation(name: stationName, coordinate: JourneyCoordinate(lat: $0.lat ?? 0, lon: $0.lon ?? 0))
            }
        }
        var queries = PlaceText.queries(name: name, address: address, city: city)
        if let japanese = addressJapanese?.nonEmpty {
            let index = queries.lastIndex(where: { $0.kind == .address }).map { $0 + 1 } ?? 0
            queries.insert(PlaceQuery(text: japanese, kind: .address), at: index)
        }
        if !nameIsSearchable { queries.removeAll { $0.kind == .stationExit || $0.kind == .landmark || $0.kind == .station } }
        // Where it should be. A station the text names says it better than an address, which
        // may be the activity's own (the park a bus goes to, not the bus stop).
        let expected = station != nil ? [city].compactMap { $0 } : [address.flatMap(area(fromAddress:)), city].compactMap { $0 }
        // Near the station when one is named, else in the day's city.
        let nearby: MKCoordinateRegion? = station.map {
            MKCoordinateRegion(center: $0.coordinate.cl, latitudinalMeters: 4000, longitudinalMeters: 4000)
        } ?? cityArea.map {
            let span = ($0.radiusMeters + RouteCheck.placeToleranceMeters) * 2
            return MKCoordinateRegion(center: $0.center.cl, latitudinalMeters: span, longitudinalMeters: span)
        }
        var firstAnswer: (PlacePick.Candidate, PlaceMatch)?
        for query in queries {
            for (candidate, match) in await answers(to: query, station: station, region: nearby, nameIsSearchable: nameIsSearchable) {
                if firstAnswer == nil { firstAnswer = (candidate, match) }
                if PlacePick.rejection(candidate, station: station, expectedAreas: expected) == nil {
                    return Resolution(match: match, station: station)
                }
            }
        }
        // Nothing passed: the first answer, as before, marked approximate when it was doubted.
        guard var match = firstAnswer?.1 else { return Resolution(match: nil, station: station) }
        match.isApproximate = true
        return Resolution(match: match, station: station)
    }

    /// One question's answers, as candidates to judge and the matches they would store.
    private static func answers(to query: PlaceQuery, station: NamedStation?, region: MKCoordinateRegion?,
                                nameIsSearchable: Bool) async -> [(PlacePick.Candidate, PlaceMatch)] {
        var matches: [PlaceMatch]
        switch query.kind {
        case .address:
            matches = await search(query.text, kind: .address, inJapan: true)
            if matches.isEmpty { matches = await search(query.text, kind: nil, inJapan: true) }
            matches = matches.map { match in
                var match = match
                // Approximate when the address names only an area, or when what was found is
                // only an area (a postcode or a ward) because the street was not recognised.
                match.isApproximate = isVague(query.text) || isVague(match.formattedAddress ?? match.name)
                return match
            }
        case .stationExit, .landmark, .name:
            matches = await search(query.text, kind: .venue, inJapan: true, limit: query.kind == .stationExit ? 6 : 3,
                                   region: region)
            if query.kind == .stationExit, let station, let exit = PlaceText.exitName(in: query.text) {
                // The exit itself before a shop named after it.
                matches = matches.enumerated().sorted { a, b in
                    let sa = PlacePick.exitScore(name: a.element.name, station: station.name, exit: exit)
                    let sb = PlacePick.exitScore(name: b.element.name, station: station.name, exit: exit)
                    return sa != sb ? sa > sb : a.offset < b.offset
                }.map(\.element)
            }
            // A stay found only by its name is a guess.
            if query.kind == .name, !nameIsSearchable { matches = matches.map { var m = $0; m.isApproximate = true; return m } }
        case .station:
            guard let station else { return [] }
            matches = [PlaceMatch(name: station.name + " Station", formattedAddress: nil, latitude: station.coordinate.lat,
                                  longitude: station.coordinate.lon, isApproximate: true, query: query.text)]
        }
        return matches.map { match in
            (PlacePick.Candidate(query: query, name: match.name, formattedAddress: match.formattedAddress,
                                 coordinate: JourneyCoordinate(lat: match.latitude, lon: match.longitude)), match)
        }
    }
}

extension StationFinder {
    /// The station called `name` ("Shinjuku"), nearest `near`: one whose name is exactly that
    /// station first ("Shinjuku Station", not "Nishi-shinjuku Station").
    static func named(_ name: String, near: CLLocationCoordinate2D?) async -> JourneyStop? {
        let found = await search(name: name, near: near)
        let key = TransitNames.stationKey(name)
        return found.first { TransitNames.stationKey($0.name) == key }
            ?? found.first { TransitNames.stationKey($0.name).hasPrefix(key) }
            ?? found.first
    }
}
