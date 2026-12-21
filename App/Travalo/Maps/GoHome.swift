import CoreLocation
import Foundation
import Observation
import TripCore

/// "Go home": the route from where the phone is to tonight's stay, for the pill over the tab bar
/// and its sheet. Which stay is home, and when to plan again, are TripCore's
/// (`HomeStay`, `HomeReplanPolicy`); this plans with the same planners as the itinerary journeys
/// (Transitous, else Apple Maps) and, on Start, stores the route as a step of today so the step
/// tracker follows it like any other journey.
///
/// Planning: the pill plans when the app comes to the front, then every 5 minutes or 300 m while
/// it stays there; the open sheet every 2 minutes, 150 m, or when the first train has left. The
/// planner is never asked more than once in 45 to 60 seconds, a failure waits the full interval,
/// and nothing is planned once the route is started. No background location.
@MainActor
@Observable
final class GoHomeModel {
    /// A planned route home.
    struct Route: Equatable {
        var legs: [JourneyLeg]
        var otherRoutes: [[JourneyLeg]]
        var origin: JourneyStop
        var destination: JourneyStop
        var stamp: HomePlanStamp
        /// Transitous answered (lines and times); else Apple Maps' walk, station, walk.
        var usedTransit: Bool
        /// Apple Maps' transit estimate, for a route whose ride has no times.
        var estimateMinutes: Int?

        func summary(now: Date) -> HomeRouteSummary? {
            HomeRouteSummary.make(legs: legs, now: now, estimateMinutes: estimateMinutes)
        }
    }

    private(set) var decision: HomeDecision = .hidden(.noStay)
    private(set) var route: Route?
    private(set) var isPlanning = false
    private(set) var lastRequest: Date?
    private(set) var lastFailed = false
    /// The phone's position last used (nil without permission or a fix).
    private(set) var here: JourneyCoordinate?
    /// The sheet is open: it plans more eagerly than the pill.
    var isSheetOpen = false
    /// Where the pill is on screen (global coordinates), for the solid shape the tabs draw behind it.
    var pillFrame: CGRect?
    /// The item whose journey is the route home under way, once started.
    private(set) var startedItemId: String?

    /// The planners: Transitous (nil when no contact is configured) and Apple Maps.
    @ObservationIgnored var transit: (any JourneyPlanner)? = TransitousContact.isConfigured ? GoHomeModel.transitPlanner() : nil
    @ObservationIgnored var fallback: any JourneyPlanner = MapKitJourneyPlanner()
    /// The id legs are planned for: the step Start adds to today ("owner-home-...").
    @ObservationIgnored private var itemId = GoHomeModel.newItemId()
    /// Screenshots: nothing is planned, the route is canned.
    @ObservationIgnored private var frozen = false
    /// Screenshots: a fixed clock and position instead of the engine's and the phone's.
    @ObservationIgnored private(set) var fixedNow: Date?
    @ObservationIgnored private(set) var fixedHere: JourneyCoordinate?

    var target: HomeTarget? { decision.target }

    /// The phone's position is needed: to show the route, or to notice leaving the stay.
    var wantsLocation: Bool {
        switch decision {
        case .show, .hidden(.atHome): return true
        case .hidden: return false
        }
    }

    /// The clock the pill and the sheet read (the engine's, or a screenshot's).
    func now(_ store: TripStore, at date: Date = Date()) -> Date { fixedNow ?? store.now(at: date) }

    /// The position the route starts from (the phone's, or a screenshot's).
    func position(_ location: LocationService) -> JourneyCoordinate? {
        fixedHere ?? location.freshLocation.map { JourneyCoordinate($0.coordinate) }
    }

    static func newItemId() -> String { "owner-home-" + UUID().uuidString.lowercased() }

    /// Transitous with its own short-lived cache: an answer is used again for a minute at most
    /// (the itinerary cache keeps answers 12 hours, but the route home is asked again after a
    /// train leaves, from nearly the same spot, within the same hour).
    static func transitPlanner() -> TransitousPlanner {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("transitous-home", isDirectory: true)
        return TransitousPlanner(cache: TransitousCache(directory: directory, maxAge: 60))
    }

    /// True while the route home is followed step by step (a leg of its journey active).
    func isUnderWay(in trip: EffectiveTrip?) -> Bool {
        guard let trip else { return false }
        if let id = startedItemId, trip.journeys[id]?.activeLeg != nil { return true }
        return trip.activeLeg.map { $0.itemId.hasPrefix("owner-home-") } ?? false
    }

    /// The active leg of the route home, while under way.
    func activeLeg(in trip: EffectiveTrip?) -> ActiveJourneyLeg? {
        guard let active = trip?.activeLeg,
              active.itemId == startedItemId || active.itemId.hasPrefix("owner-home-") else { return nil }
        return active
    }

