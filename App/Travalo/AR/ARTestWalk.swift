import CoreLocation
import Foundation
import MapKit
import TripCore

/// Settings > Test AR walk: the model behind the sheet. A test walk is two points and Apple's
/// walking route between them, wrapped in the same `JourneyLeg` / `DayStep` a real walk step
/// carries, so `ARWalkView` opens it exactly as it opens a walk from a journey.
enum ARTestWalk {
    static let legId = "ar-test-walk"
    static let itemId = "ar-test"
    private static let savedKey = "TravaloARTestLast"

    // MARK: Build-setting prefill

    /// `TravaloARTestFrom` / `TravaloARTestTo` (build settings TRAVALO_AR_TEST_FROM / _TO).
    static func seed(_ key: String) -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("$(") ? "" : trimmed
    }

    static var seedFrom: String { seed("TravaloARTestFrom") }
    static var seedTo: String { seed("TravaloARTestTo") }

    // MARK: Last route

    /// One end of a test walk: a searched place, or the phone's own position.
    struct End: Codable, Equatable {
        var name: String
        var detail: String?
        var latitude: Double
        var longitude: Double
        var isMyLocation = false

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
        var journeyCoordinate: JourneyCoordinate { JourneyCoordinate(lat: latitude, lon: longitude) }
    }

    struct Saved: Codable, Equatable {
        var from: End?
        var to: End?
        var fromQuery: String
        var toQuery: String
        /// The build-setting prefill this was saved under: a changed prefill wins over the saved route.
        var seedFrom: String
        var seedTo: String
    }

    static func loadSaved(defaults: UserDefaults = .standard) -> Saved? {
        defaults.data(forKey: savedKey).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    static func save(_ saved: Saved, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: savedKey) }
    }

    // MARK: The leg and step

    /// `id` keeps another ad-hoc walk (a walk to a toilet or bin) apart from the test walk's route.
    static func leg(from: End, to: End, id: String = legId) -> JourneyLeg {
        JourneyLeg(
            id: id, kind: .walk, status: .active, source: .mapkit,
            from: JourneyStop(name: from.name, lat: from.latitude, lon: from.longitude),
            to: JourneyStop(name: to.name, lat: to.latitude, lon: to.longitude))
    }

    /// The step and day context `ARWalkView` takes, around an otherwise empty trip.
    static func stepAndContext(from: End, to: End, legId: String = legId, now: Date = Date()) -> (DayStep, DayContext) {
        let leg = leg(from: from, to: to, id: legId)
        let step = DayStep(id: leg.id, kind: .leg(leg, itemId: itemId, index: 0))
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let date = CalendarDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1)
            ?? CalendarDate(year: 2026, month: 1, day: 1)!
        let day = Day(id: "ar-test-day", date: date, city: "", zone: TimeZone.current.identifier)
        let trip = EffectiveTrip(name: "AR test", packVersion: 0, title: "AR test", days: [day], items: [:])
        return (step, DayContext(trip: trip, day: day, now: now))
    }
}

extension PlaceLookup {
    /// Free-text place search around `center` (the phone's position), not held to any country.
    static func searchNearby(_ query: String, near center: CLLocation?, limit: Int = 5) async -> [PlaceMatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = [.address, .pointOfInterest]
        if let center {
            request.region = MKCoordinateRegion(center: center.coordinate, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
        }
        return await withCheckedContinuation { continuation in
            MKLocalSearch(request: request).start { response, _ in
                let matches = (response?.mapItems ?? []).prefix(limit).map { item in
                    PlaceMatch(
                        name: item.name ?? text,
                        formattedAddress: (item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
                            ?? item.address?.fullAddress).map(withoutRepeats),
                        latitude: item.location.coordinate.latitude,
                        longitude: item.location.coordinate.longitude,
                        isApproximate: false, query: text)
                }
                continuation.resume(returning: Array(matches))
            }
        }
    }
}
