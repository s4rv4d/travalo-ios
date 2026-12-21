import Foundation

/// An offset in metres from an origin on a local flat projection (east and north). Good to well
/// under a metre within a few kilometres, which is all a walk needs.
public struct LocalOffset: Sendable, Hashable {
    public var east: Double
    public var north: Double

    public init(east: Double, north: Double) {
        self.east = east
        self.north = north
    }

    public var length: Double { (east * east + north * north).squareRoot() }
}

/// A point along a walking route to show in AR.
public struct RouteWaypoint: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// A point on a straight stretch, every `spacing` metres.
        case path
        /// A bend of the route (at least `turnDegrees`).
        case turn
        /// The end of the walk.
        case destination
    }

    public var coordinate: JourneyCoordinate
    /// Metres from the start of the route.
    public var metersAlong: Double
    public var kind: Kind

    public init(coordinate: JourneyCoordinate, metersAlong: Double, kind: Kind) {
        self.coordinate = coordinate
        self.metersAlong = metersAlong
        self.kind = kind
    }
}

/// Geometry for AR walking guidance: bearings, local offsets, a route cut into waypoints, which
/// waypoint is next, and a smoothed position from noisy GPS fixes.
public enum WalkWaypoints {
    public static let defaultSpacing = 20.0
    public static let defaultTurnDegrees = 30.0

    // MARK: Bearings and offsets

