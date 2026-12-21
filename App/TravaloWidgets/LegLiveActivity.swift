import ActivityKit
import SwiftUI
import TripCore
import WidgetKit

/// The Live Activity for the journey leg under way: the Lock Screen banner and the Dynamic
/// Island (compact, minimal, expanded), as in the island.png and lock.png wireframes.
struct LegLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LegActivityAttributes.self) { context in
            LegLockScreenView(content: context.state, isStale: context.isStale)
                .activityBackgroundTint(Color.wCard)
                .activitySystemActionForegroundColor(Color.wText)
                .widgetURL(context.state.link)
        } dynamicIsland: { context in
            let content = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    IslandTitle(content: content)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    IslandCountdown(content: content)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandBottom(content: content)
                }
            } compactLeading: {
                IslandCompactLeading(content: content)
            } compactTrailing: {
                LegCountdown(content: content)
                    .font(.wTime(15))
                    .foregroundStyle(Color.wAccentText)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: content.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(content.tint)
            }
            .widgetURL(content.link)
            .keylineTint(Color.wAccentText)
        }
    }
}

#Preview("Lock Screen", as: .content, using: LegActivityAttributes(tripTitle: "Japan")) {
    LegLiveActivity()
} contentStates: {
    WidgetSamples.liveContent
}

#Preview("Island expanded", as: .dynamicIsland(.expanded), using: LegActivityAttributes(tripTitle: "Japan")) {
    LegLiveActivity()
} contentStates: {
    WidgetSamples.liveContent
}

#Preview("Island compact", as: .dynamicIsland(.compact), using: LegActivityAttributes(tripTitle: "Japan")) {
    LegLiveActivity()
} contentStates: {
    WidgetSamples.liveContent
}
