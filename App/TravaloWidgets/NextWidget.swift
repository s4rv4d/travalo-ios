import SwiftUI
import TripCore
import WidgetKit

/// "Next": the next step's time, title, line or platform, and "Leave in N min".
struct NextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotFile.widgetKinds.next, provider: TripProvider()) { entry in
            NextWidgetView(entry: entry)
        }
        .configurationDisplayName("Next")
        .description("Your next step, and when to leave for it.")
        .supportedFamilies(Self.families)
    }

    #if os(iOS)
    static let families: [WidgetFamily] = [.systemSmall, .accessoryRectangular, .accessoryInline]
    #else
    // The views are also rendered on a Mac for snapshots, where the Lock Screen families do not exist.
    static let families: [WidgetFamily] = [.systemSmall]
    #endif
}

struct NextWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: TripEntry

    /// What the widget says, whatever its size.
    struct Content {
        var overline: String
        var big: String?
        var title: String
        var detail: String?
        var footer: String?
        var footerColor: Color = .wGreen
        var link: URL
    }

    var content: Content {
        guard let snapshot = entry.snapshot, let moment = entry.moment else {
            return Content(overline: "Travalo", big: nil, title: "No trip yet", detail: "Open Travalo to add your trip.",
                           footer: nil, link: TravaloLink.today.url)
        }
        switch moment.phase {
        case .beforeTrip:
            let zone = TimeZone(identifier: snapshot.days.first?.zone ?? "") ?? .current
            return Content(
                overline: "Trip", big: WidgetText.untilTrip(snapshot.tripStart, from: entry.now, zone: zone),
                title: snapshot.tripTitle,
                detail: moment.next.map { "First: \($0.title)" + ($0.timeText.map { " · \($0)" } ?? "") },
                footer: nil, link: TravaloLink.today.url)
        case .afterTrip:
            return Content(overline: "Trip over", big: nil, title: snapshot.tripTitle,
                           detail: "That was the last day.", footer: nil, link: TravaloLink.today.url)
        case .during:
            if let current = moment.current {
                return Content(overline: "Now", big: current.timeText, title: current.title, detail: current.detail,
                               footer: moment.next.map { "Then: \($0.title)" }, footerColor: .wSecondary,
                               link: TravaloLink.step(dayId: current.dayId, stepId: current.id).url)
            }
            guard let next = moment.next else {
                return Content(overline: "Next", big: nil, title: "Nothing more today", detail: moment.day.map { "Day \($0.number)" },
                               footer: nil, link: TravaloLink.today.url)
            }
            let footer = WidgetText.countdown(for: next, at: entry.now)
            let isOtherDay = next.dayId != moment.day?.id
            return Content(
                overline: isOtherDay ? "Next · tomorrow" : "Next",
                big: next.timeText ?? (next.isTimeNotSet ? nil : "Next"),
                title: next.title, detail: next.detail ?? next.area,
                footer: footer, footerColor: footer == "Time not set" ? .wAmber : (footer == "Leave now" ? .wWarning : .wGreen),
                link: TravaloLink.step(dayId: next.dayId, stepId: next.id).url)
        }
    }

    var body: some View {
        let content = content
        Group {
            switch family {
            #if os(iOS)
            case .accessoryInline:
                Text([content.big, content.title].compactMap { $0 }.joined(separator: " "))
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text([content.overline.uppercased(), content.big].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2.weight(.bold))
                        .widgetAccentable()
                    Text(content.title).font(.headline).lineLimit(1)
                    if let footer = content.footer ?? content.detail {
                        Text(footer).font(.caption).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            default:
                small(content)
            }
        }
        .widgetURL(content.link)
        .containerBackground(for: .widget) { family == .systemSmall ? Color.wCard : Color.clear }
    }

    private func small(_ content: Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Overline(text: content.overline)
            if let big = content.big {
                Group {
                    if LocalTime.splitMeridiem(big).meridiem != nil {
                        // "8:50" in big numerals with a small "PM", so the number is not crowded.
                        Text.clock(big, big: .wTime(40), small: .wTime(17))
                    } else {
                        Text(big).font(.wTime(big.count > 6 ? 26 : 40))
                    }
                }
                .monospacedDigit()
                .foregroundStyle(Color.wText)
                .lineLimit(1).minimumScaleFactor(0.6)
            }
            Text(content.title)
                .font(.headline)
                .foregroundStyle(Color.wText)
                .lineLimit(2).minimumScaleFactor(0.85)
            if let detail = content.detail {
                Text(detail).font(.subheadline).foregroundStyle(Color.wSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let footer = content.footer {
                Text(footer).font(.subheadline.weight(.semibold)).foregroundStyle(content.footerColor).lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }
}

#Preview(as: .systemSmall) {
    NextWidget()
} timeline: {
    WidgetSamples.entry
}
