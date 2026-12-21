import Foundation

/// One instruction of a walking route ("Turn right onto Meiji-dori", then 120 m).
public struct WalkStep: Codable, Sendable, Hashable {
    /// The manoeuvre at the start of the step. Can be empty for the first step.
    public var instructions: String
    /// Length of the step after the manoeuvre.
    public var distanceMeters: Double

    public init(instructions: String, distanceMeters: Double) {
        self.instructions = instructions
        self.distanceMeters = distanceMeters
    }
}

/// Where the person is along a walking route.
public struct WalkProgress: Sendable, Hashable {
    /// Metres walked along the route (the nearest point on it).
    public var metersAlong: Double
    /// Metres from the route.
    public var metersOffRoute: Double
    /// Metres left to the end.
    public var metersRemaining: Double
    /// The next manoeuvre ahead (an index into the steps), nil when none is left.
    public var upcomingStepIndex: Int?
    /// Metres to that manoeuvre.
    public var metersToUpcoming: Double?

    public init(metersAlong: Double, metersOffRoute: Double, metersRemaining: Double,
                upcomingStepIndex: Int?, metersToUpcoming: Double?) {
        self.metersAlong = metersAlong
        self.metersOffRoute = metersOffRoute
        self.metersRemaining = metersRemaining
        self.upcomingStepIndex = upcomingStepIndex
        self.metersToUpcoming = metersToUpcoming
    }
}

/// Turn-by-turn guidance on a walking route, as pure geometry: the nearest point on the route,
/// the next instruction ahead, and when to work the route out again.
public enum WalkGuidance {
    /// Further than this from the route, the route is worked out again from where the person is.
    public static let offRouteMeters = 60.0
    /// Closer than this to the end counts as arrived.
    public static let arrivedMeters = 25.0
    /// Further than this from the route, the person is not on this walk yet (still on the train,
    /// say): no guidance, no recalculation.
    public static let farMeters = 1000.0

    /// The route's total length in metres.
    public static func length(of route: [JourneyCoordinate]) -> Double {
        zip(route, route.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    /// Progress at `location`. Step positions come from the steps' distances, scaled to the
    /// route's drawn length so the two agree.
    public static func progress(at location: JourneyCoordinate, route: [JourneyCoordinate], steps: [WalkStep]) -> WalkProgress {
        guard route.count >= 2 else {
            let remaining = route.first.map { location.distance(to: $0) } ?? 0
            return WalkProgress(metersAlong: 0, metersOffRoute: remaining, metersRemaining: remaining,
                                upcomingStepIndex: nil, metersToUpcoming: nil)
        }
        // Local flat projection in metres around the location (fine at walking scale).
        let k = cos(location.lat * .pi / 180)
        func xy(_ c: JourneyCoordinate) -> (Double, Double) {
            ((c.lon - location.lon) * 111_320 * k, (c.lat - location.lat) * 110_574)
        }
        var best = (distance: Double.greatestFiniteMagnitude, along: 0.0)
        var cumulative = 0.0
        for (a, b) in zip(route, route.dropFirst()) {
            let (ax, ay) = xy(a), (bx, by) = xy(b)
            let dx = bx - ax, dy = by - ay
            let segment = (dx * dx + dy * dy).squareRoot()
            var t = segment > 0 ? -(ax * dx + ay * dy) / (segment * segment) : 0
            t = min(max(t, 0), 1)
            let px = ax + t * dx, py = ay + t * dy
            let distance = (px * px + py * py).squareRoot()
            if distance < best.distance { best = (distance, cumulative + t * segment) }
            cumulative += segment
        }
        let total = cumulative
        let starts = stepStarts(steps, routeLength: total)
        var upcoming: Int?
        for index in steps.indices where index > 0 && !steps[index].instructions.trimmingCharacters(in: .whitespaces).isEmpty {
            if starts[index] > best.along + 3 { upcoming = index; break }
        }
        return WalkProgress(
            metersAlong: best.along, metersOffRoute: best.distance, metersRemaining: max(0, total - best.along),
            upcomingStepIndex: upcoming, metersToUpcoming: upcoming.map { max(0, starts[$0] - best.along) })
    }

    /// Where each step's manoeuvre is, in metres from the start, scaled to `routeLength`.
    public static func stepStarts(_ steps: [WalkStep], routeLength: Double) -> [Double] {
        let sum = steps.reduce(0) { $0 + $1.distanceMeters }
        let scale = sum > 0 && routeLength > 0 ? routeLength / sum : 1
        var position = 0.0
        return steps.map { step in
            defer { position += step.distanceMeters * scale }
            return position
        }
    }

    /// True when the person is far enough from the route to work it out again.
    public static func isOffRoute(_ progress: WalkProgress) -> Bool {
        progress.metersOffRoute > offRouteMeters
    }

    /// True when the person is nowhere near this walk yet.
    public static func isFarAway(_ progress: WalkProgress) -> Bool {
        progress.metersOffRoute > farMeters
    }

    /// Work the route out again from where the person is: off the route, but near it, and not
    /// already at the end.
    public static func shouldRecalculate(_ progress: WalkProgress) -> Bool {
        isOffRoute(progress) && !isFarAway(progress) && progress.metersRemaining > arrivedMeters
    }

    /// The top banner: "In 120 m, turn right onto Meiji-dori", "You have arrived" (only when on
    /// the route), "Continue to the destination" when no turn is left; nil when the person is far
    /// from this walk (the app then shows how to reach its start).
    public static func bannerText(_ progress: WalkProgress, steps: [WalkStep]) -> String? {
        if isFarAway(progress) { return nil }
        if progress.metersRemaining < arrivedMeters, !isOffRoute(progress) { return "You have arrived" }
        guard let index = progress.upcomingStepIndex, let meters = progress.metersToUpcoming else {
            return "Continue to the destination"
        }
        let text = steps[index].instructions.trimmingCharacters(in: .whitespaces)
        let lowered = text.prefix(1).lowercased() + text.dropFirst()
        return meters < 10 ? text : "In \(distanceText(meters)), \(lowered)"
    }

    /// "40 m", "120 m", "1.2 km".
    public static func distanceText(_ meters: Double) -> String {
        if meters < 1000 {
            let rounded = (meters / 10).rounded() * 10
            return "\(Int(max(rounded, 10))) m"
        }
        let km = (meters / 100).rounded() / 10
        return km == km.rounded() ? "\(Int(km)) km" : String(format: "%.1f km", km)
    }
}
