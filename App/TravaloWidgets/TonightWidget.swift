import SwiftUI
import TripCore
import WidgetKit

/// "Tonight": where tonight is spent and from when. Never the door code: only where to find it.
struct TonightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotFile.widgetKinds.tonight, provider: TripProvider()) { entry in
            TonightWidgetView(entry: entry)
        }
        .configurationDisplayName("Tonight")
        .description("Tonight's stay and its check-in time.")
        .supportedFamilies([.systemSmall])
    }
}

struct TonightWidgetView: View {
    var entry: TripEntry

    var body: some View {
        let moment = entry.moment
        let stay = moment?.stay
        let link = stay.flatMap { stay in stay.goToStepId.map { TravaloLink.step(dayId: stay.goToDayId, stepId: $0).url } }
        VStack(alignment: .leading, spacing: 4) {
            Overline(text: moment?.phase == .beforeTrip ? "First night" : "Tonight")
            if let stay {
                Text(stay.name)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.wText)
                    .lineLimit(3).minimumScaleFactor(0.75)
                Text(stay.isCheckInNight ? "Check-in from \(stay.checkInText)" : "Check-out \(stay.checkOutText)")
                    .font(.subheadline)
                    .foregroundStyle(Color.wSecondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Text("Door code in the app")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.wText)
                    .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(emptyTitle(moment))
                    .font(.headline)
                    .foregroundStyle(Color.wText)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(link ?? TravaloLink.today.url)
        .widgetCard()
    }

    private func emptyTitle(_ moment: WidgetMoment?) -> String {
        guard let moment else { return entry.snapshot == nil ? "No trip yet" : "No stay booked tonight" }
        switch moment.phase {
        case .afterTrip: return "The trip is over"
        default: return "No stay booked tonight"
        }
    }
}

#Preview(as: .systemSmall) {
    TonightWidget()
} timeline: {
    WidgetSamples.entry
}
