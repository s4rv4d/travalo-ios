import CoreLocation
import Foundation
import Observation
import TripCore

// MARK: - Planner seam

/// What a planner is asked: get from one stop to another, optionally leaving after or arriving by
/// a time (`JourneyRules.planTime`).
struct JourneyRequest: Sendable {
    /// The item the journey leads to; used for leg ids (`<itemId>#1`, ...).
    var itemId: String
    var from: JourneyStop
    var to: JourneyStop
    var time: JourneyPlanTime?
    /// Name parts that pick the origin's own station (an airport and its terminal).
    var originStationNameParts: [String] = []
}

enum JourneyPlanningError: Error {
    /// No station could be found (or Apple Maps could not be reached).
    case noStations
    /// One end has no coordinates.
    case noCoordinates
}

/// What a planner found: the legs to show, other routes to switch to, and whether a public
/// transport router supplied them.
struct PlannedJourney: Sendable {
    var legs: [JourneyLeg]
    var otherRoutes: [[JourneyLeg]] = []
    var usedTransit = false
    /// The router found nothing at first and was asked again with longer walking limits.
    var retriedNoRoute = false
    /// The router found no route even then, so the legs are Apple Maps' fallback.
    var noRoute = false
}

/// Plans the legs of a journey. `TransitousPlanner` fills in lines, times and ride geometry (legs
/// marked `source: .router`); `MapKitJourneyPlanner` is the app's own fallback. A plan never
/// replaces a journey the person has changed (`Edits.applyPlan`).
@MainActor
protocol JourneyPlanner {
    func plan(_ request: JourneyRequest) async throws -> PlannedJourney
}

/// The app's own plan: one walk when the two ends are within 1.5 km; else walk to the nearest
/// station (an airport's own station first), ride to the station nearest the destination, walk
/// to the destination. Apple gives no train routes to other apps, so the ride has no line or
/// times until the person adds them or re-plans with transit data.
struct MapKitJourneyPlanner: JourneyPlanner {
    func plan(_ request: JourneyRequest) async throws -> PlannedJourney {
        guard let from = request.from.coordinate, let to = request.to.coordinate else {
            throw JourneyPlanningError.noCoordinates
        }
        let meters = from.distance(to: to)
        if meters <= JourneyRules.walkOnlyMeters {
            return PlannedJourney(legs: JourneyRules.defaultJourney(
                itemId: request.itemId, origin: request.from, destination: request.to,
                departureStation: nil, arrivalStation: nil).legs)
        }
        let departure = await StationFinder.nearby(
            CLLocationCoordinate2D(latitude: from.lat, longitude: from.lon),
            preferredNameParts: request.originStationNameParts,
            radius: request.originStationNameParts.isEmpty ? StationFinder.radiusMeters : 2500).first
        let arrival = await StationFinder.nearby(CLLocationCoordinate2D(latitude: to.lat, longitude: to.lon)).first
        guard let departure, let arrival else { throw JourneyPlanningError.noStations }
        return PlannedJourney(legs: JourneyRules.defaultJourney(
            itemId: request.itemId, origin: request.from, destination: request.to,
            departureStation: departure.stop, arrivalStation: arrival.stop).legs)
    }
}

// MARK: - Making journeys for the trip

/// Makes a default journey for each "go somewhere" step that has none, when it is first shown
/// (Now, Days, the item's details). Results go into the owner's overlay, so they are planned once.
@MainActor
@Observable
final class JourneyCoordinator {
    /// The Apple Maps plan, used when Transitous is not configured, not needed or fails.
    var fallback: any JourneyPlanner = MapKitJourneyPlanner()
    /// Transitous, or nil when no contact is configured (it is then never called).
    var transit: (any JourneyPlanner)? = TransitousContact.isConfigured ? TransitousPlanner() : nil
    private(set) var planning: Set<String> = []
    /// Items whose last try found nothing (offline, no station); shown as "could not plan".
    private(set) var failed: Set<String> = []
    /// Items planned with Apple Maps because Transitous had nothing: "Couldn't get train details".
    private(set) var transitMissing: Set<String> = []

