import ActivityKit
import Foundation
import TripCore

// Compiled into both the app and the TravaloWidgets extension.

/// The Live Activity for the journey leg under way. One activity follows the person from leg to
/// leg (and from one journey to the next): everything that changes is in the content state.
struct LegActivityAttributes: ActivityAttributes {
    typealias ContentState = LiveLegContent

    var tripTitle: String
}
