import SwiftUI
import WidgetKit

/// Home screen and Lock Screen widgets, and the Live Activity for the leg under way. Everything
/// comes from the snapshot the app writes to the App Group (or, for the Live Activity, from the
/// app's updates); the extension never reads the trip itself.
@main
struct TravaloWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NextWidget()
        TonightWidget()
        TodayWidget()
        LegLiveActivity()
    }
}
