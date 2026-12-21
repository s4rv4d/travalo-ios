import CoreLocation
import Foundation
import MapKit
import TripCore

/// Stations near a place, from Apple's `MKLocalSearch` (points of interest of the public
/// transport category, held to a region around the place), ranked by walking distance.
@MainActor
enum StationFinder {
    /// Radius searched around a place.
    static let radiusMeters = 1500.0

    /// Stations near `coordinate`, best first (see `JourneyRules.rankStations`). Walking
    /// distances are worked out for the closest few. `preferredNameParts` favours an airport's
    /// own station. Empty when nothing is found or Apple Maps cannot be reached.
    static func nearby(
        _ coordinate: CLLocationCoordinate2D, preferredNameParts: [String] = [], radius: Double = radiusMeters
    ) async -> [JourneyRules.StationCandidate] {
        let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        var stops: [JourneyStop] = []
        for query in ["station", "駅"] {
            stops += await search(query, region: region, required: true)
        }
        // An airport's own station can sit a little outside the circle around the airport pin.
        if !preferredNameParts.isEmpty {
            let wider = MKCoordinateRegion(center: coordinate, latitudinalMeters: 8000, longitudinalMeters: 8000)
            let query = preferredNameParts.map { $0.capitalized }.joined(separator: " ") + " Station"
            stops += await search(query, region: wider, required: true)
        }
        let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let place = JourneyStop(name: "", lat: coordinate.latitude, lon: coordinate.longitude)
        let closest = stops
            .filter { stop in
                guard let c = stop.coordinate else { return false }
                let d = here.distance(from: CLLocation(latitude: c.lat, longitude: c.lon))
                return d <= radius * 1.4 || matchesAll(stop.name, preferredNameParts)
            }
        // Walking distance for the closest few and for every name match.
        let ordered = closest.sorted { ($0.distance(to: place) ?? .infinity) < ($1.distance(to: place) ?? .infinity) }
        var candidates: [JourneyRules.StationCandidate] = []
        for (index, stop) in ordered.enumerated() {
            var walk: Double?
            if index < 6 || matchesAny(stop.name, preferredNameParts), let c = stop.coordinate {
                walk = await walkingMeters(from: coordinate, to: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon))
            }
            candidates.append(.init(stop: stop, walkMeters: walk))
        }
        return JourneyRules.rankStations(candidates, near: place, preferredNameParts: preferredNameParts)
    }

    /// Stations by name ("Chofu", "調布駅"), in Japan, closest to `near` first.
    static func search(name: String, near: CLLocationCoordinate2D?) async -> [JourneyStop] {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let region = near.map { MKCoordinateRegion(center: $0, latitudinalMeters: 60_000, longitudinalMeters: 60_000) }
            ?? PlaceLookup.japan
        var found = await search(text, region: region, required: true)
        if found.isEmpty, !text.lowercased().contains("station"), !text.contains("駅") {
            found = await search(text + " Station", region: region, required: true)
        }
        if found.isEmpty { found = await search(text, region: PlaceLookup.japan, required: true) }
        guard let near else { return found }
        let anchor = JourneyStop(name: "", lat: near.latitude, lon: near.longitude)
        return found.sorted { ($0.distance(to: anchor) ?? .infinity) < ($1.distance(to: anchor) ?? .infinity) }
    }

    private static func matchesAll(_ name: String, _ parts: [String]) -> Bool {
        !parts.isEmpty && parts.allSatisfy { name.lowercased().contains($0.lowercased()) }
    }

    private static func matchesAny(_ name: String, _ parts: [String]) -> Bool {
        parts.contains { name.lowercased().contains($0.lowercased()) && $0.lowercased() != "airport" }
    }

    private static func search(_ query: String, region: MKCoordinateRegion, required: Bool) async -> [JourneyStop] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        request.region = region
        if required { request.regionPriority = .required }
        return await withCheckedContinuation { continuation in
            MKLocalSearch(request: request).start { response, _ in
                let stops = (response?.mapItems ?? []).map { item in
                    JourneyStop(
                        name: item.name ?? query, lat: item.location.coordinate.latitude,
                        lon: item.location.coordinate.longitude, isStation: true)
                }
                continuation.resume(returning: stops)
            }
        }
    }

    /// Walking distance by Apple's route, nil when it cannot be worked out.
    static func walkingMeters(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> Double? {
        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        request.transportType = .walking
        return await withCheckedContinuation { continuation in
            MKDirections(request: request).calculateETA { response, _ in
                continuation.resume(returning: response?.distance)
            }
        }
    }
}
