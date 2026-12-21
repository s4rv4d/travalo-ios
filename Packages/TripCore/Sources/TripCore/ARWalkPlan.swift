import Foundation

/// A point in the AR world of compass mode (`ARWorldTrackingConfiguration`, world alignment
/// `.gravityAndHeading`): x is metres east, z is metres south, both from the world origin.
public struct ARGroundPoint: Sendable, Hashable {
    public var x: Double
    public var z: Double

    public init(x: Double, z: Double) {
        self.x = x
        self.z = z
    }

    public var length: Double { (x * x + z * z).squareRoot() }
}

/// Pure geometry and decisions behind AR walking guidance, kept out of ARKit so they can be tested:
/// where a coordinate lands in the AR world, which route to guide along, which tracking mode runs,
/// and the stage-by-stage status the AR screen shows.
public enum ARWalkPlan {
    // MARK: Coordinates in the AR world (compass mode)

    /// Where `coordinate` sits in the AR world whose origin is at `origin`: east is +x, north is -z.
    public static func worldPoint(of coordinate: JourneyCoordinate, origin: JourneyCoordinate) -> ARGroundPoint {
        let offset = WalkWaypoints.offset(of: coordinate, from: origin)
        return ARGroundPoint(x: offset.east, z: -offset.north)
    }

    /// The coordinate of the AR world origin, from a GPS fix of the person and where the camera
    /// is in that world at the same moment.
    public static func worldOrigin(person: JourneyCoordinate, camera: ARGroundPoint) -> JourneyCoordinate {
        WalkWaypoints.coordinate(at: LocalOffset(east: -camera.x, north: camera.z), from: person)
    }

    /// `target` pulled in to at most `maxDistance` from `camera`, in the same direction.
    public static func clamped(_ target: ARGroundPoint, from camera: ARGroundPoint, maxDistance: Double) -> ARGroundPoint {
        let dx = target.x - camera.x, dz = target.z - camera.z
        let distance = (dx * dx + dz * dz).squareRoot()
        guard distance > maxDistance, distance > 0 else { return target }
        let k = maxDistance / distance
        return ARGroundPoint(x: camera.x + dx * k, z: camera.z + dz * k)
    }

    /// The compass bearing (degrees clockwise from north, 0..<360) of a direction in the AR world,
    /// e.g. the camera's forward vector projected on the ground.
    public static func bearing(ofDirectionX x: Double, z: Double) -> Double? {
        guard (x * x + z * z) > 1e-6 else { return nil }
        let degrees = atan2(x, -z) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// "N", "NE", "E" … for a bearing in degrees.
    public static func compassPoint(_ bearing: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((normalized / 45).rounded()) % 8]
    }

    // MARK: The route to guide along

    /// GPS fixes less precise than this are not used to reshape the route.
    public static let joinAccuracyLimit = 65.0
    /// Further than this from the route, the AR route starts with a straight line from the person.
    public static let joinMeters = 40.0

    /// What the AR view guides along, after `plan`.
    public struct Route: Sendable, Equatable {
        public var points: [JourneyCoordinate]
        /// Metres of straight line added from the person to the route (nil when none was added).
        public var joinedMeters: Double?

        public init(points: [JourneyCoordinate], joinedMeters: Double?) {
            self.points = points
            self.joinedMeters = joinedMeters
        }
    }

