import CoreLocation
import Foundation
import TripCore

/// What the AR view guides along: one walk leg's route, its turn instructions and where it ends.
struct ARWalkRoute: Equatable {
    enum Source: Equatable {
        /// Apple Maps' walking route, with turn instructions.
        case appleMaps
        /// The transit planner's geometry for the walk (no turn instructions).
        case stored
        /// A straight line to the destination (nothing better is known).
        case straightLine
    }

    var legId: String
    var points: [JourneyCoordinate]
    var steps: [WalkStep]
    var destination: JourneyCoordinate
    var destinationName: String
    var source: Source
    /// Metres of straight line the AR session added from the person to the route (they were off it).
    var joinedMeters: Double?

    /// The route for a walk leg: Apple Maps' route when one has been worked out, else the leg's
    /// stored geometry, else a straight line from its start (or from `here`) to its end.
    @MainActor
    static func make(for leg: JourneyLeg, routes: WalkingRoutes, here: JourneyCoordinate?) -> ARWalkRoute? {
        guard leg.kind == .walk, let end = leg.to?.coordinate else { return nil }
        let rawName = leg.to?.name.trimmingCharacters(in: .whitespaces) ?? ""
        let name = rawName.isEmpty ? "Destination" : rawName
        if let route = routes.shownRoute(for: leg), route.points.count >= 2 {
            return ARWalkRoute(legId: leg.id, points: route.points, steps: route.steps, destination: end,
                               destinationName: name, source: .appleMaps)
        }
        let stored = leg.routeCoordinates
        if stored.count >= 2 {
            return ARWalkRoute(legId: leg.id, points: stored, steps: [], destination: end, destinationName: name, source: .stored)
        }
        guard let start = leg.from?.coordinate ?? here else {
            return ARWalkRoute(legId: leg.id, points: [end], steps: [], destination: end, destinationName: name, source: .straightLine)
        }
        return ARWalkRoute(legId: leg.id, points: [start, end], steps: [], destination: end, destinationName: name,
                           source: .straightLine)
    }

    var waypoints: [RouteWaypoint] { WalkWaypoints.waypoints(along: points) }
}

/// When the AR button works, and what to say when it does not.
enum ARWalkAvailability {
    /// True for a walking step of a journey: the only place the AR button is shown.
    static func isWalk(_ step: DayStep) -> Bool {
        if case .leg(let leg, _, _) = step.kind, case .walk = leg.kind { return true }
        return false
    }

    /// Nil when AR guidance can open for this step; else a short reason.
    static func disabledReason(for step: DayStep) -> String? {
        switch step.kind {
        case .leg(let leg, _, _):
            switch leg.kind {
            case .walk:
                return leg.to?.coordinate == nil ? "This walk has no destination on the map yet, so AR has nothing to point at." : nil
            case .ride:
                return "AR is for walking. On a ride, follow the stops in this step."
            default:
                return "AR guides walking steps only."
            }
        default:
            return "AR guides the walking steps of a journey. Open a walk to use it."
        }
    }

    /// A note for a walk that starts inside an airport or a station, where AR cannot see the street.
    static func indoorNote(for leg: JourneyLeg) -> String? {
        guard let from = leg.from else { return nil }
        let airport = from.placeId?.hasPrefix("airport:") == true
        guard airport || from.isStation else { return nil }
        let place = from.name.trimmingCharacters(in: .whitespaces).isEmpty ? (airport ? "the airport" : "the station") : from.name
        return "This walk starts inside \(place). AR works best outside: follow the signs out, then point your phone at the street."
    }
}