    var canUseTransit: Bool { transit != nil }
    /// Walking routes from Apple Maps, for the route check (their lengths beat straight lines).
    @ObservationIgnored var routes: WalkingRoutes?
    /// Items whose Apple Maps time was asked for in this run (once each, answered or not).
    @ObservationIgnored var appleAsked: Set<String> = []
    @ObservationIgnored var checking: Set<String> = []
    /// Items whose poor stored plan was already offered to Transitous in this run (once each, so
    /// a failure never turns into polling).
    @ObservationIgnored var upgradeTried: Set<String> = []
    /// The launch pass that re-plans old journeys to fixed times has run (once per app run).
    @ObservationIgnored var arriveByPassDone = false

    /// True when the item's stored journey should be planned again with transit data: it has no
    /// router leg, the person changed nothing, and Transitous is configured and not yet asked in this run.
    func wantsTransitUpgrade(_ itemId: String, in trip: EffectiveTrip) -> Bool {
        guard canUseTransit, !upgradeTried.contains(itemId), !planning.contains(itemId) else { return false }
        return trip.journeys[itemId]?.needsTransitUpgrade == true
    }

    /// True when a day view should call `ensureJourney` for this step: it has no route check yet
    /// (new, or made before the check existed) or its stored plan is a poor one to upgrade.
    func needsAttention(_ entry: ScheduledItem, in trip: EffectiveTrip) -> Bool {
        guard JourneyRules.needsJourney(entry, in: trip) else { return false }
        return trip.journeys[entry.item.id]?.check == nil || wantsTransitUpgrade(entry.item.id, in: trip)
            || Self.isStaleForRide(entry.item.id, in: trip)
    }

    /// The item's stored journey skips a booked ride (or leads to its old station), so it is
    /// planned again (`EffectiveTrip.staleRideJourneys`).
    static func isStaleForRide(_ itemId: String, in trip: EffectiveTrip) -> Bool {
        guard trip.journeys[itemId] != nil, let day = trip.day(containing: itemId) else { return false }
        return trip.staleRideJourneys(onDay: day.id).contains(itemId)
    }

    /// When to plan the item's journey (`JourneyRules.planTime`): to a fixed time, arrive by its
    /// start minus a buffer; otherwise leave when it comes up (after the item before it), and
    /// from an airport after the arrival buffer (immigration and baggage).
    static func planTime(_ entry: ScheduledItem?, in trip: EffectiveTrip) -> JourneyPlanTime? {
        entry.map { JourneyRules.planTime(for: $0, in: trip) }
    }

    /// The scheduled entry of an item (for where the traveller comes from).
    static func entry(for itemId: String, in trip: EffectiveTrip) -> ScheduledItem? {
        guard let day = trip.day(containing: itemId) else { return nil }
        return schedule(day, in: trip).entries.first { $0.item.id == itemId }
    }

    /// True when the item can own a journey.
    static func canHaveJourney(_ itemId: String, in trip: EffectiveTrip) -> Bool {
        if trip.journeys[itemId] != nil { return true }
        guard let entry = entry(for: itemId, in: trip) else { return false }
        return JourneyRules.needsJourney(entry, in: trip)
    }

    /// Transitous first, then Apple Maps. A walk of 1.5 km or less never asks Transitous. At most
    /// one Transitous request is made, and none when it is not configured.
    private func plan(_ request: JourneyRequest, itemId: String) async throws -> PlannedJourney {
        let walkOnly = request.from.distance(to: request.to).map { $0 <= JourneyRules.walkOnlyMeters } ?? false
        var noRoute = false
        if let transit, !walkOnly {
            do {
                let result = try await transit.plan(request)
                transitMissing.remove(itemId)
                return result
            } catch {
                transitMissing.insert(itemId)
                if case TransitousError.noRouteAfterRetry = error { noRoute = true }
            }
        }
        var planned = try await fallback.plan(request)
        planned.noRoute = noRoute
        planned.retriedNoRoute = noRoute
        return planned
    }

