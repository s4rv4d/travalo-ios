import Foundation
import TripCore

/// Journey edits. Each one persists the overlay and recomputes the trip, like every other edit.
/// Leg statuses are set here by the person only, never by the clock.
extension TripStore {
    /// Stores a planner's legs for an item unless the person has changed that journey.
    @discardableResult
    func applyJourneyPlan(
        _ legs: [JourneyLeg], origin: JourneyStop, destination: JourneyStop, itemId: String,
        otherRoutes: [[JourneyLeg]] = []
    ) -> Bool {
        guard edits.journeys[itemId]?.hasOwnerLegs != true else { return false }
        return commit { edits, base in
            try edits.applyPlan(legs, origin: origin, destination: destination, forItem: itemId, base: base,
                                otherRoutes: otherRoutes)
        }
    }

    /// Stores the route check's findings with the journey (nothing is written when they are unchanged).
    func setJourneyCheck(_ check: JourneyCheck?, ofItem itemId: String) {
        guard let current = edits.journeys[itemId] else { return }
        var probe = edits
        probe.setJourneyCheck(check, ofItem: itemId)
        guard probe.journeys[itemId]?.check != current.check else { return }
        _ = commit { edits, _ in edits.setJourneyCheck(check, ofItem: itemId) }
    }

    /// "Looks right": the journey's badge stays hidden until it is planned again.
    func dismissJourneyCheck(ofItem itemId: String) {
        _ = commit { edits, _ in edits.dismissJourneyCheck(ofItem: itemId) }
    }

    /// Shows one of the journey's other routes instead (never over the person's own changes).
    @discardableResult
    func useOtherRoute(at index: Int, ofItem itemId: String) -> Bool {
        guard edits.journeys[itemId]?.hasOwnerLegs != true else { return false }
        return commit { edits, _ in _ = try edits.useOtherRoute(at: index, ofItem: itemId) }
    }

    @discardableResult
    func activateLeg(_ legId: String, ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.activateLeg(legId, ofItem: itemId) }
    }

    @discardableResult
    func deactivateLeg(_ legId: String, ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.deactivateLeg(legId, ofItem: itemId) }
    }

    /// Marks a leg done; returns the next leg's id (made active when `activateNext`).
    @discardableResult
    func markLegDone(_ legId: String, ofItem itemId: String, activateNext: Bool) -> String? {
        var next: String?
        _ = commit { edits, _ in next = try edits.markLegDone(legId, ofItem: itemId, activateNext: activateNext) }
        return next
    }

    @discardableResult
    func resetJourney(ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.resetJourney(ofItem: itemId) }
    }

    /// Forgets the journey so a fresh default is planned.
    @discardableResult
    func removeJourney(ofItem itemId: String) -> Bool {
        commit { edits, _ in edits.removeJourney(ofItem: itemId) }
    }

    /// Drops journeys that no longer fit their day because of a booked ride (see
    /// `EffectiveTrip.staleRideJourneys`); the day views plan them again from the right place.
    /// Nothing is written when none is stale.
    @discardableResult
    func dropStaleRideJourneys() -> [String] {
        guard let trip, !trip.staleRideJourneys().isEmpty else { return [] }
        var dropped: [String] = []
        _ = commit { edits, base in dropped = edits.dropStaleRideJourneys(base: base) }
        return dropped
    }

    /// The platform of a booked ride, as the person read it off the departure board.
    @discardableResult
    func setRidePlatform(_ platform: String, ofBooking bookingId: String) -> Bool {
        commit { edits, _ in try edits.setRidePlatform(platform, ofBooking: bookingId) }
    }

    @discardableResult
    func setLegStop(_ stop: JourneyStop, end: Edits.LegEnd, ofLeg legId: String, ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.setLegStop(stop, end: end, ofLeg: legId, ofItem: itemId) }
    }

    @discardableResult
    func addLeg(kind: JourneyLegKind, text: String? = nil, at index: Int?, toItem itemId: String) -> Bool {
        let leg = JourneyLeg(id: "leg-" + UUID().uuidString.lowercased(), kind: kind, text: text)
        return commit { edits, _ in try edits.addLeg(leg, at: index, toItem: itemId) }
    }

    @discardableResult
    func deleteLeg(_ legId: String, ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.deleteLeg(legId, ofItem: itemId) }
    }

    @discardableResult
    func moveLeg(_ legId: String, toIndex index: Int, ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.moveLeg(legId, toIndex: index, ofItem: itemId) }
    }

    @discardableResult
    func setLegDetails(_ details: JourneyLegDetails, ofLeg legId: String, ofItem itemId: String) -> Bool {
        commit { edits, _ in try edits.setLegDetails(details, ofLeg: legId, ofItem: itemId) }
    }
}

/// Steps of the day that are not journey legs (a landing, a booked item): started, stopped and
/// finished by the person, sharing the single-active rule with legs.
extension TripStore {
    @discardableResult
    func activateStep(_ stepId: String) -> Bool {
        commit { edits, base in try edits.activateStep(stepId, base: base) }
    }

    @discardableResult
    func deactivateStep(_ stepId: String) -> Bool {
        commit { edits, _ in edits.deactivateStep(stepId) }
    }

    @discardableResult
    func markStepDone(_ stepId: String) -> Bool {
        commit { edits, base in try edits.markStepDone(stepId, base: base) }
    }

    @discardableResult
    func resetStep(_ stepId: String) -> Bool {
        commit { edits, _ in edits.resetStep(stepId) }
    }

    /// Starts any step of the day: a leg or an item step. Anything else that was active stops.
    @discardableResult
    func start(_ step: DayStep) -> Bool {
        switch step.kind {
        case .leg(let leg, let itemId, _): return activateLeg(leg.id, ofItem: itemId)
        case .landing, .item: return activateStep(step.id)
        default: return false
        }
    }

    /// Stops a step (back to not started).
    @discardableResult
    func stop(_ step: DayStep) -> Bool {
        switch step.kind {
        case .leg(let leg, let itemId, _): return deactivateLeg(leg.id, ofItem: itemId)
        case .landing, .item: return deactivateStep(step.id)
        default: return false
        }
    }

    /// Marks a step done.
    @discardableResult
    func markDone(_ step: DayStep) -> Bool {
        switch step.kind {
        case .leg(let leg, let itemId, _):
            return commit { edits, _ in _ = try edits.markLegDone(leg.id, ofItem: itemId, activateNext: false) }
        case .landing, .item: return markStepDone(step.id)
        default: return false
        }
    }

    /// Sets a done step back to not started.
    @discardableResult
    func reopen(_ step: DayStep) -> Bool {
        switch step.kind {
        case .leg(let leg, let itemId, _):
            return commit { edits, _ in try edits.reopenLeg(leg.id, ofItem: itemId) }
        case .landing, .item: return resetStep(step.id)
        default: return false
        }
    }
}
