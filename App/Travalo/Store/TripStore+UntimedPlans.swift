import Foundation
import TripCore

extension TripStore {
    /// Gives a plan whose time is not set its time and zone, through the overlay (so it syncs
    /// and survives pack refreshes). A transport or activity booking it stands for gets the time
    /// too; the plan is then an ordinary timed step.
    @discardableResult
    func setTime(ofUntimedPlan itemId: String, start: LocalTime) -> Bool {
        commit { edits, base in try edits.setTime(ofUntimedPlan: itemId, start: start, base: base) }
    }
}