    /// Plans the item's journey when it has none and can have one. An item that failed is not
    /// tried again until the person asks (`force`).
    func ensureJourney(for itemId: String, store: TripStore, resolver: PlaceResolver, force: Bool = false) async {
        // A journey that skips a booked ride (planned before the ticket was added) is dropped
        // and planned again from where the traveller now is.
        if let trip = store.trip, !planning.contains(itemId), Self.isStaleForRide(itemId, in: trip) {
            store.dropStaleRideJourneys()
            failed.remove(itemId)
        }
        // A poor plan (Apple Maps only) gets one Transitous try per run; an answer replaces it.
        if let trip = store.trip, wantsTransitUpgrade(itemId, in: trip) {
            upgradeTried.insert(itemId)
            if await replanWithTransit(itemId, store: store, resolver: resolver) { return }
        }
        // A journey made before the route check existed gets its check now (no request to Transitous).
        if let journey = store.trip?.journeys[itemId], journey.check == nil {
            await recheck(itemId, store: store, resolver: resolver)
            return
        }
        guard let trip = store.trip, trip.journeys[itemId] == nil, !planning.contains(itemId),
              force || !failed.contains(itemId),
              let entry = Self.entry(for: itemId, in: trip), JourneyRules.needsJourney(entry, in: trip),
              let destination = trip.destinationPlace(of: entry.item) else { return }
        planning.insert(itemId)
        defer { planning.remove(itemId) }
        guard let (origin, parts) = await originStop(entry.origin, in: trip, resolver: resolver) else {
            failed.insert(itemId)
            return
        }
        let request = JourneyRequest(itemId: itemId, from: origin, to: JourneyStop(place: destination),
                                     time: Self.planTime(entry, in: trip), originStationNameParts: parts)
        do {
            let planned = try await plan(request, itemId: itemId)
            failed.remove(itemId)
            store.applyJourneyPlan(planned.legs, origin: request.from, destination: request.to, itemId: itemId,
                                   otherRoutes: planned.otherRoutes)
            await recheck(itemId, store: store, resolver: resolver, plan: PlanOutcome(noRoute: planned.noRoute, retried: planned.retriedNoRoute))
        } catch {
            failed.insert(itemId)
        }
    }

    /// Plans the journeys around booked rides that can be planned now (to a boarding station,
    /// from an arrival station), from today on: run after the rides' stations were found on the
    /// map, since the day views plan only when their steps change.
    func planAroundRides(store: TripStore, resolver: PlaceResolver) async {
        guard let trip = store.trip else { return }
        let stations = trip.rideStationPlaceIds
        guard !stations.isEmpty else { return }
        let now = store.now()
        for day in trip.days where LocalTime(instant: now, zone: day.zone).map({ day.date >= $0.day }) ?? true {
            guard let latest = store.trip else { return }
            for entry in schedule(day, in: latest).entries where needsAttention(entry, in: latest) {
                var touches = false
                if case .place(let id)? = entry.origin, stations.contains(id) { touches = true }
                if let id = latest.destinationPlace(of: entry.item)?.id, stations.contains(id) { touches = true }
                guard touches else { continue }
                await ensureJourney(for: entry.item.id, store: store, resolver: resolver)
            }
        }
    }

    /// Plans again from scratch (the person asked for it, which discards their changes).
    func replan(_ itemId: String, store: TripStore, resolver: PlaceResolver) async {
        store.removeJourney(ofItem: itemId)
        failed.remove(itemId)
        await ensureJourney(for: itemId, store: store, resolver: resolver, force: true)
    }

