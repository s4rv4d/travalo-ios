import Foundation
import Observation

/// Which tab is showing, and a step another screen wants the map to show.
@MainActor
@Observable
final class AppNavigation {
    enum TabId: Hashable { case map, days, docs, translate, currency }

    var tab: TabId = .map
    /// A step to select on the map (from Days or an item's details); the map takes it and clears it.
    var focus: StepFocus?

    /// Switches to the map with a step of a day selected.
    func showOnMap(dayId: String?, stepId: String) {
        focus = StepFocus(dayId: dayId, stepId: stepId)
        tab = .map
    }
}

struct StepFocus: Equatable {
    var dayId: String?
    var stepId: String
}

/// One leg of one item's journey (for the ride and step details sheet).
struct LegRoute: Identifiable, Hashable {
    var itemId: String
    var legId: String
    var id: String { itemId + "/" + legId }
}