    /// Initial great-circle bearing from `a` to `b`, degrees clockwise from true north, 0..<360.
    public static func bearing(from a: JourneyCoordinate, to b: JourneyCoordinate) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dl = (b.lon - a.lon) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The signed change of direction from bearing `from` to bearing `to`, -180...180 (positive is
    /// a right turn).
    public static func turnAngle(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// Metres per degree of latitude and of longitude at `latitude` (WGS 84 series).
    static func metersPerDegree(atLatitude latitude: Double) -> (lat: Double, lon: Double) {
        let phi = latitude * .pi / 180
        let lat = 111_132.92 - 559.82 * cos(2 * phi) + 1.175 * cos(4 * phi)
        let lon = 111_412.84 * cos(phi) - 93.5 * cos(3 * phi)
        return (lat, lon)
    }

    /// Where `coordinate` is from `origin`, in metres east and north.
    public static func offset(of coordinate: JourneyCoordinate, from origin: JourneyCoordinate) -> LocalOffset {
        let m = metersPerDegree(atLatitude: (coordinate.lat + origin.lat) / 2)
        return LocalOffset(east: (coordinate.lon - origin.lon) * m.lon, north: (coordinate.lat - origin.lat) * m.lat)
    }

    /// The coordinate `offset` metres from `origin`; the inverse of `offset(of:from:)`.
    public static func coordinate(at offset: LocalOffset, from origin: JourneyCoordinate) -> JourneyCoordinate {
        // Two passes so the mid-latitude scale matches the one `offset(of:from:)` uses.
        var m = metersPerDegree(atLatitude: origin.lat)
        var lat = origin.lat + offset.north / m.lat
        m = metersPerDegree(atLatitude: (lat + origin.lat) / 2)
        lat = origin.lat + offset.north / m.lat
        return JourneyCoordinate(lat: lat, lon: origin.lon + offset.east / m.lon)
    }

    // MARK: Waypoints

    /// Drops points that add nothing (Douglas-Peucker, `tolerance` metres) and repeated points.
    public static func simplify(_ route: [JourneyCoordinate], tolerance: Double = 3) -> [JourneyCoordinate] {
        var points: [JourneyCoordinate] = []
        for c in route where points.last.map({ $0.distance(to: c) > 0.5 }) ?? true { points.append(c) }
        guard points.count > 2, let origin = points.first else { return points }
        let xy = points.map { offset(of: $0, from: origin) }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            let a = xy[first], b = xy[last]
            var worst = (index: -1, distance: 0.0)
            for i in (first + 1)..<last {
                let d = distanceToSegment(xy[i], a, b)
                if d > worst.distance { worst = (i, d) }
            }
            if worst.distance > tolerance {
                keep[worst.index] = true
                stack.append((first, worst.index))
                stack.append((worst.index, last))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    private static func distanceToSegment(_ p: LocalOffset, _ a: LocalOffset, _ b: LocalOffset) -> Double {
        let dx = b.east - a.east, dy = b.north - a.north
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? ((p.east - a.east) * dx + (p.north - a.north) * dy) / len2 : 0
        t = min(max(t, 0), 1)
        let x = a.east + t * dx - p.east, y = a.north + t * dy - p.north
        return (x * x + y * y).squareRoot()
    }

    /// The route cut into waypoints: its start, a point every `spacing` metres, every bend of at
    /// least `turnDegrees`, and the destination. A plain point closer than 40 % of `spacing` to a
    /// bend or the destination is dropped, so arrows do not bunch up.
    public static func waypoints(
        along route: [JourneyCoordinate], spacing: Double = defaultSpacing, turnDegrees: Double = defaultTurnDegrees
    ) -> [RouteWaypoint] {
        let points = simplify(route)
        guard let start = points.first else { return [] }
        guard points.count >= 2 else { return [RouteWaypoint(coordinate: start, metersAlong: 0, kind: .destination)] }
        let spacing = max(spacing, 1)
        let minGap = spacing * 0.4
        var result = [RouteWaypoint(coordinate: start, metersAlong: 0, kind: .path)]
        var along = 0.0
        var lastEmitted = 0.0

        func dropCrowdedPathPoint() {
            if result.count > 1, result[result.count - 1].kind == .path, along - lastEmitted < minGap {
                result.removeLast()
            }
        }

        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let length = a.distance(to: b)
            var next = lastEmitted + spacing
            while next < along + length - 0.01 {
                let t = (next - along) / length
                let c = JourneyCoordinate(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
                result.append(RouteWaypoint(coordinate: c, metersAlong: next, kind: .path))
                lastEmitted = next
                next += spacing
            }
            along += length
            if i + 1 == points.count - 1 {
                dropCrowdedPathPoint()
                result.append(RouteWaypoint(coordinate: b, metersAlong: along, kind: .destination))
            } else {
                let angle = turnAngle(from: bearing(from: a, to: b), to: bearing(from: b, to: points[i + 2]))
                if abs(angle) >= turnDegrees {
                    dropCrowdedPathPoint()
                    result.append(RouteWaypoint(coordinate: b, metersAlong: along, kind: .turn))
                    lastEmitted = along
                }
            }
        }
        return result
    }

    /// The index of the next waypoint to walk to, never going back from `current` and never past
    /// the destination. A waypoint counts as passed when the person is within `passRadius` of it,
    /// or (when near the route) is level with it or beyond along the line through the waypoints.
    public static func nextIndex(
        at location: JourneyCoordinate, waypoints: [RouteWaypoint], current: Int, passRadius: Double = 8,
        nearRouteMeters: Double = 30
    ) -> Int {
        guard !waypoints.isEmpty else { return 0 }
        let last = waypoints.count - 1
        var index = min(max(current, 0), last)
        let line = waypoints.map(\.coordinate)
        var cumulative = [0.0]
        for (a, b) in zip(line, line.dropFirst()) { cumulative.append(cumulative[cumulative.count - 1] + a.distance(to: b)) }
        let progress = WalkGuidance.progress(at: location, route: line, steps: [])
        let nearRoute = progress.metersOffRoute <= nearRouteMeters
        while index < last {
            let levelOrBeyond = nearRoute && cumulative[index] <= progress.metersAlong + 2
            if levelOrBeyond || location.distance(to: waypoints[index].coordinate) <= passRadius {
                index += 1
            } else {
                break
            }
        }
        return index
    }
}

/// A position smoothed from GPS fixes: each fix is weighed by its accuracy against how far the
/// estimate could have moved since the last one (a one-dimensional Kalman filter per axis).
public struct PositionSmoother: Sendable {
    public private(set) var estimate: JourneyCoordinate?
    /// Variance of the estimate, in square metres.
    private var variance = 0.0
    private var time: Date?
    /// How fast the true position may drift, metres a second (walking pace for a person, a little
    /// for an AR world origin).
    public var speedAllowance: Double

    public init(speedAllowance: Double = 1.5) {
        self.speedAllowance = speedAllowance
    }

    /// One standard deviation of the estimate, in metres.
    public var accuracy: Double? { estimate == nil ? nil : variance.squareRoot() }

    public mutating func reset() {
        estimate = nil
        variance = 0
        time = nil
    }

    /// Adds a fix with horizontal `accuracy` (metres) taken at `date`; returns the new estimate.
    @discardableResult
    public mutating func add(_ coordinate: JourneyCoordinate, accuracy: Double, at date: Date) -> JourneyCoordinate {
        let measured = max(accuracy, 1)
        guard let estimate, let time else {
            self.estimate = coordinate
            variance = measured * measured
            self.time = date
            return coordinate
        }
        let dt = max(0, date.timeIntervalSince(time))
        let grown = variance + (speedAllowance * dt) * (speedAllowance * dt)
        let gain = grown / (grown + measured * measured)
        let delta = WalkWaypoints.offset(of: coordinate, from: estimate)
        let moved = WalkWaypoints.coordinate(at: LocalOffset(east: delta.east * gain, north: delta.north * gain), from: estimate)
        self.estimate = moved
        variance = (1 - gain) * grown
        self.time = date
        return moved
    }
}
