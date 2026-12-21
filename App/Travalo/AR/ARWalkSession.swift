import ARKit
import CoreLocation
import Observation
import RealityKit
import Synchronization
import TripCore
import UIKit

/// Runs AR walking guidance: picks geo tracking or the compass fallback, places the next few
/// waypoints of the route, advances as the person walks, and watches for a phone held up too long.
///
/// Modes:
/// - Geo AR (`ARGeoTrackingConfiguration`, `ARGeoAnchor`) where Apple has the area mapped and the
///   camera has localised against the buildings.
/// - Compass mode (`ARWorldTrackingConfiguration`, `.gravityAndHeading`: x east, y up, z south):
///   waypoints are placed from their offset to a smoothed GPS estimate of the world origin.
/// Compass mode starts at once (so the camera shows while ARKit is asked whether Geo AR works
/// here); Geo AR takes over only where ARKit says it is available (Japan, not India). Geo AR that
/// does not localise within `localiseTimeout`, or fails, falls back to compass mode; compass mode
/// tries geo AR again every `geoRetryInterval` when the area supports it.
@MainActor
@Observable
final class ARWalkSession: NSObject {
    enum Mode: Equatable {
        case starting
        /// Geo tracking runs and has not localised yet.
        case geoLocalizing
        case geo
        case compass
        /// No AR on this device.
        case unsupported
    }

    typealias CompassReason = ARWalkPlan.CompassReason

    static let localiseTimeout: TimeInterval = 20
    static let geoRetryInterval: TimeInterval = 180
    /// How many waypoints ahead are shown (the destination pin is always shown too).
    static let windowSize = 5
    /// Compass-mode content further than this is drawn at this distance, in the right direction.
    static let compassMaxDistance: Float = 120
    /// Info.plist `NSLocationTemporaryUsageDescriptionDictionary` key for precise location.
    static let fullAccuracyPurposeKey = "ARWalk"

    private(set) var mode: Mode = .starting
    private(set) var compassReason: CompassReason?
    /// True for a few seconds after switching to compass mode, to explain why.
    private(set) var showsCompassNotice = false
    private(set) var geoAccuracy: ARGeoTrackingStatus.Accuracy = .undetermined
    private(set) var geoStateReason: ARGeoTrackingStatus.StateReason = .none
    /// When geo tracking lost (or has not yet found) its localisation.
    private(set) var localizingSince: Date?
    private(set) var geoAvailableHere = false
    /// The smoothed position (best of geo tracking and GPS).
    private(set) var position: JourneyCoordinate?
    private(set) var positionAccuracy: Double?
    private(set) var gpsAccuracy: Double?
    /// Compass accuracy in degrees; nil or negative when unknown.
    private(set) var headingAccuracy: Double?
    private(set) var headingAvailable = true
    /// Where the camera faces in the AR world, degrees from north (rounded to 5°).
    private(set) var cameraBearing: Double?
    private(set) var locationAccess: ARWalkStatus.LocationAccess = .notDetermined
    private(set) var locationError: String?
    private(set) var tracking: ARWalkStatus.Tracking = .notRunning
    /// Whole seconds since start, counted only while there is no GPS fix.
    private(set) var secondsWithoutFix = 0.0
    /// Arrows and pin placed (enabled and anchored in the world).
    private(set) var placedCount = 0
    private(set) var waypoints: [RouteWaypoint] = []
    private(set) var nextIndex = 0
    /// True when compass mode has a position fix to place things from.
    private(set) var hasCompassOrigin = false
    /// The "lower your phone" prompt.
    private(set) var showsLowerPrompt = false
    /// The route guided along: `baseRoute`, started from the person when they are off it.
    private(set) var route: ARWalkRoute?

    /// A camera tracking hint ("Move the phone more slowly"), nil when tracking is fine.
    var trackingNote: String? {
        if case .limited(let why) = tracking { return why }
        return nil
    }

    /// The AR session stopped with an error (shown with a Restart button).
    var sessionError: String? {
        if case .failed(let why) = tracking { return why }
        return nil
    }

