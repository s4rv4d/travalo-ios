import SwiftUI
import TripCore

// The Live Activity's pieces (Lock Screen banner, countdown, bar of legs), kept apart from the
// ActivityKit configuration in LegLiveActivity.swift.

/// "2:05 PM": clock times in 12 hours, like the rest of the app, in the phone's zone. A fixed
/// locale, so the device's region cannot turn it back into 24 hours.
enum Clock {
    static func text(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }
}

extension LiveLegContent {
    var link: URL { TravaloLink.step(dayId: dayId, stepId: legId).url }
    var tint: Color { Color(hexString: lineColor) ?? .wAccent }

    /// What the big countdown runs to: the departure while it is ahead, else the end of the leg.
    var countdownTarget: (date: Date, label: String)? {
        if let departs { return (departs, "until departure at") }
        if let arrives { return (arrives, kind == "walk" ? "until you get there at" : "until arrival at") }
        return nil
    }
}

/// A countdown that runs on its own between updates ("11:42"), or the arrival time once it is
/// past.
struct LegCountdown: View {
    var content: LiveLegContent

    var alignment: TextAlignment = .trailing

    var body: some View {
        if let target = content.countdownTarget?.date, target > Date() {
            Text(timerInterval: Date()...target, countsDown: true, showsHours: true)
                .monospacedDigit()
                .multilineTextAlignment(alignment)
                .lineLimit(1)
        } else if let arrives = content.arrives {
            Text(Clock.text(arrives)).monospacedDigit()
        } else {
            Image(systemName: content.symbol)
        }
    }
}

/// The journey's legs as a bar: done and under way in blue, rides ahead in their line colour.
struct SegmentBar: View {
    var segments: [LiveLegContent.Segment]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                // Walks are short marks, rides and other legs share the rest.
                if segment.kind == "walk" {
                    Capsule().fill(color(segment)).frame(width: 22, height: 6)
                } else {
                    Capsule().fill(color(segment)).frame(maxWidth: .infinity).frame(height: 6)
                }
            }
        }
    }

    private func color(_ segment: LiveLegContent.Segment) -> Color {
        switch segment.status {
        case "done": return Color.wAccentText
        case "active": return Color.wAccent
        default:
            if segment.kind == "ride" { return (Color(hexString: segment.color) ?? Color.wRaised).opacity(0.55) }
            return Color.wRaised
        }
    }
}

/// The Lock Screen banner.
struct LegLockScreenView: View {
    var content: LiveLegContent
    var isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Capsule().fill(content.tint).frame(width: 6, height: 24)
                Text(content.title)
                    .font(.title3.weight(.bold)).foregroundStyle(Color.wText)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 6)
                Text(isStale ? "Not updated" : "Step \(content.legIndex + 1) of \(content.legCount)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isStale ? Color.wWarning : Color.wGreen)
            }
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    LegCountdown(content: content, alignment: .leading)
                        .font(.wTime(44))
                        .foregroundStyle(Color.wText)
                        .fixedSize()
                    if let target = content.countdownTarget {
                        Text("\(target.label) \(Clock.text(target.date))")
                            .font(.subheadline).foregroundStyle(Color.wSecondary)
                    } else if let detail = content.detail {
                        Text(detail).font(.subheadline).foregroundStyle(Color.wSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let stops = content.stopsLeft {
                    InfoBox(label: "Stops", value: "\(stops)")
                }
                if content.kind == "ride", let to = content.toName {
                    InfoBox(label: "Off at", value: to)
                }
            }
            SegmentBar(segments: content.segments)
            HStack {
                if let next = content.nextTitle {
                    Text("Then: \(next)").lineLimit(1)
                }
                Spacer(minLength: 8)
                if let arrives = content.journeyArrives {
                    Text("Arrive \(Clock.text(arrives))")
                }
            }
            .font(.subheadline)
            .foregroundStyle(Color.wSecondary)
        }
        .padding(16)
        .environment(\.colorScheme, .dark)
    }
}

/// "STOPS 5" in a small raised box.
struct InfoBox: View {
    var label: String
    var value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(Color.wSecondary)
            Text(value).font(.wTime(value.count > 3 ? 15 : 24)).foregroundStyle(Color.wText)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(minWidth: 52, maxWidth: 110, minHeight: 52)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.wPage))
    }
}

// MARK: - Dynamic Island regions

/// Expanded, leading: the leg and its second line.
struct IslandTitle: View {
    var content: LiveLegContent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(content.title)
                .font(.headline).foregroundStyle(Color.wText)
                .lineLimit(1).minimumScaleFactor(0.8)
            if let detail = content.detail {
                Text(detail).font(.caption).foregroundStyle(Color.wSecondary).lineLimit(1)
            }
        }
        .padding(.leading, 4)
    }
}

/// Expanded, trailing: the big countdown.
struct IslandCountdown: View {
    var content: LiveLegContent

    var body: some View {
        LegCountdown(content: content)
            .font(.wTime(30))
            .foregroundStyle(Color.wAccentText)
            .frame(maxWidth: 110, alignment: .trailing)
            .padding(.trailing, 4)
    }
}

/// Expanded, bottom: the legs, "Guide me" into the app, what comes next and the arrival.
struct IslandBottom: View {
    var content: LiveLegContent
    /// Off only when drawn outside WidgetKit (snapshots), where links cannot be drawn.
    var linksToApp = true

    var body: some View {
        VStack(spacing: 10) {
            SegmentBar(segments: content.segments)
            HStack(spacing: 10) {
                let button = Text("Guide me")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Capsule().fill(Color.wAccent))
                    .foregroundStyle(.white)
                if linksToApp {
                    Link(destination: content.link) { button }
                } else {
                    button
                }
                VStack(alignment: .trailing, spacing: 2) {
                    if let next = content.nextTitle {
                        Text("Then: \(next)").font(.caption).foregroundStyle(Color.wSecondary).lineLimit(1)
                    }
                    if let arrives = content.journeyArrives {
                        Text("Arrive \(Clock.text(arrives))")
                            .font(.caption.weight(.semibold)).foregroundStyle(Color.wText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Compact, leading: the line's colour and the stops left (else the leg's symbol).
struct IslandCompactLeading: View {
    var content: LiveLegContent

    var body: some View {
        HStack(spacing: 5) {
            Capsule().fill(content.tint).frame(width: 5, height: 16)
            if let stops = content.stopsLeft {
                Text("\(stops)").font(.wTime(15)).foregroundStyle(Color.wText)
                Image(systemName: "stop.circle").font(.caption2).foregroundStyle(Color.wSecondary)
            } else {
                Image(systemName: content.symbol).font(.caption.weight(.semibold)).foregroundStyle(Color.wText)
            }
        }
        .padding(.leading, 2)
    }
}
