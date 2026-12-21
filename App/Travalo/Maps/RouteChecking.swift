import CoreLocation
import Foundation
import TripCore

// "Check this route" in the app: gathers what the pure check (`RouteCheck` in TripCore) needs
// (the day, the geocoded places, Apple's transit time) and stores the findings with the journey.
// Runs when a journey is planned or re-planned and when Apple's time arrives; works offline from
// what is stored.

/// What the planner said about the router this time.
struct PlanOutcome {
    var noRoute: Bool
    var retried: Bool
}

extension JourneyCoordinator {
    /// The input for the check, from the stored journey and the trip.
    func checkInput(
        _ itemId: String, trip: EffectiveTrip, resolver: PlaceResolver, appleMinutes: Int?, outcome: PlanOutcome
    ) -> RouteCheckInput? {
        guard let journey = trip.journeys[itemId] else { return nil }
        let day = trip.day(containing: itemId)
        var walkMeters: [String: Double] = [:]
        for leg in journey.legs where leg.kind == .walk {
            if let meters = routes?.route(for: leg)?.meters { walkMeters[leg.id] = meters }
        }
        func place(_ stop: JourneyStop, label: String, isDestination: Bool) -> RoutePlaceCheck? {
            guard let id = stop.placeId, let known = trip.places[id] else { return nil }
            // The pin the journey was planned to. A name the place itself carries ("… Campus") is
            // not a different campus; a pin the owner set raises nothing; a station named in the
            // text must be within reach of the pin ("Check this pin").
            return resolver.pinCheck(for: known, label: label, city: isDestination ? day?.city : nil,
                                     coordinate: stop.coordinate)
        }
        return RouteCheckInput(
            origin: journey.origin, destination: journey.destination, legs: journey.legs,
            appleTransitMinutes: appleMinutes, isMovingDay: day.map(trip.isMovingDay) ?? false,
            noRoute: outcome.noRoute, retriedNoRoute: outcome.retried, walkMeters: walkMeters,
            places: [place(journey.origin, label: "start", isDestination: false),
                     place(journey.destination, label: "destination", isDestination: true)].compactMap { $0 })
    }

    /// A journey of Apple Maps stations and no router leg, in a trip that can ask a router: the
    /// router had nothing for it (or could not be reached when it was planned).
    private func looksLikeNoRoute(_ journey: Journey) -> Bool {
        guard canUseTransit else { return false }
        let rides = journey.legs.filter { $0.kind == .ride }
        guard !rides.isEmpty, rides.allSatisfy({ $0.source == .mapkit }) else { return false }
        return journey.origin.distance(to: journey.destination).map { $0 > JourneyRules.walkOnlyMeters } ?? false
    }

    /// Runs the check on the item's stored journey and stores the findings; then asks Apple Maps
    /// for its transit time (once per run) and checks again with it. `plan` says what the planner
    /// found; without it the earlier outcome is kept.
    func recheck(_ itemId: String, store: TripStore, resolver: PlaceResolver, plan: PlanOutcome? = nil) async {
        guard !checking.contains(itemId), let trip = store.trip, let journey = trip.journeys[itemId] else { return }
        checking.insert(itemId)
        defer { checking.remove(itemId) }
        let earlier = journey.check
        let outcome = plan ?? PlanOutcome(
            noRoute: earlier?.findings.contains { $0.code == RouteFindingCode.noRoute }
                ?? looksLikeNoRoute(journey),
            retried: earlier?.retriedNoRoute ?? false)
        var apple = earlier?.appleMinutes
        func run() {
            guard let latest = store.trip,
                  let input = checkInput(itemId, trip: latest, resolver: resolver, appleMinutes: apple, outcome: outcome)
            else { return }
            store.setJourneyCheck(RouteCheck.check(input), ofItem: itemId)
        }
        run()
        // Apple's time for the same trip and time, when there is a router plan to compare.
        guard apple == nil, !appleAsked.contains(itemId), !outcome.noRoute,
              journey.legs.contains(where: { $0.kind == .ride && $0.source == .router }),
              let from = journey.origin.coordinate, let to = journey.destination.coordinate else { return }
        appleAsked.insert(itemId)
        // The same timing as the plan: arrive by the target for a fixed time, else leave after.
        let time = Self.planTime(Self.entry(for: itemId, in: trip), in: trip)
        apple = await TravelTimes.transitETA(from: from.cl, to: to.cl, time: time)
        if apple != nil { run() }
    }
}