    @ObservationIgnored let arView: ARView?
    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private var baseRoute: ARWalkRoute?
    @ObservationIgnored private var plannedWithFix = false
    @ObservationIgnored private var lastPlan = Date.distantPast
    @ObservationIgnored private var nodes: [Int: Node] = [:]
    @ObservationIgnored private var pathRoot: AnchorEntity?
    @ObservationIgnored private var pathSegments: [ModelEntity] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var personSmoother = PositionSmoother(speedAllowance: 2)
    @ObservationIgnored private var originSmoother = PositionSmoother(speedAllowance: 0.05)
    @ObservationIgnored private var rawLocation: CLLocation?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var lastStatusUpdate = Date.distantPast
    @ObservationIgnored private var lastGeoFix = Date.distantPast
    @ObservationIgnored private var lastGeoQuery = Date.distantPast
    @ObservationIgnored private var lastCompassPlacement = Date.distantPast
    @ObservationIgnored private var compassSince: Date?
    @ObservationIgnored private var lastGeoAttempt: Date?
    @ObservationIgnored private var raisedWalkingSince: Date?
    @ObservationIgnored private var loweredSince: Date?
    @ObservationIgnored private var groundY: Float?
    @ObservationIgnored private var started = false

    private struct Node {
        var anchor: AnchorEntity
        var geoAnchor: ARGeoAnchor?
        var content: Entity
        var kind: RouteWaypoint.Kind
    }