    /// "Re-plan with transit data": asks Transitous once and replaces the journey's router and
    /// Apple Maps legs with the answer. A journey with a leg the person made or changed is left
    /// alone. Returns false (changing nothing) when there is no answer.
    @discardableResult
    func replanWithTransit(_ itemId: String, store: TripStore, resolver: PlaceResolver? = nil) async -> Bool {
        guard let transit, let trip = store.trip, let journey = trip.journeys[itemId], !journey.hasOwnerLegs,
              !planning.contains(itemId) else { return false }
        planning.insert(itemId)
        defer { planning.remove(itemId) }
        let time = Self.planTime(Self.entry(for: itemId, in: trip), in: trip)
        let request = JourneyRequest(itemId: itemId, from: journey.origin, to: journey.destination, time: time)
        do {
            let planned = try await transit.plan(request)
            transitMissing.remove(itemId)
            let replaced = store.applyJourneyPlan(planned.legs, origin: request.from, destination: request.to, itemId: itemId,
                                                  otherRoutes: planned.otherRoutes)
            if replaced, let resolver {
                await recheck(itemId, store: store, resolver: resolver,
                              plan: PlanOutcome(noRoute: false, retried: planned.retriedNoRoute))
            }
            return replaced
        } catch {
            transitMissing.insert(itemId)
            if case TransitousError.noRouteAfterRetry = error, let resolver {
                await recheck(itemId, store: store, resolver: resolver, plan: PlanOutcome(noRoute: true, retried: true))
            }
            return false
        }
    }

    /// Once per app run: journeys to a fixed time that were planned the old way (leaving at its
    /// start, so arriving after it began) are asked of Transitous again, arriving by the target
    /// (`JourneyRules.needsArriveByReplan`: no owner edits, not started, still ahead). One request
    /// each, one after the other; a failure leaves the journey as it was (its late warning shows)
    /// until the next launch. Journeys the person changed are never re-planned.
    func replanOldArrivals(store: TripStore, resolver: PlaceResolver) async {
        guard canUseTransit, !arriveByPassDone, let trip = store.trip else { return }
        arriveByPassDone = true
        let now = store.now()
        for itemId in trip.journeys.keys.sorted() {
            guard let latest = store.trip, let journey = latest.journeys[itemId],
                  let entry = Self.entry(for: itemId, in: latest),
                  JourneyRules.needsArriveByReplan(journey, for: entry, in: latest, now: now) else { continue }
            await replanWithTransit(itemId, store: store, resolver: resolver)
        }
    }

    /// Where the journey starts: the place before, or the airport landed at (with name parts
    /// that pick the airport's own station: its name and the arrival terminal).
    func originStop(_ origin: StepOrigin?, in trip: EffectiveTrip, resolver: PlaceResolver) async -> (JourneyStop, [String])? {
        switch origin {
        case .place(let id)?:
            guard let place = trip.places[id], place.hasCoordinates else { return nil }
            return (JourneyStop(place: place), [])
        case .airport(let airport)?:
            // Searched where the airport is (not always in Japan: a layover at Changi), and an
            // answer at another airport (Haneda's Terminal 3 for Changi's) is never used.
            let zone = trip.arrivalZone(of: airport)
            if resolver.airport(airport, arrivalZone: zone) == nil {
                await resolver.resolveAirport(airport, inJapan: AirportPins.isInJapan(airport, arrivalZone: zone),
                                              arrivalZone: zone)
            }
            guard let match = resolver.airport(airport, arrivalZone: zone) else { return nil }
            var name = match.name
            if !name.lowercased().contains("terminal"), let terminal = airport.terminal?.trimmingCharacters(in: .whitespaces), !terminal.isEmpty {
                name += terminal.lowercased().hasPrefix("terminal") ? " \(terminal)" : " Terminal \(terminal)"
            }
            let stop = JourneyStop(name: name, lat: match.latitude, lon: match.longitude,
                                   placeId: PlaceResolver.airportKey(airport))
            return (stop, JourneyRules.airportNameParts(airportName: match.name, terminal: airport.terminal))
        case nil:
            return nil
        }
    }
}

extension JourneyStop {
    var clCoordinate: CLLocationCoordinate2D? {
        coordinate.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }
}

extension JourneyCoordinate {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    init(_ c: CLLocationCoordinate2D) { self.init(lat: c.latitude, lon: c.longitude) }
}
