import CoreLocation
import Foundation
import Observation
import TripCore
import UserNotifications

/// Follows the active step with the phone's location, in the foreground and the background:
/// live updates only while a walk or ride is active (stopped otherwise), coarse accuracy on the
/// long part of a ride, a region around the step's end so arrival is noticed with the screen
/// off, a "get off at the next stop" notification one station early, and, unless the person
/// turned it off, moving on to the next step on arrival. Manual start and stop always win:
/// whatever the person starts becomes the step followed.
@MainActor
@Observable
final class StepTracker: NSObject, CLLocationManagerDelegate {
    static let autoAdvanceKey = "TravaloAutoAdvance"
    private static let askedAlwaysKey = "TravaloAskedAlwaysLocation"

    private(set) var authorization: CLAuthorizationStatus
    /// The latest fix while a step is followed.
    private(set) var location: CLLocation?
    /// Shows the explanation before the system's "Always" prompt.
    var showsAlwaysExplainer = false

    private let manager = CLLocationManager()
    private weak var store: TripStore?
    /// The leg followed now, by id, with the item it belongs to.
    private var followed: (itemId: String, leg: JourneyLeg)?
    private var notifiedGetOff: Set<String> = []
    private var advancing = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Mark the step done and start the next on arrival (Settings, on by default).
    var autoAdvance: Bool = UserDefaults.standard.object(forKey: StepTracker.autoAdvanceKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoAdvance, forKey: Self.autoAdvanceKey) }
    }

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    var isAlways: Bool { authorization == .authorizedAlways }
    var isAuthorized: Bool { authorization == .authorizedAlways || authorization == .authorizedWhenInUse }

    var statusText: String {
        switch authorization {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "While using the app"
        case .denied, .restricted: return "Off"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    // MARK: Permission (asked when a step is first started, never at launch)

    /// "While using" first; then, once, the explanation and the upgrade to "Always".
    func prepareForTracking() async {
        if authorization == .notDetermined {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
                manager.requestWhenInUseAuthorization()
            }
        }
        // The "get off" and "you've arrived" alerts are notifications.
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        if authorization == .authorizedWhenInUse, !UserDefaults.standard.bool(forKey: Self.askedAlwaysKey) {
            showsAlwaysExplainer = true
        }
    }

    /// The person read the explanation and wants to go on: the system's "Always" prompt.
    func requestAlways() {
        UserDefaults.standard.set(true, forKey: Self.askedAlwaysKey)
        showsAlwaysExplainer = false
        manager.requestAlwaysAuthorization()
    }

    func declineAlways() {
        UserDefaults.standard.set(true, forKey: Self.askedAlwaysKey)
        showsAlwaysExplainer = false
    }

    // MARK: Following the active step

    /// Called whenever the trip changes: follows the active walk or ride, or stops everything.
    func sync(store: TripStore) {
        self.store = store
        guard let active = store.trip?.activeLeg, active.leg.kind == .walk || active.leg.kind == .ride, isAuthorized else {
            stop()
            return
        }
        let changed = followed?.leg.id != active.leg.id
        followed = (active.itemId, active.leg)
        guard changed else { return }
        location = nil
        manager.activityType = active.leg.kind == .walk ? .fitness : .otherNavigation
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = active.leg.kind == .walk ? 5 : 25
        if manager.authorizationStatus == .authorizedAlways { manager.allowsBackgroundLocationUpdates = true }
        manager.startUpdatingLocation()
        monitorEnd(of: active.leg)
    }

    func stop() {
        followed = nil
        manager.stopUpdatingLocation()
        for region in manager.monitoredRegions where region.identifier.hasPrefix("travalo.step.") {
            manager.stopMonitoring(for: region)
        }
        if manager.allowsBackgroundLocationUpdates { manager.allowsBackgroundLocationUpdates = false }
        location = nil
    }

    /// A region of 80 m round the step's end (the alighting station, the end of the walk), so
    /// arrival is noticed in the background too.
    private func monitorEnd(of leg: JourneyLeg) {
        for region in manager.monitoredRegions where region.identifier.hasPrefix("travalo.step.") {
            manager.stopMonitoring(for: region)
        }
        guard let end = leg.to?.clCoordinate, CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let region = CLCircularRegion(center: end, radius: RideTracking.arrivalMeters, identifier: "travalo.step." + leg.id)
        region.notifyOnEntry = true
        region.notifyOnExit = false
        manager.startMonitoring(for: region)
    }

    /// The fix as TripCore reads it.
    static func fix(_ location: CLLocation?) -> LocationFix? {
        guard let location else { return nil }
        return LocationFix(coordinate: JourneyCoordinate(location.coordinate), accuracy: location.horizontalAccuracy,
                           age: Date().timeIntervalSince(location.timestamp))
    }

    private func handle(_ location: CLLocation) {
        self.location = location
        guard let store, let followed, let fix = Self.fix(location) else { return }
        let leg = followed.leg
        if leg.kind == .ride {
            let progress = RideTracking.progress(of: leg, fix: fix, now: store.now())
            manager.desiredAccuracy = RideTracking.wantsBestAccuracy(kind: .ride, progress: progress)
                ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
            if let progress, progress.getOffNext, !notifiedGetOff.contains(leg.id) {
                notifiedGetOff.insert(leg.id)
                notify(id: "getoff." + leg.id, title: "Get off at the next stop",
                       body: (leg.to?.name ?? "Your stop") + (leg.line.map { " · \($0)" } ?? ""))
            }
        }
        if let end = leg.to?.coordinate, RideTracking.hasArrived(at: end, fix: fix) { arrived(at: leg, itemId: followed.itemId) }
    }

    /// The step's end is reached: done, and the next step of the day starts (when allowed).
    private func arrived(at leg: JourneyLeg, itemId: String) {
        guard let store, autoAdvance, !advancing, store.trip?.activeLeg?.leg.id == leg.id else { return }
        advancing = true
        defer { advancing = false }
        let name = leg.to?.name ?? "your stop"
        guard let trip = store.trip, let (context, step) = DayContext.activeStep(in: trip, now: store.now()) else { return }
        store.markDone(step)
        let next = store.trip.flatMap { trip in
            DaySteps.nextStartable(after: step.id, in: DayContext(trip: trip, day: context.day, now: store.now()).steps, trip: trip)
        }
        if let next, next.leg != nil { store.start(next) }
        if leg.kind == .walk {
            notify(id: "arrived." + leg.id, title: "You've arrived at \(name)",
                   body: next.map { "Next: " + StepText.title($0, in: store.trip ?? trip) } ?? "That was the last step.")
        } else if let next, next.leg != nil {
            notify(id: "alighted." + leg.id, title: "Off at \(name)", body: "Next: " + StepText.title(next, in: store.trip ?? trip))
        }
        sync(store: store)
    }

    private func notify(id: String, title: String, body: String) {
        #if DEBUG
        print("TravaloStepNotification: \(title) | \(body)")
        #endif
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "travalo.step." + id, content: content, trigger: nil))
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if status != .notDetermined {
                let pending = self.waiters
                self.waiters = []
                for waiter in pending { waiter.resume() }
            }
            if let store = self.store {
                self.followed = nil
                self.sync(store: store)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.handle(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let id = region.identifier
        Task { @MainActor in
            guard let followed = self.followed, id == "travalo.step." + followed.leg.id else { return }
            self.arrived(at: followed.leg, itemId: followed.itemId)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