    override init() {
        arView = ARWorldTrackingConfiguration.isSupported
            ? ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false) : nil
        super.init()
        arView?.session.delegate = self
        arView?.renderOptions.insert(.disableMotionBlur)
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.activityType = .fitness
        // Standing still to look around must not pause the fixes compass mode places arrows from.
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.headingFilter = 5
        updateLocationAccess()
    }

    /// Everything the status list shows, as plain values.
    var status: ARWalkStatus {
        var status = ARWalkStatus()
        status.location = locationAccess
        status.locationError = locationError
        status.elapsed = secondsWithoutFix
        status.fixAccuracy = gpsAccuracy
        status.headingAccuracy = headingAccuracy
        status.headingAvailable = headingAvailable
        status.cameraBearing = cameraBearing
        switch route?.source {
        case .appleMaps?: status.route = .appleMaps
        case .stored?: status.route = .stored
        case .straightLine?: status.route = (route?.points.count ?? 0) >= 2 ? .straightLine : .none
        case nil: status.route = .none
        }
        if let points = route?.points, points.count >= 2 { status.routeMeters = WalkGuidance.length(of: points) }
        status.joinedMeters = route?.joinedMeters
        switch mode {
        case .starting: status.mode = .starting
        case .geoLocalizing: status.mode = .geoLocalizing
        case .geo: status.mode = localizingSince == nil ? .geo : .geoLocalizing
        case .compass: status.mode = .compass(compassReason ?? .chosen)
        case .unsupported: status.mode = .unsupported
        }
        status.tracking = tracking
        status.placed = placedCount
        status.waypointCount = waypoints.count
        if let position, waypoints.indices.contains(nextIndex) {
            let next = waypoints[nextIndex].coordinate
            status.nextDistance = position.distance(to: next)
            status.nextBearing = WalkWaypoints.bearing(from: position, to: next)
        }
        return status
    }

    // MARK: Lifecycle

    func start(route: ARWalkRoute?) async {
        guard !started else { return }
        started = true
        startedAt = Date()
        setRoute(route)
        guard arView != nil else {
            mode = .unsupported
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        updateLocationAccess()
        locationManager.startUpdatingLocation()
        headingAvailable = CLLocationManager.headingAvailable()
        if headingAvailable { locationManager.startUpdatingHeading() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // The camera at once, in compass mode, while ARKit is asked whether Geo AR works here.
        runCompass(.checking)
        if locationManager.accuracyAuthorization == .reducedAccuracy {
            // Approximate location (kilometres off) cannot place arrows: ask for precise, once.
            // The answer arrives through `locationManagerDidChangeAuthorization`; the handler is
            // `@Sendable` so it carries no main-actor check, whichever queue calls it.
            let done: @Sendable ((any Error)?) -> Void = { _ in }
            locationManager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: Self.fullAccuracyPurposeKey,
                                                                      completion: done)
        }

        // A first fix (up to 8 s) to check where geo tracking works.
        var waited = 0.0
        while rawLocation == nil, waited < 8, started {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }
        guard started else { return }
        let supported = ARGeoTrackingConfiguration.isSupported
        var available: Bool?
        if supported, let fix = rawLocation {
            available = await GeoTrackingCheck.isAvailable(at: fix.coordinate) ?? false
            guard started else { return }
        }
        geoAvailableHere = available == true
        let choice = ARWalkPlan.trackingChoice(deviceSupportsGeo: supported, hasFix: rawLocation != nil, availableHere: available)
        // The person may have restarted or chosen a mode meanwhile.
        guard mode == .compass, compassReason == .checking else { return }
        switch choice {
        case .geo: runGeo()
        case .compass(let reason): settleCompass(reason)
        }
    }

    func stop() {
        guard started else { return }
        started = false
        timer?.invalidate()
        timer = nil
        arView?.session.pause()
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// A new or changed route (Apple Maps' route arrived, or it was worked out again).
    func setRoute(_ newRoute: ARWalkRoute?) {
        guard newRoute != baseRoute else { return }
        baseRoute = newRoute
        plannedWithFix = false
        replan()
    }

    /// Switches to compass mode now (the person chose it while geo AR was still looking).
    func useCompassNow() {
        guard mode == .geoLocalizing || mode == .geo else { return }
        runCompass(.chosen)
    }

    /// Tries geo AR again from compass mode.
    func retryGeo() {
        guard mode == .compass, geoAvailableHere else { return }
        runGeo()
    }

    /// Starts the camera tracking again (after an error, or to re-read the compass heading the
    /// compass-mode world is aligned to).
    func restart() {
        guard started, arView != nil else { return }
        tracking = .notRunning
        if mode == .geo || mode == .geoLocalizing {
            runGeo()
        } else {
            runCompass(compassReason ?? .chosen)
            showsCompassNotice = false
        }
    }

    func dismissLowerPrompt() {
        showsLowerPrompt = false
        raisedWalkingSince = Date()
    }

    // MARK: Modes

    private func runGeo() {
        guard let arView else { return }
        removeAllNodes()
        arView.session.run(ARGeoTrackingConfiguration(), options: [.resetTracking, .removeExistingAnchors])
        mode = .geoLocalizing
        compassReason = nil
        showsCompassNotice = false
        geoAccuracy = .undetermined
        tracking = .notAvailable
        localizingSince = Date()
        lastGeoAttempt = Date()
        groundY = nil
    }

    private func runCompass(_ reason: CompassReason) {
        guard let arView else { return }
        removeAllNodes()
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravityAndHeading
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        mode = .compass
        tracking = .notAvailable
        localizingSince = nil
        originSmoother.reset()
        hasCompassOrigin = false
        groundY = nil
        settleCompass(reason)
        syncNodes()
    }

    /// Records why compass mode runs (without restarting it).
    private func settleCompass(_ reason: CompassReason) {
        compassReason = reason
        showsCompassNotice = reason != .chosen && reason != .checking
        compassSince = Date()
    }

    private func geoStatusChanged(_ state: ARGeoTrackingStatus.State, _ accuracy: ARGeoTrackingStatus.Accuracy,
                                  _ reason: ARGeoTrackingStatus.StateReason) {
        guard mode == .geoLocalizing || mode == .geo else { return }
        geoAccuracy = accuracy
        geoStateReason = reason
        switch state {
        case .localized:
            localizingSince = nil
            if mode == .geoLocalizing {
                mode = .geo
                syncNodes()
            }
        case .notAvailable:
            // Only give up at once for a definite reason; anything else waits for the timeout.
            if reason == .notAvailableAtLocation || reason == .needLocationPermissions {
                geoAvailableHere = false
                runCompass(.unavailableHere)
            }
        case .initializing, .localizing:
            if localizingSince == nil { localizingSince = Date() }
        @unknown default:
            break
        }
    }

    private func sessionFailed(_ message: String) {
        guard started else { return }
        if mode == .geo || mode == .geoLocalizing {
            // Geo AR failing is not the end: compass mode needs only the camera and the compass.
            geoAvailableHere = false
            runCompass(.geoFailed)
        } else {
            tracking = .failed(message)
        }
    }

    private func interruptionEnded() {
        guard started else { return }
        // The world may have moved while the camera was off: compass mode starts its world again.
        if mode == .compass { restart() } else { tracking = .notAvailable }
    }

    // MARK: Route and progress

    /// Works out the route to guide along from `baseRoute` and the person's position.
    private func replan() {
        guard var planned = baseRoute else {
            route = nil
            rebuildWaypoints()
            return
        }
        let accuracy = mode == .geo && localizingSince == nil ? 5 : positionAccuracy
        let plan = ARWalkPlan.plan(base: planned.points, destination: planned.destination, here: position,
                                   hereAccuracy: accuracy)
        planned.points = plan.points
        planned.joinedMeters = plan.joinedMeters
        if position != nil, (accuracy ?? .infinity) <= ARWalkPlan.joinAccuracyLimit { plannedWithFix = true }
        lastPlan = Date()
        guard planned != route else { return }
        route = planned
        rebuildWaypoints()
    }

    private func rebuildWaypoints() {
        removeAllNodes()
        guard let route, route.points.count >= 2 else {
            waypoints = []
            nextIndex = 0
            return
        }
        waypoints = route.waypoints
        nextIndex = position.map { WalkWaypoints.nextIndex(at: $0, waypoints: waypoints, current: 0) } ?? 0
        syncNodes()
    }

    private func updateProgress(_ coordinate: JourneyCoordinate, accuracy: Double?) {
        position = coordinate
        positionAccuracy = accuracy
        if baseRoute != nil, (accuracy ?? (mode == .geo ? 5 : .infinity)) <= ARWalkPlan.joinAccuracyLimit {
            // First good fix, or well off the route with no new route for a while (Apple Maps may
            // not answer, as in India): start the route from here.
            let off = route.map { WalkGuidance.progress(at: coordinate, route: $0.points, steps: []).metersOffRoute }
            if !plannedWithFix || (off ?? 0) > WalkGuidance.offRouteMeters && Date().timeIntervalSince(lastPlan) > 20 {
                replan()
            }
        }
        guard !waypoints.isEmpty else { return }
        let next = WalkWaypoints.nextIndex(at: coordinate, waypoints: waypoints, current: nextIndex)
        if next != nextIndex {
            nextIndex = next
            syncNodes()
        }
    }

    private func locationUpdated(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0, started else { return }
        rawLocation = location
        gpsAccuracy = location.horizontalAccuracy
        locationError = nil
        let coordinate = JourneyCoordinate(location.coordinate)
        let smoothed = personSmoother.add(coordinate, accuracy: location.horizontalAccuracy, at: location.timestamp)
        if mode == .compass, tracking == .normal, let arView {
            // Where the world origin is, from this fix and where the camera is in the world.
            let camera = arView.cameraTransform.translation
            let origin = ARWalkPlan.worldOrigin(person: coordinate, camera: ARGroundPoint(x: Double(camera.x), z: Double(camera.z)))
            originSmoother.add(origin, accuracy: location.horizontalAccuracy, at: location.timestamp)
            if !hasCompassOrigin {
                hasCompassOrigin = true
                placeCompassNodes(animated: false)
            }
        }
        // Geo tracking's own position wins while it is fresh.
        if mode != .geo || Date().timeIntervalSince(lastGeoFix) > 3 {
            updateProgress(smoothed, accuracy: personSmoother.accuracy)
        }
    }

    private func geoFix(_ coordinate: JourneyCoordinate) {
        guard mode == .geo, localizingSince == nil else { return }
        lastGeoFix = Date()
        updateProgress(coordinate, accuracy: nil)
    }

    private func updateLocationAccess() {
        switch locationManager.authorizationStatus {
        case .notDetermined: locationAccess = .notDetermined
        case .denied, .restricted: locationAccess = .denied
        default: locationAccess = locationManager.accuracyAuthorization == .fullAccuracy ? .precise : .approximate
        }
    }

    private func locationFailed(_ error: Error) {
        guard let code = (error as? CLError)?.code else {
            locationError = error.localizedDescription
            return
        }
        switch code {
        case .locationUnknown: break // Transient: Core Location keeps trying.
        case .denied: locationError = "location access is off"
        case .headingFailure: headingAccuracy = -1
        default: locationError = "Core Location error \(code.rawValue)"
        }
    }

    // MARK: Nodes

    /// The waypoints on show: the next few and the destination.
    private var visibleIndices: [Int] {
        guard !waypoints.isEmpty else { return [] }
        let last = waypoints.count - 1
        let first = min(nextIndex, last)
        var indices = Array(first...min(last, first + Self.windowSize - 1))
        if indices.last != last { indices.append(last) }
        return indices
    }

    private func syncNodes() {
        guard let arView, mode == .geo || mode == .compass else { return }
        let visible = Set(visibleIndices)
        for (index, node) in nodes where !visible.contains(index) {
            remove(node)
            nodes[index] = nil
        }
        var added = false
        for index in visibleIndices where nodes[index] == nil {
            let waypoint = waypoints[index]
            let anchor: AnchorEntity
            var geoAnchor: ARGeoAnchor?
            if mode == .geo {
                let geo = ARGeoAnchor(coordinate: waypoint.coordinate.cl)
                arView.session.add(anchor: geo)
                anchor = AnchorEntity(anchor: geo)
                geoAnchor = geo
            } else {
                anchor = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
                anchor.isEnabled = false
                added = true
            }
            let content = waypoint.kind == .destination
                ? ARWalkScene.pin(name: route?.destinationName ?? "Destination")
                : ARWalkScene.chevron(turn: waypoint.kind == .turn)
            anchor.addChild(content)
            arView.scene.addAnchor(anchor)
            nodes[index] = Node(anchor: anchor, geoAnchor: geoAnchor, content: content, kind: waypoint.kind)
        }
        if pathRoot == nil {
            let root = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
            arView.scene.addAnchor(root)
            pathRoot = root
        }
        if added { placeCompassNodes(animated: false) }
    }

    private func remove(_ node: Node) {
        arView?.scene.removeAnchor(node.anchor)
        if let geo = node.geoAnchor { arView?.session.remove(anchor: geo) }
    }

    private func removeAllNodes() {
        for node in nodes.values { remove(node) }
        nodes = [:]
        if let pathRoot { arView?.scene.removeAnchor(pathRoot) }
        pathRoot = nil
        pathSegments = []
        placedCount = 0
    }

    /// Compass mode: puts each node where its coordinate is relative to the estimated world origin.
    private func placeCompassNodes(animated: Bool) {
        guard mode == .compass, let arView, let origin = originSmoother.estimate else { return }
        lastCompassPlacement = Date()
        let cameraTranslation = arView.cameraTransform.translation
        let camera = ARGroundPoint(x: Double(cameraTranslation.x), z: Double(cameraTranslation.z))
        for (index, node) in nodes where waypoints.indices.contains(index) {
            let point = ARWalkPlan.clamped(ARWalkPlan.worldPoint(of: waypoints[index].coordinate, origin: origin),
                                           from: camera, maxDistance: Double(Self.compassMaxDistance))
            let target = SIMD3<Float>(Float(point.x), 0, Float(point.z))
            if animated && node.anchor.isEnabled {
                node.anchor.move(to: Transform(translation: target), relativeTo: nil, duration: 0.8)
            } else {
                node.anchor.setPosition(target, relativeTo: nil)
            }
            node.anchor.isEnabled = true
        }
    }

    // MARK: Every frame (10 a second)

    private func tick() {
        guard started, let arView else { return }
        let now = Date()
        switch mode {
        case .geoLocalizing:
            if let since = localizingSince, now.timeIntervalSince(since) > Self.localiseTimeout { runCompass(.notLocalized) }
        case .geo:
            if let since = localizingSince, now.timeIntervalSince(since) > Self.localiseTimeout {
                runCompass(.geoLost)
            } else if localizingSince == nil, now.timeIntervalSince(lastGeoQuery) > 1 {
                lastGeoQuery = now
                Self.requestGeoLocation(arView.session, at: arView.cameraTransform.translation) { [weak self] coordinate in
                    guard let coordinate else { return }
                    Task { @MainActor in self?.geoFix(coordinate) }
                }
            }
        case .compass:
            if showsCompassNotice, let since = compassSince, now.timeIntervalSince(since) > 8 { showsCompassNotice = false }
            if hasCompassOrigin, now.timeIntervalSince(lastCompassPlacement) > 3 { placeCompassNodes(animated: true) }
            if geoAvailableHere, isPhoneRaised, let since = compassSince, now.timeIntervalSince(since) > Self.geoRetryInterval,
               now.timeIntervalSince(lastGeoAttempt ?? .distantPast) > Self.geoRetryInterval {
                runGeo()
                return
            }
        default:
            break
        }
        watchPhonePosture(now)
        layout()
        if now.timeIntervalSince(lastStatusUpdate) > 0.5 {
            lastStatusUpdate = now
            updateStatus(now)
        }
    }

    /// The slower-changing status values, twice a second (each change redraws the overlay).
    private func updateStatus(_ now: Date) {
        if gpsAccuracy == nil, let startedAt {
            let seconds = now.timeIntervalSince(startedAt).rounded(.down)
            if seconds != secondsWithoutFix { secondsWithoutFix = seconds }
        }
        let placed = nodes.values.filter { $0.anchor.isEnabled && $0.anchor.isAnchored }.count
        if placed != placedCount { placedCount = placed }
        var bearing: Double?
        if let arView, tracking == .normal || trackingNote != nil {
            let back = arView.cameraTransform.matrix.columns.2
            // The camera looks along its -z; on the ground plane of the AR world (x east, z south).
            bearing = ARWalkPlan.bearing(ofDirectionX: Double(-back.x), z: Double(-back.z)).map { ($0 / 5).rounded() * 5 }
            if bearing == 360 { bearing = 0 }
        }
        if bearing != cameraBearing { cameraBearing = bearing }
    }

    private var cameraPitchDegrees: Float {
        guard let arView else { return 0 }
        let back = arView.cameraTransform.matrix.columns.2
        return asin(max(-1, min(1, -back.y))) * 180 / .pi
    }

    private var isPhoneRaised: Bool { abs(cameraPitchDegrees) < 35 }

    /// Prompts to lower the phone after about 25 s of walking with it held up; hides the prompt
    /// once the phone points down.
    private func watchPhonePosture(_ now: Date) {
        let pitch = cameraPitchDegrees
        let walking = (rawLocation?.speed ?? 0) > 0.6
        if abs(pitch) < 35 {
            if walking, raisedWalkingSince == nil { raisedWalkingSince = now }
            if let since = raisedWalkingSince, now.timeIntervalSince(since) > 25 { showsLowerPrompt = true }
        } else {
            raisedWalkingSince = nil
        }
        if pitch < -50 {
            if loweredSince == nil { loweredSince = now }
            if let since = loweredSince, now.timeIntervalSince(since) > 1.5 { showsLowerPrompt = false }
        } else {
            loweredSince = nil
        }
    }

    /// Heights, directions and sizes of the visible nodes, and the path on the ground between them.
    private func layout() {
        guard let arView, !nodes.isEmpty else { return }
        let camera = arView.cameraTransform.translation
        let rawGround = camera.y - 1.45
        let ground = groundY.map { $0 * 0.95 + rawGround * 0.05 } ?? rawGround
        groundY = ground

        // Geo anchors whose altitude ARKit knows precisely sit on the real ground.
        var preciseGround: Set<UUID> = []
        if mode == .geo, let anchors = arView.session.currentFrame?.anchors {
            for case let geo as ARGeoAnchor in anchors where geo.altitudeSource == .precise { preciseGround.insert(geo.identifier) }
        }

        let indices = visibleIndices.filter { nodes[$0] != nil }
        var points: [(index: Int, position: SIMD3<Float>)] = []
        for index in indices {
            guard let node = nodes[index], node.anchor.isEnabled, node.anchor.isAnchored else { continue }
            var base = node.anchor.position(relativeTo: nil)
            if !(node.geoAnchor.map { preciseGround.contains($0.identifier) } ?? false) { base.y = ground }
            points.append((index, base))
        }

        for (offset, point) in points.enumerated() {
            guard let node = nodes[point.index] else { continue }
            let flat = SIMD2<Float>(point.position.x - camera.x, point.position.z - camera.z)
            let distance = simd_length(flat)
            if node.kind == .destination {
                node.content.setPosition(point.position, relativeTo: nil)
                node.content.setOrientation(simd_quatf(angle: 0, axis: [0, 1, 0]), relativeTo: nil)
                node.content.scale = SIMD3(repeating: min(max(distance / 12, 1), 6))
            } else {
                // Point towards the next waypoint on show (or away from the camera for the last).
                let target = offset + 1 < points.count ? points[offset + 1].position : point.position + SIMD3(flat.x, 0, flat.y)
                let dx = target.x - point.position.x, dz = target.z - point.position.z
                let yaw = (dx == 0 && dz == 0) ? 0 : atan2(-dx, -dz)
                var position = point.position
                position.y += ARWalkScene.chevronHeight
                node.content.setPosition(position, relativeTo: nil)
                node.content.setOrientation(simd_quatf(angle: yaw, axis: [0, 1, 0]), relativeTo: nil)
                node.content.scale = SIMD3(repeating: min(max(distance / 8, 1), 3))
            }
        }
        layoutPath(points.map(\.index), points.map(\.position), camera: camera, ground: ground)
    }

    /// The ground path: from under the camera to the next waypoint, then between consecutive ones.
    private func layoutPath(_ indices: [Int], _ positions: [SIMD3<Float>], camera: SIMD3<Float>, ground: Float) {
        guard let pathRoot else { return }
        var segments: [(SIMD3<Float>, SIMD3<Float>)] = []
        if let first = positions.first, indices.first == nextIndex {
            segments.append((SIMD3(camera.x, ground, camera.z), first))
        }
        for i in positions.indices.dropLast() where indices[i] + 1 == indices[i + 1] {
            segments.append((positions[i], positions[i + 1]))
        }
        while pathSegments.count < segments.count {
            let segment = ARWalkScene.pathSegment()
            pathRoot.addChild(segment)
            pathSegments.append(segment)
        }
        for (i, entity) in pathSegments.enumerated() {
            guard i < segments.count else {
                entity.isEnabled = false
                continue
            }
            let (a, b) = segments[i]
            let dx = b.x - a.x, dz = b.z - a.z
            let length = (dx * dx + dz * dz).squareRoot()
            // Too short to draw, or too long to lie flat on a ground we only estimate.
            guard length > 1, length < 80 else {
                entity.isEnabled = false
                continue
            }
            entity.isEnabled = true
            entity.setPosition(SIMD3((a.x + b.x) / 2, (a.y + b.y) / 2 + 0.01, (a.z + b.z) / 2), relativeTo: nil)
            entity.setOrientation(simd_quatf(angle: atan2(-dx, -dz), axis: [0, 1, 0]), relativeTo: nil)
            entity.scale = SIMD3(1, 1, length)
        }
    }

    // MARK: Callbacks off the main actor

    nonisolated private static func requestGeoLocation(
        _ session: ARSession, at point: SIMD3<Float>, _ done: @escaping @Sendable (JourneyCoordinate?) -> Void
    ) {
        session.getGeoLocation(forPoint: point) { coordinate, _, error in
            done(error == nil && CLLocationCoordinate2DIsValid(coordinate)
                 ? JourneyCoordinate(lat: coordinate.latitude, lon: coordinate.longitude) : nil)
        }
    }

    private func trackingChanged(_ state: ARWalkStatus.Tracking) {
        // An error stays on screen until the person restarts.
        if case .failed = tracking { return }
        tracking = state
    }

    nonisolated private static func describe(_ error: Error) -> String {
        let text = (error as NSError).localizedDescription
        guard let code = (error as? ARError)?.code else { return text }
        switch code {
        case .cameraUnauthorized: return "camera access is off"
        case .sensorUnavailable, .sensorFailed: return "the camera or motion sensors are unavailable (\(code.rawValue))"
        case .worldTrackingFailed: return "world tracking failed"
        case .unsupportedConfiguration: return "this iPhone cannot run this AR mode"
        case .locationUnauthorized: return "location access is off"
        case .geoTrackingNotAvailableAtLocation: return "Geo AR is not available here"
        case .geoTrackingFailed: return "Geo AR failed"
        default: return "\(text) (ARError \(code.rawValue))"
        }
    }
}

/// `ARGeoTrackingConfiguration.checkAvailability` from any actor. ARKit calls its handler on its
/// own queue: in Swift 6 a handler written inside a `@MainActor` method (a SwiftUI view's, say)
/// carries a main-actor check and traps there, so the handler is built here, outside any actor.
enum GeoTrackingCheck {
    /// ARKit's answer, or nil when it gives none within `timeout` seconds. Without a coordinate,
    /// the device's own position is checked.
    nonisolated static func isAvailable(at coordinate: CLLocationCoordinate2D?, timeout: TimeInterval = 10) async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            let once = ResumeOnce(continuation)
            let done: @Sendable (Bool, (any Error)?) -> Void = { available, _ in once.resume(available) }
            if let coordinate {
                ARGeoTrackingConfiguration.checkAvailability(at: coordinate, completionHandler: done)
            } else {
                ARGeoTrackingConfiguration.checkAvailability(completionHandler: done)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
        }
    }

    private final class ResumeOnce: Sendable {
        private let continuation: Mutex<CheckedContinuation<Bool?, Never>?>

        init(_ continuation: CheckedContinuation<Bool?, Never>) {
            self.continuation = Mutex(continuation)
        }

        func resume(_ value: Bool?) {
            continuation.withLock { $0.take() }?.resume(returning: value)
        }
    }
}

