import CoreLocation
import MapKit
import SwiftUI
import TripCore

// MARK: - The day the map shows

/// One day of the trip as the map home shows it: its schedule and its steps on one line.
struct DayContext {
    let trip: EffectiveTrip
    let day: Day
    /// 0-based position of the day in the trip.
    let index: Int
    let plan: DaySchedule
    let steps: [DayStep]
    /// The engine's "now" (the test clock when one is set).
    let now: Date

    init(trip: EffectiveTrip, day: Day, now: Date) {
        self.trip = trip
        self.day = day
        self.index = trip.days.firstIndex { $0.id == day.id } ?? 0
        self.plan = schedule(day, in: trip)
        self.steps = DaySteps.steps(for: plan, in: trip)
        self.now = now
    }

    var isToday: Bool { LocalTime(instant: now, zone: day.zone)?.day == day.date }

    /// "Sat 21 Nov · Day 4".
    var title: String {
        "\(day.date.displayText) · Day \(index + 1)"
    }

    func step(id: String) -> DayStep? { steps.first { $0.id == id } }

    /// The journey the header times: the one with the active leg, else the first one that is
    /// not finished.
    var currentJourney: (itemId: String, journey: Journey)? {
        let ids = plan.entries.map(\.item.id).filter { trip.journeys[$0] != nil }
        if let id = ids.first(where: { trip.journeys[$0]?.activeLeg != nil }) { return (id, trip.journeys[id]!) }
        if let id = ids.first(where: { trip.journeys[$0]?.isFinished == false }) { return (id, trip.journeys[id]!) }
        return nil
    }

    /// The day that holds a step id (a leg, an item or a landing row), searching the whole trip.
    static func dayId(containingStep stepId: String, in trip: EffectiveTrip) -> String? {
        if let itemId = trip.journeys.first(where: { $0.value.legs.contains { $0.id == stepId } })?.key {
            return trip.day(containing: itemId)?.id
        }
        if let bookingId = LandingRow.bookingId(fromItemId: stepId),
           case .flight(let flight)? = trip.bookings[bookingId]?.details {
            return trip.days.first { $0.date == flight.scheduledArrive.day }?.id
        }
        return trip.day(containing: stepId)?.id
    }

    /// The step the person has started, anywhere in the trip, with its day.
    static func activeStep(in trip: EffectiveTrip, now: Date) -> (context: DayContext, step: DayStep)? {
        let id = trip.activeLeg?.leg.id ?? trip.activeStepId
        guard let id, let dayId = dayId(containingStep: id, in: trip), let day = trip.day(id: dayId) else { return nil }
        let context = DayContext(trip: trip, day: day, now: now)
        guard let step = context.step(id: id) else { return nil }
        return (context, step)
    }
}

// MARK: - Words for a step

@MainActor
enum StepText {
    /// A stay step reads "Go to <stay>"; other items their title.
    static func itemTitle(_ item: PlanItem, in trip: EffectiveTrip) -> String {
        if let role = trip.stayRole(of: item), case .stay(let stay)? = trip.booking(for: item)?.details {
            return StaySteps.title(for: role, name: stay.name)
        }
        return item.title
    }

    /// Where a journey ends, by name: the stay's name or the place's.
    static func destinationName(_ entry: ScheduledItem, in trip: EffectiveTrip) -> String {
        if case .stay(let stay)? = trip.booking(for: entry.item)?.details { return stay.name }
        return trip.destinationPlace(of: entry.item)?.name ?? entry.item.title
    }

    static func isTransferWalk(_ leg: JourneyLeg, in trip: EffectiveTrip, itemId: String) -> Bool {
        guard leg.kind == .walk, let legs = trip.journeys[itemId]?.legs, let index = legs.firstIndex(where: { $0.id == leg.id }) else { return false }
        return index > 0 && index < legs.count - 1 && legs[index - 1].kind == .ride && legs[index + 1].kind == .ride
    }

    /// Minutes a walk takes: Apple's route when worked out, else the router's, else an estimate.
    static func walkMinutes(_ leg: JourneyLeg, routes: WalkingRoutes) -> Int? {
        routes.route(for: leg)?.minutes ?? JourneyRules.minutes(of: leg)
    }

    static func walkMeters(_ leg: JourneyLeg, routes: WalkingRoutes) -> Double? {
        routes.route(for: leg)?.meters ?? leg.straightMeters.map { $0 * 1.25 }
    }

