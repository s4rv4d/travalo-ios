import CoreLocation
import Foundation
import TripCore

/// Finds a booked ride's station on the map: Apple's station search for the name a ticket prints
/// ("新宿", "Kawaguchiko Station"), judged by `TrainStations.pick` (the same station name, near
/// its listed pin when it has one, nearest the trip's places around the ride). Nil when nothing
/// passes: the station is then left for the person to pick, never put at a city centre.
@MainActor
enum TrainStationLookup {
    static func find(_ name: String, near: [JourneyCoordinate]) async -> PlaceMatch? {
        let query = TrainStations.searchName(name)
        guard !query.isEmpty else { return nil }
        let anchor = near.first?.cl ?? TrainStations.pin(for: name)?.coordinate.cl
        var candidates = await StationFinder.search(name: query, near: anchor)
        // The name as printed too, when it differs ("下吉田" for a ticket printed in Japanese).
        let printed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if TrainStations.pick(candidates, for: name, near: near).map({ TrainStations.accepts($0, for: name) }) != true,
           printed != query, !printed.isEmpty {
            candidates += await StationFinder.search(name: printed, near: anchor)
        }
        guard let stop = TrainStations.pick(candidates, for: name, near: near), let lat = stop.lat, let lon = stop.lon else {
            return nil
        }
        return PlaceMatch(name: stop.name, formattedAddress: nil, latitude: lat, longitude: lon, isApproximate: false, query: name)
    }

    /// A station the person picked from the station list, as a match to keep.
    static func match(for stop: JourneyStop, query: String) -> PlaceMatch? {
        guard let lat = stop.lat, let lon = stop.lon else { return nil }
        return PlaceMatch(name: stop.name, formattedAddress: nil, latitude: lat, longitude: lon, isApproximate: false,
                          query: query, pickedByPerson: true)
    }
}
