import Foundation

// Following an active step with the phone's location: how far along a ride the person is (by
// the live position snapped to the line, or by the timetable when there is no usable fix, as
// underground), and when a step's end is reached. Pure: the app passes the fix and the clock.

/// One location fix, as the app hands it over.
public struct LocationFix: Sendable, Hashable {
    public var coordinate: JourneyCoordinate
    /// Horizontal accuracy in metres (negative when invalid).
    public var accuracy: Double
    /// Seconds since the fix was taken, by the real clock.
    public var age: TimeInterval

    public init(coordinate: JourneyCoordinate, accuracy: Double, age: TimeInterval) {
        self.coordinate = coordinate
        self.accuracy = accuracy
        self.age = age
    }

    /// Fresh and precise enough to place the person on a line.
    public var isUsable: Bool {
        accuracy >= 0 && accuracy <= RideTracking.poorAccuracyMeters && age <= RideTracking.staleSeconds
    }
}

/// Where the person is along a ride.
public struct RideProgress: Sendable, Hashable {
    public enum Source: Sendable, Hashable {
        /// From the live position on the line.
        case live
        /// Estimated from the scheduled times (no usable fix).
        case timetable
    }

    public var source: Source
    /// Stations still to reach, the person's own included; 0 once there.
    public var stopsToGo: Int
    /// The next station the train reaches (the person's own when it is the next one).
    public var nextStop: JourneyStop?
    /// 0 at boarding, 1 at the alighting station.
    public var fraction: Double

    public init(source: Source, stopsToGo: Int, nextStop: JourneyStop?, fraction: Double) {
        self.source = source
        self.stopsToGo = stopsToGo
        self.nextStop = nextStop
        self.fraction = fraction
    }

    /// The next stop is where to get off.
    public var getOffNext: Bool { stopsToGo == 1 }
}

public enum RideTracking {
    /// A fix older than this does not place the person (two minutes underground, say).
    public static let staleSeconds: TimeInterval = 120
    /// A fix less precise than this does not place the person.
    public static let poorAccuracyMeters = 300.0
    /// A station counts as reached once the position on the line is within this of it.
    public static let stationMeters = 60.0
    /// Further than this from the line, the fix is not on this ride.
    public static let offLineMeters = 1000.0
    /// Within this of a step's end, the step is done.
    public static let arrivalMeters = 80.0

    /// Progress along a ride: from a usable fix snapped to the ride's line (its geometry, else
    /// the stations joined up) when every station has coordinates, else from the timetable.
    /// Nil when neither works (no usable fix and no times).
    public static func progress(of leg: JourneyLeg, fix: LocationFix?, now: Date) -> RideProgress? {
        guard leg.kind == .ride else { return nil }
        let stations = leg.intermediateStops + (leg.to.map { [$0] } ?? [])
        if let fix, fix.isUsable, let live = live(leg, stations: stations, fix: fix) { return live }
        return timetable(leg, stations: stations, now: now)
    }

    private static func live(_ leg: JourneyLeg, stations: [JourneyStop], fix: LocationFix) -> RideProgress? {
        let points = stations.compactMap(\.coordinate)
        guard !stations.isEmpty, points.count == stations.count else { return nil }
        var line = leg.routeCoordinates
        if line.count < 2 { line = (leg.from?.coordinate.map { [$0] } ?? []) + points }
        guard line.count >= 2 else { return nil }
        let here = WalkGuidance.progress(at: fix.coordinate, route: line, steps: [])
        guard here.metersOffRoute <= offLineMeters else { return nil }
        let total = WalkGuidance.length(of: line)
        let along = points.map { WalkGuidance.progress(at: $0, route: line, steps: []).metersAlong }
        let toGo = along.indices.filter { along[$0] > here.metersAlong + stationMeters }
        // Within reach of the last station by the line: arrived.
        return RideProgress(source: .live, stopsToGo: toGo.count, nextStop: toGo.first.map { stations[$0] },
                            fraction: total > 0 ? min(1, max(0, here.metersAlong / total)) : 0)
    }

    private static func timetable(_ leg: JourneyLeg, stations: [JourneyStop], now: Date) -> RideProgress? {
        guard let departs = leg.departs?.instant, let arrives = leg.arrives?.instant, arrives > departs else { return nil }
        let times: [Date?] = leg.intermediateStops.map { $0.arrives?.instant } + (leg.to != nil ? [arrives] : [])
        let toGo: [Int]
        if times.allSatisfy({ $0 != nil }) {
            toGo = times.indices.filter { times[$0]! > now }
        } else {
            // No times for the stops: only the end is known.
            toGo = now < arrives ? [stations.count - 1] : []
        }
        let fraction = min(1, max(0, now.timeIntervalSince(departs) / arrives.timeIntervalSince(departs)))
        return RideProgress(source: .timetable, stopsToGo: now < departs ? stations.count : toGo.count,
                            nextStop: (now < departs ? stations.indices.first : toGo.first).map { stations[$0] },
                            fraction: fraction)
    }

    /// The step's end is reached: a usable fix within `arrivalMeters` of it.
    public static func hasArrived(at end: JourneyCoordinate, fix: LocationFix) -> Bool {
        fix.isUsable && fix.coordinate.distance(to: end) <= arrivalMeters
    }

    /// Best accuracy while walking or within two stops of getting off; coarse (about 100 m)
    /// for the rest of a ride.
    public static func wantsBestAccuracy(kind: JourneyLegKind, progress: RideProgress?) -> Bool {
        guard kind == .ride else { return true }
        guard let progress else { return true }
        return progress.stopsToGo <= 2
    }
}
