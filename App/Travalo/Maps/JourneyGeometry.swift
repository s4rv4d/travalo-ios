import CoreLocation
import Foundation
import TripCore

/// Everything a map needs to draw one leg, read from one place.
struct LegGeometry: Identifiable, Sendable {
    var id: String
    var kind: JourneyLegKind
    var title: String
    var start: CLLocationCoordinate2D?
    var end: CLLocationCoordinate2D?
    /// The full route. Walk: Apple Maps' route when one has been worked out, else the transit
    /// planner's geometry, else empty. Ride: the transit planner's geometry, else empty (the map
    /// may then join `start` and `end` with a straight line).
    var route: [CLLocationCoordinate2D]
    /// Line colour and the colour of text on it, `#RRGGBB`; nil for walks and for rides without one.
    var colorHex: String?
    var textColorHex: String?
    var lineName: String?
    var status: JourneyLegStatus
    /// True when `route` came from Apple Maps (walk) or the router (ride) and not from a fallback.
    var routeIsPrimary: Bool

    /// `route` when it has at least two points, else the straight line between the ends.
    var drawable: [CLLocationCoordinate2D] {
        if route.count >= 2 { return route }
        if let start, let end { return [start, end] }
        return []
    }
}

@MainActor
enum JourneyGeometry {
    static func legs(of journey: Journey, routes: WalkingRoutes) -> [LegGeometry] {
        journey.legs.map { geometry(for: $0, routes: routes) }
    }

    static func geometry(for leg: JourneyLeg, routes: WalkingRoutes) -> LegGeometry {
        var route: [CLLocationCoordinate2D] = []
        var primary = true
        switch leg.kind {
        case .walk:
            if let stored = routes.shownRoute(for: leg), stored.points.count >= 2 {
                route = stored.points.map(\.cl)
            } else {
                route = leg.routeCoordinates.map(\.cl)
                primary = false
            }
        case .ride:
            route = leg.routeCoordinates.map(\.cl)
            primary = !route.isEmpty
        default:
            break
        }
        return LegGeometry(
            id: leg.id, kind: leg.kind, title: leg.title, start: leg.from?.clCoordinate, end: leg.to?.clCoordinate,
            route: route, colorHex: leg.kind == .ride ? leg.lineColor : nil,
            textColorHex: leg.kind == .ride ? leg.lineTextColor : nil, lineName: leg.line, status: leg.status,
            routeIsPrimary: primary)
    }
}
