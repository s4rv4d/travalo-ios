import SwiftUI
import TripCore
import WidgetKit

/// "Today": the day's steps, with what is done, what is under way and what is next.
struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotFile.widgetKinds.today, provider: TripProvider()) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName("Today")
        .description("The day's steps: done, under way and next.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct TodayWidgetView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    var entry: TripEntry
    /// Set only when the view is drawn outside WidgetKit (snapshots), where the family cannot be.
    var familyOverride: WidgetFamily?

    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    @ScaledMetric(relativeTo: .largeTitle) private var heroScale: CGFloat = 1
    private var heroSize: CGFloat { (family == .systemLarge ? 44 : 36) * min(heroScale, 1.25) }

    private var rowCount: Int { family == .systemLarge ? 8 : 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(TravaloLink.today.url)
        .widgetCard()
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = entry.snapshot, let moment = entry.moment {
            if moment.phase != .afterTrip, let step = snapshot.flightFocus(at: entry.now), let flight = step.flight {
                flightView(step, flight: flight, snapshot: snapshot)
            } else {
                phaseView(snapshot, moment: moment)
            }
        } else {
            header(left: "Travalo", right: nil)
            message("No trip yet", detail: "Open Travalo to add your trip.")
        }
    }

    @ViewBuilder
    private func phaseView(_ snapshot: WidgetSnapshot, moment: WidgetMoment) -> some View {
        switch moment.phase {
        case .beforeTrip:
            beforeTrip(snapshot)
        case .afterTrip:
            header(left: snapshot.tripTitle, right: nil)
            message("The trip is over.", detail: "\(snapshot.days.count) days, all done.")
        case .during:
            if let day = moment.day {
                dayView(day, moment: moment, snapshot: snapshot)
            }
        }
    }

    // MARK: A flight

    /// The flight card; on the large widget, the steps after the flight under it.
    @ViewBuilder
    private func flightView(_ step: WidgetStep, flight: WidgetFlight, snapshot: WidgetSnapshot) -> some View {
        let card = FlightCard(step: step, flight: flight, snapshot: snapshot, now: entry.now, showsThen: family != .systemLarge)
        if family == .systemLarge {
            card.fixedSize(horizontal: false, vertical: true)
            // The steps after the flight still to do, its landing row left out (the card says it).
            let all = snapshot.days.flatMap { day in day.steps.map { (step: $0, day: day) } }
            let after = all.firstIndex { $0.step.id == step.id }.map { Array(all[($0 + 1)...]) } ?? []
            let list = after.filter { $0.step.kind.isStartable && $0.step.status != .done && $0.step.kind != .landing }
            if !list.isEmpty {
                Rectangle().fill(Color.wBorder).frame(height: 1).padding(.vertical, 6)
                ViewThatFits(in: .vertical) {
                    ForEach([6, 5, 4, 3, 2, 1], id: \.self) { count in
                        beforeList(Array(list.prefix(count)), highlightFirst: false)
                    }
                    Color.clear.frame(height: 0)
                }
            }
        } else {
            card
        }
    }

    // MARK: Before the trip

    /// Every step still to come, across days, in order, each with its day.
    private func upcoming(_ snapshot: WidgetSnapshot) -> [(step: WidgetStep, day: WidgetDay)] {
        snapshot.days.flatMap { day in day.steps.filter { $0.kind.isStartable && $0.status != .done }.map { ($0, day) } }
    }

    @ViewBuilder
    private func beforeTrip(_ snapshot: WidgetSnapshot) -> some View {
        let list = upcoming(snapshot)
        header(left: snapshot.tripTitle, right: list.first?.day.date.displayText)
        if let first = list.first {
            hero(first.step, snapshot: snapshot)
                .padding(.bottom, 4)
            // As many upcoming rows as the widget has room for at the current text size.
            let counts = family == .systemLarge ? [9, 8, 7, 6, 5, 4, 3, 2, 1] : [2, 1]
            ViewThatFits(in: .vertical) {
                ForEach(counts, id: \.self) { count in
                    beforeList(Array(list.prefix(count + 1)))
                }
                beforeList([first])
            }
        } else {
            message("Nothing planned yet", detail: "Open Travalo to add steps.")
        }
    }

    private func beforeList(_ items: [(step: WidgetStep, day: WidgetDay)], highlightFirst: Bool = true) -> some View {
        VStack(spacing: family == .systemLarge ? 9 : 3) {
            ForEach(Array(items.enumerated()), id: \.element.step.id) { index, item in
                beforeRow(item.step, day: item.day, isFirst: highlightFirst && index == 0)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func hero(_ step: WidgetStep, snapshot: WidgetSnapshot) -> some View {
        let text: String
        if let at = step.setOffAt, at > entry.now {
            let zone = TimeZone(identifier: snapshot.days.first?.zone ?? "") ?? .current
            text = WidgetText.heroCountdown(to: at, from: entry.now, zone: zone)
        } else {
            text = "Now"
        }
        return VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(.wTime(heroSize))
                .monospacedDigit()
                .foregroundStyle(Color.wText)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(step.kind == .landing ? "until it lands" : "until you leave")
                .font(.caption).foregroundStyle(Color.wSecondary).lineLimit(1)
        }
    }

    /// One upcoming step: the date in a fixed column, the title, then (first row) area and time, or the time.
    private func beforeRow(_ step: WidgetStep, day: WidgetDay, isFirst: Bool) -> some View {
        let dateFont = Font.system(.caption, design: .rounded).weight(.semibold)
        func line(showArea: Bool) -> some View { HStack(spacing: 10) {
            Text("Wed 28 Nov").font(dateFont).hidden().lineLimit(1).fixedSize()
                .overlay(alignment: .leading) {
                    Text(day.date.displayText).font(dateFont).foregroundStyle(Color.wAccentText).lineLimit(1).fixedSize()
                }
            Text(step.title)
                .font(.subheadline.weight(isFirst ? .semibold : .regular))
                .foregroundStyle(Color.wText)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if showArea, let area = step.area ?? step.detail {
                Text(area).font(.caption).foregroundStyle(Color.wSecondary).lineLimit(1).fixedSize()
            }
            if let time = step.timeText {
                Text(time).font(.caption.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(isFirst ? Color.wText : Color.wSecondary).lineLimit(1).fixedSize()
            }
        } }
        // The area only when the title keeps its whole line.
        let content = ViewThatFits(in: .horizontal) {
            if isFirst { line(showArea: true).fixedSize(horizontal: true, vertical: false) }
            line(showArea: false)
        }
        return Group {
            if familyOverride == nil {
                Link(destination: TravaloLink.step(dayId: step.dayId, stepId: step.id).url) { content }
            } else {
                content
            }
        }
    }

    /// A step's clock time (or symbol), never wrapped: "8:50" with a small "PM". A hidden
    /// "12:00 PM", the widest 12-hour value, sets the column's width, so the rows line up and
    /// the times keep their room at any text size.
    private func timeColumn(_ step: WidgetStep, done: Bool = false) -> some View {
        let font = Font.system(.subheadline, design: .rounded).weight(.semibold)
        let small = Font.system(.caption2, design: .rounded).weight(.semibold)
        return Text.clock("12:00 PM", big: font, small: small).monospacedDigit().hidden().lineLimit(1).fixedSize()
            .overlay(alignment: .leading) {
                if let time = step.timeText {
                    Text.clock(time, big: font, small: small).monospacedDigit().lineLimit(1).fixedSize()
                } else {
                    Image(systemName: step.symbol).font(.caption)
                }
            }
            .foregroundStyle(done ? Color.wSecondary : Color.wText)
    }

    @ViewBuilder
    private func dayView(_ day: WidgetDay, moment: WidgetMoment, snapshot: WidgetSnapshot) -> some View {
        let startable = day.steps.filter(\.kind.isStartable)
        let done = startable.filter { $0.status == .done }.count
        let isToday = entry.now >= day.start && entry.now < day.end
        let title = (isToday ? "Today · " : "\(day.date.displayText) · ") + "Day \(day.number)" + (day.city.isEmpty ? "" : " · \(day.city)")
        header(left: title, right: startable.isEmpty ? nil : "\(done) of \(startable.count) done")
        let focus = moment.current ?? (moment.next?.dayId == day.id ? moment.next : nil)
        let shown = window(day.steps, around: focus)
        let spare = rowCount - shown.count
        let later = spare > 0 ? laterSteps(after: day, in: snapshot, limit: spare) : []
        VStack(alignment: .leading, spacing: family == .systemLarge ? 4 : 2) {
            if day.steps.isEmpty {
                message("Nothing planned", detail: day.stay.map { "Tonight: \($0.name)" })
            } else {
                rows(shown, focus: focus)
            }
            // A short day: fill the rest with the steps of the days after it rather than leave it empty.
            if !later.isEmpty {
                ViewThatFits(in: .vertical) {
                    ForEach(Array((1...later.count).reversed()), id: \.self) { count in
                        laterSections(Array(later.prefix(count)))
                    }
                    Color.clear.frame(height: 0)
                }
            }
        }
    }

    /// Up to `limit` steps still to do on the days after `day`, in order, each with its day.
    private func laterSteps(after day: WidgetDay, in snapshot: WidgetSnapshot, limit: Int) -> [(step: WidgetStep, day: WidgetDay)] {
        guard let index = snapshot.days.firstIndex(where: { $0.id == day.id }) else { return [] }
        var result: [(step: WidgetStep, day: WidgetDay)] = []
        for later in snapshot.days[(index + 1)...] {
            for step in later.steps where step.kind.isStartable && step.status != .done {
                guard result.count < limit else { return result }
                result.append((step, later))
            }
        }
        return result
    }

    /// Later steps, under a label for each of their days.
    private func laterSections(_ items: [(step: WidgetStep, day: WidgetDay)]) -> some View {
        let days = items.reduce(into: [WidgetDay]()) { days, item in
            if days.last?.id != item.day.id { days.append(item.day) }
        }
        return VStack(alignment: .leading, spacing: family == .systemLarge ? 4 : 2) {
            ForEach(days) { day in
                laterSection(day, steps: items.filter { $0.day.id == day.id }.map(\.step))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func laterSection(_ day: WidgetDay, steps: [WidgetStep]) -> some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 4 : 2) {
            Text("\(day.date.displayText) · Day \(day.number)" + (day.city.isEmpty ? "" : " · \(day.city)"))
                .font(.caption2.weight(.bold))
                .tracking(0.4)
                .textCase(.uppercase)
                .foregroundStyle(Color.wAccentText)
                .lineLimit(1)
                .padding(.top, family == .systemLarge ? 8 : 5)
            rows(steps, focus: nil)
        }
    }

    /// `rowCount` steps around the focus: one before it (usually the last done), then on.
    private func window(_ steps: [WidgetStep], around focus: WidgetStep?) -> [WidgetStep] {
        guard steps.count > rowCount else { return steps }
        let index = focus.flatMap { focus in steps.firstIndex { $0.id == focus.id } } ?? (steps.lastIndex { $0.status == .done } ?? -1) + 1
        let start = max(0, min(index - 1, steps.count - rowCount))
        return Array(steps[start..<(start + rowCount)])
    }

    private func header(left: String, right: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Overline(text: left, color: .wSecondary)
            Spacer(minLength: 8)
            if let right {
                Text(right).font(.caption).foregroundStyle(Color.wSecondary).lineLimit(1)
            }
        }
        .padding(.bottom, 2)
    }

    private func message(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).foregroundStyle(Color.wText)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.wSecondary) }
        }
    }

    private func rows(_ steps: [WidgetStep], focus: WidgetStep?) -> some View {
        VStack(spacing: family == .systemLarge ? 4 : 2) {
            ForEach(steps) { step in
                if familyOverride == nil {
                    Link(destination: TravaloLink.step(dayId: step.dayId, stepId: step.id).url) {
                        row(step, highlighted: step.id == focus?.id)
                    }
                } else {
                    row(step, highlighted: step.id == focus?.id)
                }
            }
        }
    }

    private func row(_ step: WidgetStep, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            timeColumn(step, done: step.status == .done)
            Text(step.title)
                .font(.subheadline.weight(highlighted ? .semibold : .regular))
                .foregroundStyle(step.status == .done ? Color.wSecondary : Color.wText)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing(step, highlighted: highlighted)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, highlighted ? 8 : 0)
        .padding(.vertical, highlighted ? 6 : 4)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.wAccentSurface)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.wAccentText.opacity(0.9), lineWidth: 1))
            }
        }
        .padding(.horizontal, highlighted ? -8 : 0)
    }

    @ViewBuilder
    private func trailing(_ step: WidgetStep, highlighted: Bool) -> some View {
        switch step.status {
        case .done:
            Text("Done").foregroundStyle(Color.wGreen)
        case .active:
            Text("Now").foregroundStyle(Color.wAccentText)
        case .upcoming:
            if step.isTimeNotSet {
                Text("Time not set").foregroundStyle(Color.wAmber)
            } else if highlighted, let at = step.setOffAt, at > entry.now {
                Text("in " + WidgetText.duration(at.timeIntervalSince(entry.now))).foregroundStyle(Color.wAccentText)
            } else if let area = step.area {
                Text(area).font(.caption).foregroundStyle(Color.wSecondary)
            }
        }
    }
}

#Preview(as: .systemMedium) {
    TodayWidget()
} timeline: {
    WidgetSamples.entry
}

#Preview(as: .systemLarge) {
    TodayWidget()
} timeline: {
    WidgetSamples.entry
}

#Preview("Before trip", as: .systemMedium) {
    TodayWidget()
} timeline: {
    WidgetSamples.beforeTripEntry
}

#Preview("Before trip", as: .systemLarge) {
    TodayWidget()
} timeline: {
    WidgetSamples.beforeTripEntry
}

#Preview("Flight", as: .systemMedium) {
    TodayWidget()
} timeline: {
    WidgetSamples.beforeTripEntry
    WidgetSamples.boardingEntry
    WidgetSamples.inAirEntry
    WidgetSamples.connectionEntry
}

#Preview("Flight", as: .systemLarge) {
    TodayWidget()
} timeline: {
    WidgetSamples.beforeTripEntry
    WidgetSamples.inAirEntry
    WidgetSamples.connectionEntry
}