    /// The route from `here`: a straight line to the nearest point of `route`, then the rest of
    /// `route` from there. A route of one point (or none) becomes a straight line to its end.
    public static func join(_ route: [JourneyCoordinate], from here: JourneyCoordinate) -> Route {
        guard let last = route.last else { return Route(points: [here], joinedMeters: nil) }
        guard route.count >= 2 else {
            return Route(points: [here, last], joinedMeters: here.distance(to: last))
        }
        // The nearest point on the route, on a flat projection around `here`.
        var best = (distance: Double.greatestFiniteMagnitude, segment: 0, point: route[0])
        for i in 0..<(route.count - 1) {
            let a = WalkWaypoints.offset(of: route[i], from: here)
            let b = WalkWaypoints.offset(of: route[i + 1], from: here)
            let dx = b.east - a.east, dy = b.north - a.north
            let len2 = dx * dx + dy * dy
            var t = len2 > 0 ? -(a.east * dx + a.north * dy) / len2 : 0
            t = min(max(t, 0), 1)
            let p = LocalOffset(east: a.east + t * dx, north: a.north + t * dy)
            if p.length < best.distance {
                best = (p.length, i, WalkWaypoints.coordinate(at: p, from: here))
            }
        }
        var points = [here]
        if best.point.distance(to: here) > 0.5 { points.append(best.point) }
        for c in route[(best.segment + 1)...] where c.distance(to: points[points.count - 1]) > 0.5 { points.append(c) }
        if points.count < 2 { points.append(last) }
        return Route(points: points, joinedMeters: best.distance)
    }

    /// The route to guide along from `base` (Apple Maps', stored, or a straight line from the walk's
    /// start; fewer than two points when the walk has no start). When the person is known well
    /// enough (`hereAccuracy` within `joinAccuracyLimit`) and is more than `joinMeters` off `base`,
    /// it starts from them with a straight line to the nearest point of `base`.
    public static func plan(base: [JourneyCoordinate], destination: JourneyCoordinate, here: JourneyCoordinate?,
                            hereAccuracy: Double?) -> Route {
        let hasRoute = base.count >= 2
        guard let here, (hereAccuracy ?? .infinity) <= joinAccuracyLimit else {
            // No start and no usable fix yet: only the destination until the person is known.
            return Route(points: hasRoute ? base : [destination], joinedMeters: nil)
        }
        guard hasRoute else { return Route(points: [here, destination], joinedMeters: nil) }
        let progress = WalkGuidance.progress(at: here, route: base, steps: [])
        guard progress.metersOffRoute > joinMeters else { return Route(points: base, joinedMeters: nil) }
        return join(base, from: here)
    }

    // MARK: Tracking mode

    public enum TrackingChoice: Sendable, Equatable {
        /// Geo tracking (`ARGeoTrackingConfiguration`).
        case geo
        /// World tracking aligned to gravity and the compass, waypoints placed from GPS.
        case compass(CompassReason)
    }

    public enum CompassReason: Sendable, Equatable {
        /// Still asking ARKit whether geo tracking works here (compass runs meanwhile).
        case checking
        case deviceUnsupported
        case noLocation
        /// ARKit says geo tracking is not offered at this location (most of the world, India included).
        case unavailableHere
        case notLocalized
        case geoLost
        case geoFailed
        case chosen
    }

    /// The mode to run once the device and the location are known. `availableHere` is ARKit's
    /// answer for the person's position (nil when it has not answered).
    public static func trackingChoice(deviceSupportsGeo: Bool, hasFix: Bool, availableHere: Bool?) -> TrackingChoice {
        guard deviceSupportsGeo else { return .compass(.deviceUnsupported) }
        guard hasFix else { return .compass(.noLocation) }
        switch availableHere {
        case true?: return .geo
        case false?: return .compass(.unavailableHere)
        case nil: return .compass(.checking)
        }
    }
}

// MARK: - Status stages

/// One line of the AR screen's status list.
public struct ARWalkStage: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case camera, location, position, heading, route, mode, tracking, arrows
    }

    public enum State: Int, Sendable, Comparable {
        case ok, waiting, warning, failed
        public static func < (a: State, b: State) -> Bool { a.rawValue < b.rawValue }
    }

    public var kind: Kind
    public var state: State
    public var text: String
    public var id: Kind { kind }

    public init(_ kind: Kind, _ state: State, _ text: String) {
        self.kind = kind
        self.state = state
        self.text = text
    }
}