    /// The main line of a step, for lists, the banner and VoiceOver.
    static func title(_ step: DayStep, in trip: EffectiveTrip) -> String {
        switch step.kind {
        case .landing: return step.entry?.item.title ?? "Landing"
        case .item: return step.entry.map { itemTitle($0.item, in: trip) } ?? "Step"
        case .leg(let leg, let itemId, _):
            switch leg.kind {
            case .walk:
                let to = leg.to?.name ?? "the next stop"
                return isTransferWalk(leg, in: trip, itemId: itemId) ? "Transfer: walk to \(to)" : "Walk to \(to)"
            case .ride:
                var text = "Board " + (leg.line ?? "the train")
                if let direction = leg.direction { text += " toward \(TransitousPlan.displayHeadsign(direction))" }
                if let from = leg.from?.name { text += " at \(from)" }
                return text
            default: return leg.title
            }
        case .transfer(let at, _): return at.isEmpty ? "Change trains" : "Change at \(at)"
        case .arrival: return step.entry.map { itemTitle($0.item, in: trip) } ?? "Arrive"
        case .free(let block): return "Free until \(block.end.timeText)"
        }
    }

    /// The SF Symbol for a step's node.
    static func symbol(_ step: DayStep, in trip: EffectiveTrip) -> String {
        switch step.kind {
        case .landing: return "airplane.arrival"
        case .item:
            guard let entry = step.entry else { return "circle" }
            if entry.stayRole != nil { return entry.stayRole == .leave ? "door.left.hand.open" : "house.fill" }
            return entry.item.kind.symbol
        case .leg(let leg, _, _): return leg.kind.symbol
        case .transfer: return "arrow.triangle.swap"
        case .arrival:
            guard let entry = step.entry else { return "mappin" }
            return trip.stayRole(of: entry.item) != nil ? "house.fill" : "mappin"
        case .free: return "sparkles"
        }
    }
}

// MARK: - Coordinates of a step

@MainActor
enum StepGeometry {
    /// Where a step is on the map: a leg's drawn route, an item's place, a landing's airport.
    static func coordinates(_ step: DayStep, trip: EffectiveTrip, routes: WalkingRoutes, resolver: PlaceResolver) -> [CLLocationCoordinate2D] {
        switch step.kind {
        case .leg(let leg, _, _):
            return JourneyGeometry.geometry(for: leg, routes: routes).drawable
        case .landing:
            return landingCoordinate(step, trip: trip, resolver: resolver).map { [$0] } ?? []
        case .item, .arrival:
            guard let entry = step.entry, let place = trip.destinationPlace(of: entry.item),
                  let lat = place.lat, let lon = place.lon else { return [] }
            return [CLLocationCoordinate2D(latitude: lat, longitude: lon)]
        case .transfer(_, let itemId):
            guard let leg = trip.journeys[itemId]?.legs.first(where: { "transfer:" + $0.id == step.id }),
                  let c = leg.from?.clCoordinate else { return [] }
            return [c]
        case .free:
            return []
        }
    }

    /// The airport of a landing row: Apple's match for it, else the start of the journey after it.
    static func landingCoordinate(_ step: DayStep, trip: EffectiveTrip, resolver: PlaceResolver) -> CLLocationCoordinate2D? {
        guard let bookingId = step.entry?.landingBookingId,
              case .flight(let flight)? = trip.bookings[bookingId]?.details else { return nil }
        if let match = resolver.airport(flight.to) {
            return CLLocationCoordinate2D(latitude: match.latitude, longitude: match.longitude)
        }
        let key = PlaceResolver.airportKey(flight.to)
        return trip.journeys.values.first { $0.origin.placeId == key }?.origin.clCoordinate
    }

    static func all(_ context: DayContext, routes: WalkingRoutes, resolver: PlaceResolver) -> [CLLocationCoordinate2D] {
        context.steps.flatMap { coordinates($0, trip: context.trip, routes: routes, resolver: resolver) }
    }
}

// MARK: - Framing the camera

enum MapFraming {
    /// A map rect showing `coordinates` inside the part of a map of `size` not covered by
    /// `topInset` (the banner) and `bottomInset` (the sheet), with a margin.
    static func rect(
        _ coordinates: [CLLocationCoordinate2D], size: CGSize, topInset: CGFloat, bottomInset: CGFloat,
        minimumMeters: Double = 400
    ) -> MKMapRect? {
        guard let first = coordinates.first, size.width > 0, size.height > 0 else { return nil }
        var bounds = MKMapRect.null
        for c in coordinates {
            let p = MKMapPoint(c)
            bounds = bounds.union(MKMapRect(x: p.x, y: p.y, width: 0.1, height: 0.1))
        }
        let minSide = minimumMeters / MKMetersPerMapPointAtLatitude(first.latitude)
        var w = max(bounds.width, minSide) * 1.3
        var h = max(bounds.height, minSide) * 1.3
        let visibleHeight = max(size.height - topInset - bottomInset, 120)
        let aspect = size.width / visibleHeight
        if w / h > aspect { h = w / aspect } else { w = h * aspect }
        let scale = h / visibleHeight
        return MKMapRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2 - topInset * scale,
                         width: w, height: size.height * scale)
    }
}