extension ARWalkSession: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didChange geoTrackingStatus: ARGeoTrackingStatus) {
        let state = geoTrackingStatus.state, accuracy = geoTrackingStatus.accuracy, reason = geoTrackingStatus.stateReason
        Task { @MainActor in self.geoStatusChanged(state, accuracy, reason) }
    }

    nonisolated func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let state: ARWalkStatus.Tracking
        switch camera.trackingState {
        case .normal:
            state = .normal
        case .notAvailable:
            state = .notAvailable
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: state = .limited("Move the phone more slowly")
            case .insufficientFeatures: state = .limited("Point the camera at the street and the buildings")
            case .initializing, .relocalizing: state = .limited("Hold the phone up and look around slowly")
            @unknown default: state = .limited("Hold the phone steady")
            }
        }
        Task { @MainActor in self.trackingChanged(state) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let message = Self.describe(error)
        Task { @MainActor in self.sessionFailed(message) }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        Task { @MainActor in self.trackingChanged(.interrupted) }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        Task { @MainActor in self.interruptionEnded() }
    }
}

extension ARWalkSession: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.locationUpdated(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let accuracy = newHeading.headingAccuracy
        Task { @MainActor in self.headingAccuracy = accuracy }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.updateLocationAccess() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.locationFailed(error) }
    }
}