/// What the AR screen knows, as plain values, for `ARWalkStatus.stages`.
public struct ARWalkStatus: Sendable, Equatable {
    public enum LocationAccess: Sendable, Equatable { case notDetermined, denied, approximate, precise }
    public enum Mode: Sendable, Equatable {
        case starting
        case geoLocalizing
        case geo
        case compass(ARWalkPlan.CompassReason)
        case unsupported
    }
    public enum Tracking: Sendable, Equatable {
        case notRunning
        case notAvailable
        case limited(String)
        case normal
        case interrupted
        case failed(String)
    }
    public enum RouteSource: Sendable, Equatable { case none, appleMaps, stored, straightLine }

    public var cameraAllowed = true
    public var location: LocationAccess = .notDetermined
    public var locationError: String?
    /// Seconds since AR started.
    public var elapsed: Double = 0
    public var fixAccuracy: Double?
    /// Compass accuracy in degrees; negative when the compass is uncalibrated.
    public var headingAccuracy: Double?
    public var headingAvailable = true
    /// Where the camera faces in the AR world (compass mode), degrees from north.
    public var cameraBearing: Double?
    public var route: RouteSource = .none
    public var routeMeters: Double?
    public var joinedMeters: Double?
    public var mode: Mode = .starting
    public var tracking: Tracking = .notRunning
    /// Arrows and the pin placed in the world (enabled and anchored).
    public var placed = 0
    /// Waypoints the route was cut into.
    public var waypointCount = 0
    /// Distance and bearing from the person to the next waypoint.
    public var nextDistance: Double?
    public var nextBearing: Double?

    public init() {}

    /// Fixes worse than this are flagged.
    public static let goodFixMeters = 20.0
    /// Compass worse than this (degrees) is flagged.
    public static let goodHeadingDegrees = 25.0
    /// No fix after this many seconds is flagged.
    public static let fixWaitSeconds = 15.0

    public var stages: [ARWalkStage] {
        [cameraStage, locationStage, positionStage, headingStage, routeStage, modeStage, trackingStage, arrowsStage]
    }

    /// The first stage that is not fine, else nil: the one the screen puts first.
    public var firstProblem: ARWalkStage? {
        stages.first { $0.state != .ok }
    }

    private var cameraStage: ARWalkStage {
        cameraAllowed ? ARWalkStage(.camera, .ok, "Camera allowed") : ARWalkStage(.camera, .failed, "Camera access is off")
    }

    private var locationStage: ARWalkStage {
        switch location {
        case .notDetermined: return ARWalkStage(.location, .waiting, "Location: asking permission")
        case .denied: return ARWalkStage(.location, .failed, "Location access is off")
        case .approximate: return ARWalkStage(.location, .warning, "Location is approximate: turn on Precise Location")
        case .precise: return ARWalkStage(.location, .ok, "Location: precise")
        }
    }

    private var positionStage: ARWalkStage {
        if let fixAccuracy {
            let meters = Int(fixAccuracy.rounded())
            return fixAccuracy <= Self.goodFixMeters
                ? ARWalkStage(.position, .ok, "GPS ±\(meters) m")
                : ARWalkStage(.position, .warning, "GPS weak ±\(meters) m: go outside, away from tall walls")
        }
        if let locationError { return ARWalkStage(.position, .failed, "No GPS fix: \(locationError)") }
        if elapsed > Self.fixWaitSeconds {
            return ARWalkStage(.position, .warning, "No GPS fix after \(Int(elapsed)) s: go outside")
        }
        return ARWalkStage(.position, .waiting, "Locating you…")
    }

    private var headingStage: ARWalkStage {
        guard headingAvailable else { return ARWalkStage(.heading, .warning, "No compass on this device") }
        let facing = cameraBearing.map { " · facing \(ARWalkPlan.compassPoint($0)) \(Int($0.rounded()))°" } ?? ""
        guard let headingAccuracy else { return ARWalkStage(.heading, .waiting, "Compass starting…" + facing) }
        if headingAccuracy < 0 {
            return ARWalkStage(.heading, .warning, "Compass needs calibrating: wave the phone in a figure 8" + facing)
        }
        let degrees = Int(headingAccuracy.rounded())
        return headingAccuracy <= Self.goodHeadingDegrees
            ? ARWalkStage(.heading, .ok, "Compass ±\(degrees)°" + facing)
            : ARWalkStage(.heading, .warning, "Compass weak ±\(degrees)°: move away from cars and metal" + facing)
    }