    /// Reads where home is now and plans the route when the policy says so. Called when the trip,
    /// the position or the app's state changes, and every few seconds while the app is in front.
    func update(trip: EffectiveTrip?, now: Date, here: JourneyCoordinate?, becameActive: Bool = false) {
        self.here = here
        guard let trip else {
            decision = .hidden(.noStay)
            return
        }
        let decided = HomeStay.decide(in: trip, now: now, here: here)
        if decided != decision { decision = decided }
        if let id = startedItemId, trip.journeys[id]?.activeLeg == nil { startedItemId = nil }
        guard !frozen, !isPlanning, let target = decided.target, let here, target.coordinate != nil else { return }
        let policy: HomeReplanPolicy = isSheetOpen ? .sheet : .pill
        guard policy.reason(
            stamp: route?.stamp, bookingId: target.bookingId, here: here, now: now, lastRequest: lastRequest,
            lastFailed: lastFailed, started: isUnderWay(in: trip), becameActive: becameActive) != nil else { return }
        plan(to: target, from: here, now: now)
    }

    private func plan(to target: HomeTarget, from here: JourneyCoordinate, now: Date) {
        guard let coordinate = target.coordinate else { return }
        let origin = JourneyStop(name: "Your location", lat: here.lat, lon: here.lon)
        let destination = JourneyStop(name: target.name, lat: coordinate.lat, lon: coordinate.lon, placeId: target.placeId)
        let request = JourneyRequest(itemId: itemId, from: origin, to: destination, time: nil)
        isPlanning = true
        lastRequest = now
        Task {
            defer { isPlanning = false }
            guard let planned = await planRoute(request) else {
                lastFailed = true
                return
            }
            var estimate: Int?
            let untimed = planned.legs.contains { $0.kind == .ride && JourneyRules.minutes(of: $0) == nil }
            if untimed { estimate = await TravelTimes.transitETA(from: here.cl, to: coordinate.cl, time: nil) }
            let summary = HomeRouteSummary.make(legs: planned.legs, now: now, estimateMinutes: estimate)
            lastFailed = false
            route = Route(
                legs: planned.legs, otherRoutes: planned.otherRoutes, origin: origin, destination: destination,
                stamp: HomePlanStamp(bookingId: target.bookingId, origin: here, plannedAt: now,
                                     firstDeparture: summary?.firstDeparture),
                usedTransit: planned.usedTransit, estimateMinutes: estimate)
        }
    }

    /// Transitous first (not for a walk of 1.5 km or less), then Apple Maps; one Transitous
    /// request at most. Nil when neither has an answer.
    private func planRoute(_ request: JourneyRequest) async -> PlannedJourney? {
        let walkOnly = request.from.distance(to: request.to).map { $0 <= JourneyRules.walkOnlyMeters } ?? false
        if let transit, !walkOnly, let planned = try? await transit.plan(request) { return planned }
        return try? await fallback.plan(request)
    }

    /// "Other routes": shows another of the planner's routes (the one shown joins the others).
    func useOtherRoute(at index: Int) {
        guard var route, route.otherRoutes.indices.contains(index) else { return }
        let chosen = route.otherRoutes[index]
        route.otherRoutes[index] = route.legs
        route.legs = chosen
        route.stamp.firstDeparture = chosen.first { $0.kind == .ride }?.departs?.instant
        self.route = route
    }

    // MARK: Start

    /// Stores the route as a step of today and starts its first leg, so the step tracker, the
    /// map's guidance, the Live Activity and arrival all work as for any journey. Today's
    /// "Go home" step is reused (under way or finished) with a fresh journey; else the stay's own
    /// "Go to" step on its check-in day; else one is added at the current point of the day
    /// (`Edits.startHome`). Returns the day and the first leg's step, or nil when today is not a
    /// day of the trip.
    func start(store: TripStore, now: Date) -> (dayId: String, stepId: String)? {
        guard let route, let target, let trip = store.trip,
              let day = trip.days.first(where: { day in LocalTime(instant: now, zone: day.zone)?.day == day.date })
        else { return nil }
        // One go-home step per day: Edits.startHome reuses today's (or the stay's "Go to" step).
        var result: HomeStart?
        let started = store.commit { edits, base in
            result = try edits.startHome(
                legs: route.legs, otherRoutes: route.otherRoutes, origin: route.origin, destination: route.destination,
                target: target, dayId: day.id, now: now, newItemId: itemId, base: base)
        }
        guard started, let result else { return nil }
        startedItemId = result.itemId
        if result.itemId == itemId { itemId = Self.newItemId() }
        return (result.dayId, result.firstLegId)
    }

    #if DEBUG
    /// Screenshots: a canned route, planning off, optionally shown as updating.
    func loadScreenshot(trip: EffectiveTrip?, now: Date, here: JourneyCoordinate, route: Route, updating: Bool) {
        frozen = true
        fixedNow = now
        fixedHere = here
        self.route = route
        lastRequest = now
        update(trip: trip, now: now, here: here)
        isPlanning = updating
    }
    #endif
}
