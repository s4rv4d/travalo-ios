import CoreLocation
import Foundation
import Observation

/// "When In Use" location, asked for only when it is first useful: the first tap on Directions,
/// or opening Now on a travel day. Used for "how long from where I am" estimates.
@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var authorization: CLAuthorizationStatus
    private(set) var location: CLLocation?
    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Screens that want positions as the phone moves (the "Go home" pill), counted.
    private var watchers = 0

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if isAuthorized { manager.requestLocation() }
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    /// A position no older than 15 minutes, when permission is granted.
    var freshLocation: CLLocation? {
        guard isAuthorized, let location, Date().timeIntervalSince(location.timestamp) < 15 * 60 else { return nil }
        return location
    }

    /// Asks once. Returns when the person has answered (at once when they already have).
    func requestPermissionIfNeeded() async {
        guard authorization == .notDetermined else {
            refresh()
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            manager.requestWhenInUseAuthorization()
        }
    }

    /// Asks for a new position when permission is granted.
    func refresh() {
        if isAuthorized { manager.requestLocation() }
    }

    /// Positions as the phone moves (every 50 m, at about 100 m accuracy), while at least one
    /// watcher wants them. Foreground only: this manager never runs in the background, and the
    /// watchers stop when the app leaves the screen.
    func startWatching() {
        watchers += 1
        if watchers == 1 { applyWatching() }
    }

    func stopWatching() {
        guard watchers > 0 else { return }
        watchers -= 1
        if watchers == 0 { applyWatching() }
    }

    private func applyWatching() {
        if watchers > 0, isAuthorized {
            manager.distanceFilter = 50
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            manager.distanceFilter = kCLDistanceFilterNone
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(status) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.location = last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        authorization = status
        if isAuthorized { manager.requestLocation() }
        applyWatching()
        guard status != .notDetermined else { return }
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}
