import CoreLocation
import Foundation
import MapKit
import Observation
import TripCore

/// A walking route worked out by Apple Maps, kept as plain values so it can be stored.
struct StoredWalkRoute: Codable, Equatable, Sendable {
    var points: [JourneyCoordinate]
    var steps: [WalkStep]
    var meters: Double
    var seconds: Double
    var computedAt: Date

    var minutes: Int { max(1, Int((seconds / 60).rounded())) }
}

/// Walking routes per journey leg (`MKDirections.calculate`, walking), cached in
/// `User/walk-routes.json` so a leg's route still shows with no signal. A route worked out again
/// from where the person is (after leaving the route) is kept in memory only.
@MainActor
@Observable
final class WalkingRoutes {
    private(set) var cache: [String: StoredWalkRoute] = [:]
    /// Routes from the live location, by leg id.
    private(set) var live: [String: StoredWalkRoute] = [:]
    /// Leg keys whose last refresh failed (offline): the stored route is shown as "Saved route".
    private(set) var refreshFailed: Set<String> = []
    private var inFlight: Set<String> = []
    private let file: URL?

    init(file: URL? = (try? TripFiles.standard())?.userDirectory.appendingPathComponent("walk-routes.json")) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String: StoredWalkRoute].self, from: data) {
            cache = stored
        }
    }

    /// The cache key: the leg and its two ends, so a changed station gets a new route.
    static func key(for leg: JourneyLeg) -> String? {
        guard let a = leg.from?.coordinate, let b = leg.to?.coordinate else { return nil }
        return String(format: "%@|%.5f,%.5f>%.5f,%.5f", leg.id, a.lat, a.lon, b.lat, b.lon)
    }

    /// The stored route for a leg.
    func route(for leg: JourneyLeg) -> StoredWalkRoute? {
        Self.key(for: leg).flatMap { cache[$0] }
    }

    /// The route to draw: one from the live location if there is one, else the stored one.
    func shownRoute(for leg: JourneyLeg) -> StoredWalkRoute? {
        live[leg.id] ?? route(for: leg)
    }

    func isSavedOnly(_ leg: JourneyLeg) -> Bool {
        Self.key(for: leg).map { refreshFailed.contains($0) } ?? false
    }

    /// Works the leg's route out unless one younger than `maxAge` is stored. Keeps the old one
    /// (marked as saved) when Apple Maps cannot be reached.
    func refresh(_ leg: JourneyLeg, maxAge: TimeInterval = 7 * 86_400) async {
        guard let key = Self.key(for: leg), let from = leg.from?.clCoordinate, let to = leg.to?.clCoordinate else { return }
        if let cached = cache[key], Date().timeIntervalSince(cached.computedAt) < maxAge, !refreshFailed.contains(key) { return }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        if let route = await Self.compute(from: from, to: to) {
            // One stored route per leg: drop the one for its old ends.
            for old in cache.keys where old != key && old.hasPrefix(leg.id + "|") { cache[old] = nil }
            cache[key] = route
            refreshFailed.remove(key)
            save()
        } else {
            refreshFailed.insert(key)
        }
    }

    /// Works the route out again from `location` (the person left the route). Returns false offline.
    @discardableResult
    func recompute(_ leg: JourneyLeg, from location: CLLocationCoordinate2D) async -> Bool {
        guard let to = leg.to?.clCoordinate, !inFlight.contains("live:" + leg.id) else { return false }
        inFlight.insert("live:" + leg.id)
        defer { inFlight.remove("live:" + leg.id) }
        guard let route = await Self.compute(from: location, to: to) else { return false }
        live[leg.id] = route
        return true
    }

    /// Forgets the route worked out from a live location for a leg (a test walk starts fresh).
    func clearLive(_ legId: String) { live[legId] = nil }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: file, options: .atomic)
    }

    nonisolated private static func stored(_ route: MKRoute) -> StoredWalkRoute {
        let polyline = route.polyline
        let mapPoints = polyline.points()
        let points = (0..<polyline.pointCount).map { JourneyCoordinate(mapPoints[$0].coordinate) }
        let steps = route.steps.map { WalkStep(instructions: $0.instructions, distanceMeters: $0.distance) }
        return StoredWalkRoute(points: points, steps: steps, meters: route.distance, seconds: route.expectedTravelTime,
                               computedAt: Date())
    }

    static func compute(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> StoredWalkRoute? {
        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        request.transportType = .walking
        return await withCheckedContinuation { continuation in
            MKDirections(request: request).calculate { response, _ in
                continuation.resume(returning: response?.routes.first.map(Self.stored))
            }
        }
    }
}