    private var routeStage: ARWalkStage {
        let length = routeMeters.map { " · " + WalkGuidance.distanceText($0) } ?? ""
        let joined = joinedMeters.map { " · straight \(WalkGuidance.distanceText($0)) from you to it" } ?? ""
        switch route {
        case .none: return ARWalkStage(.route, .waiting, "Route: waiting for a start point")
        case .appleMaps: return ARWalkStage(.route, .ok, "Apple Maps walking route" + length + joined)
        case .stored: return ARWalkStage(.route, .ok, "Saved walking route" + length + joined)
        case .straightLine:
            return ARWalkStage(.route, .warning, "No walking route: straight line to the destination" + length)
        }
    }

    private var modeStage: ARWalkStage {
        switch mode {
        case .starting: return ARWalkStage(.mode, .waiting, "AR: starting")
        case .geoLocalizing: return ARWalkStage(.mode, .waiting, "Geo AR: matching the buildings around you")
        case .geo: return ARWalkStage(.mode, .ok, "Geo AR: locked onto the buildings")
        case .unsupported: return ARWalkStage(.mode, .failed, "This device cannot run AR")
        case .compass(let reason):
            switch reason {
            case .checking: return ARWalkStage(.mode, .waiting, "Compass AR · checking Geo AR here…")
            case .deviceUnsupported: return ARWalkStage(.mode, .ok, "Compass AR (no Geo AR on this iPhone)")
            case .noLocation: return ARWalkStage(.mode, .ok, "Compass AR (no GPS fix to check Geo AR)")
            case .unavailableHere: return ARWalkStage(.mode, .ok, "Compass AR (Apple offers no Geo AR here)")
            case .notLocalized: return ARWalkStage(.mode, .ok, "Compass AR (Geo AR did not recognise the buildings)")
            case .geoLost: return ARWalkStage(.mode, .ok, "Compass AR (Geo AR lost the buildings)")
            case .geoFailed: return ARWalkStage(.mode, .ok, "Compass AR (Geo AR failed)")
            case .chosen: return ARWalkStage(.mode, .ok, "Compass AR (chosen)")
            }
        }
    }

    private var trackingStage: ARWalkStage {
        switch tracking {
        case .notRunning: return ARWalkStage(.tracking, .waiting, "Camera tracking: not started")
        case .notAvailable: return ARWalkStage(.tracking, .waiting, "Camera tracking: starting…")
        case .limited(let why): return ARWalkStage(.tracking, .warning, "Camera tracking limited: \(why)")
        case .normal: return ARWalkStage(.tracking, .ok, "Camera tracking OK")
        case .interrupted: return ARWalkStage(.tracking, .warning, "AR paused (interrupted)")
        case .failed(let why): return ARWalkStage(.tracking, .failed, "AR stopped: \(why)")
        }
    }

    private var arrowsStage: ARWalkStage {
        let next: String
        if let nextDistance, let nextBearing {
            next = " · next \(WalkGuidance.distanceText(nextDistance)) \(ARWalkPlan.compassPoint(nextBearing))"
        } else {
            next = ""
        }
        if placed > 0 { return ARWalkStage(.arrows, .ok, "\(placed) arrows placed" + next) }
        if waypointCount == 0 { return ARWalkStage(.arrows, .waiting, "Arrows: no route to place yet") }
        switch mode {
        case .compass where fixAccuracy == nil:
            return ARWalkStage(.arrows, .waiting, "Arrows wait for a GPS fix" + next)
        case .compass where tracking != .normal:
            return ARWalkStage(.arrows, .waiting, "Arrows wait for camera tracking" + next)
        case .geoLocalizing:
            return ARWalkStage(.arrows, .waiting, "Arrows wait for Geo AR" + next)
        default:
            return ARWalkStage(.arrows, .waiting, "Placing arrows…" + next)
        }
    }
}
