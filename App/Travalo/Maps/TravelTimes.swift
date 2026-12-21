import CoreLocation
import Foundation
import MapKit
import Observation
import TripCore

/// A travel time worked out by Apple Maps.
struct TravelEstimate: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case transit, walking, driving }

    var minutes: Int
    var mode: Mode
    var computedAt: Date
    /// The last try to refresh it failed (offline, say), so this is the older value.
    var refreshFailed = false

    /// Older than six hours, or a refresh failed: shown with "Estimate".
    var isStale: Bool { refreshFailed || Date().timeIntervalSince(computedAt) > 6 * 3600 }

    /// "About 1 h 10 by train", "About 12 min on foot".
    var text: String {
        let duration: String
        if minutes < 60 {
            duration = "\(max(minutes, 1)) min"
        } else {
            let rest = minutes % 60
            duration = rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(String(format: "%02d", rest))"
        }
        return "About \(duration) " + modeText
    }

    var modeText: String {
        switch mode {
        case .transit: return "by train"
        case .walking: return "on foot"
        case .driving: return "by car"
        }
    }

    var symbol: String {
        switch mode {
        case .transit: return "tram.fill"
        case .walking: return "figure.walk"
        case .driving: return "car.fill"
        }
    }
}

/// Where a travel time is measured from.
struct TravelOrigin: Equatable {
    /// Cache key part: a place id, `airport:NRT`, or `here:35.76,140.39` (rounded to about 1 km).
    var key: String
    var coordinate: CLLocationCoordinate2D
    /// "from where you are", "from Narita airport".
    var label: String

    static func == (a: TravelOrigin, b: TravelOrigin) -> Bool {
        a.key == b.key && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }

    static func here(_ location: CLLocation) -> TravelOrigin {
        let c = location.coordinate
        return TravelOrigin(
            key: String(format: "here:%.2f,%.2f", c.latitude, c.longitude), coordinate: c, label: "from where you are")
    }
}

/// Travel times from Apple Maps (`MKDirections.calculateETA`): public transport, on foot under
/// 1.5 km, by car when no public transport route is found. Cached on the phone by the pair of
/// places, so a value is still shown offline (marked "Estimate" once stale).
@MainActor
@Observable
final class TravelTimes {
    private(set) var cache: [String: TravelEstimate] = [:]
    private var inFlight: Set<String> = []
    private let file: URL?

    init(file: URL? = (try? TripFiles.standard())?.userDirectory.appendingPathComponent("travel-times.json")) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String: TravelEstimate].self, from: data) {
            cache = stored
        }
    }

    static func key(from origin: TravelOrigin, toPlaceId placeId: String) -> String { origin.key + ">" + placeId }

    func estimate(from origin: TravelOrigin, toPlaceId placeId: String) -> TravelEstimate? {
        cache[Self.key(from: origin, toPlaceId: placeId)]
    }

    /// Works the travel time out again unless a fresh one is cached. Keeps the old value (marked
    /// as stale) when Apple Maps cannot be reached.
    func refresh(from origin: TravelOrigin, to place: Place) async {
        guard let lat = place.lat, let lon = place.lon else { return }
        let key = Self.key(from: origin, toPlaceId: place.id)
        if let cached = cache[key], !cached.isStale { return }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }

        let destination = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        if let result = await Self.compute(from: origin.coordinate, to: destination) {
            cache[key] = TravelEstimate(minutes: result.minutes, mode: result.mode, computedAt: Date())
        } else if var old = cache[key] {
            old.refreshFailed = true
            cache[key] = old
        } else {
            return
        }
        save()
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: file, options: .atomic)
    }

    /// Public transport; on foot under 1.5 km; by car when public transport has no answer.
    static func compute(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> (minutes: Int, mode: TravelEstimate.Mode)? {
        let meters = CLLocation(latitude: from.latitude, longitude: from.longitude)
            .distance(from: CLLocation(latitude: to.latitude, longitude: to.longitude))
        if meters < 1500 {
            if let minutes = await eta(from: from, to: to, type: .walking) { return (minutes, .walking) }
            return (max(1, Int((meters / 80).rounded(.up))), .walking)
        }
        if let minutes = await eta(from: from, to: to, type: .transit) { return (minutes, .transit) }
        if let minutes = await eta(from: from, to: to, type: .automobile) { return (minutes, .driving) }
        return nil
    }

    /// Apple's public-transport time for a trip planned for `time`: arriving by it
    /// (`arrivalDate`) for a journey to a fixed time, else leaving after it (`departureDate`);
    /// now when it is past or nil. Nil when Apple has no answer. Used by the route check; not the
    /// Transitous plan.
    static func transitETA(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, time: JourneyPlanTime?) async -> Int? {
        let ahead = time.flatMap { $0.date > Date() ? $0 : nil }
        return await eta(from: from, to: to, type: .transit, time: ahead)
    }

    private static func eta(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, type: MKDirectionsTransportType,
                            time: JourneyPlanTime? = nil) async -> Int? {
        let request = MKDirections.Request()
        switch time {
        case .arriveBy(let date)?: request.arrivalDate = date
        case .departAfter(let date)?: request.departureDate = date
        case nil: break
        }
        request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        request.transportType = type
        return await withCheckedContinuation { continuation in
            MKDirections(request: request).calculateETA { response, _ in
                let seconds = response?.expectedTravelTime
                continuation.resume(returning: seconds.map { max(1, Int(($0 / 60).rounded())) })
            }
        }
    }
}
