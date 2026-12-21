import SwiftUI
import TripCore

/// The flight card of the Today widget: the flight and its status, the route from code to code
/// with the plane along it, both local times and the time in the air, then the terminal, seat and
/// leave-by time when known, and what comes after landing. Shown while a flight is next, under
/// way or just landed (`WidgetSnapshot.flightFocus(at:)`).
///
/// At larger text sizes the parts that matter least go first: the detail strip, then the cities,
/// then the line under it.
struct FlightCard: View {
    var step: WidgetStep
    var flight: WidgetFlight
    var snapshot: WidgetSnapshot
    var now: Date
    /// "Then <the step after landing>" in the line under the card (off when a list follows it).
    var showsThen = true

    @ScaledMetric(relativeTo: .title) private var codeScale: CGFloat = 1
    private var codeSize: CGFloat { 27 * min(codeScale, 1.2) }

    private var phase: WidgetFlight.Phase { flight.phase(at: now) }
    private var leaveBy: Date? { flight.leaveBy ?? step.leaveBy }

    var body: some View {
        ViewThatFits(in: .vertical) {
            card(strip: true, cities: true, footer: true)
            card(strip: false, cities: true, footer: true)
            card(strip: false, cities: false, footer: true)
            card(strip: false, cities: false, footer: false)
        }
    }

    private func card(strip: Bool, cities: Bool, footer: Bool) -> some View {
        let details = strip ? self.details : []
        let footerParts = footer ? self.footerParts : nil
        return VStack(alignment: .leading, spacing: 0) {
            header
            Spacer(minLength: 6)
            route(cities: cities)
            if !details.isEmpty {
                Spacer(minLength: 6)
                detailStrip(details)
            }
            if let footerParts {
                Spacer(minLength: 6)
                footerLine(footerParts)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "airplane")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.wAccentText)
            Text(flight.number)
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(Color.wText)
                .lineLimit(1)
                .fixedSize()
            ViewThatFits(in: .horizontal) {
                if let airline = flight.airline { Text("\(airline) · \(flight.departDateText)") }
                Text(flight.departDateText)
                Color.clear.frame(width: 0, height: 0)
            }
            .font(.caption)
            .foregroundStyle(Color.wSecondary)
            .lineLimit(1)
            Spacer(minLength: 6)
            chip
        }
    }

    private var chip: some View {
        let text = WidgetText.flightStatus(flight, leaveBy: leaveBy, at: now)
        let color: Color = switch phase {
        case .boarding: .wAmber
        case .landed: .wGreen
        case .inAir: .wAccentText
        case .upcoming: text == "Leave now" ? .wAmber : .wAccentText
        }
        return Text(text)
            .font(.caption.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.16)))
            .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 0.5))
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)
    }

    // MARK: Route

    private func route(cities: Bool) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 10) {
                code(flight.from.label)
                RouteLine(progress: linePosition, flown: lineFlown)
                    .frame(height: 22)
                code(flight.to.label)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                clock(flight.from.timeText)
                Spacer(minLength: 4)
                Text(flight.durationText)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.wSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    clock(flight.to.timeText)
                    if let offset = flight.arrivalDayOffsetText {
                        Text(offset)
                            .font(.system(.caption2, design: .rounded).weight(.bold))
                            .foregroundStyle(Color.wAccentText)
                            .baselineOffset(5)
                            .fixedSize()
                    }
                }
            }
            if cities {
                HStack(spacing: 8) {
                    Text(flight.from.city)
                    Spacer(minLength: 4)
                    Text(flight.to.city)
                }
                .font(.caption2)
                .foregroundStyle(Color.wSecondary)
                .lineLimit(1)
            }
        }
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.wTime(codeSize))
            .foregroundStyle(Color.wText)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: text.count <= 4, vertical: false)
    }

    private func clock(_ text: String) -> some View {
        Text.clock(text, big: .system(.footnote, design: .rounded).weight(.semibold),
                   small: .system(.caption2, design: .rounded).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.wText)
            .lineLimit(1)
            .fixedSize()
    }

    /// Where the plane sits: halfway before take-off (a boarding pass), at the progress point in
    /// the air, at the end once landed.
    private var linePosition: Double {
        switch phase {
        case .upcoming, .boarding: 0.5
        case .inAir: flight.progress(at: now)
        case .landed: 1
        }
    }

    private var lineFlown: Bool { phase == .inAir || phase == .landed }

    // MARK: Details

    /// Terminal, gate, seat, leave-by and layover: only the ones known, most useful first after
    /// the terminal.
    private var details: [(label: String, value: String)] {
        var items: [(String, String)] = []
        let beforeTakeOff = phase == .upcoming || phase == .boarding
        if let terminal = beforeTakeOff ? flight.from.terminal : flight.to.terminal {
            items.append(beforeTakeOff ? ("Terminal", terminal) : ("Lands at", "T\(terminal)"))
        }
        if beforeTakeOff, let gate = flight.gate { items.append(("Gate", gate)) }
        if let seat = flight.seat { items.append(("Seat", seat)) }
        if phase == .upcoming, let leaveBy, leaveBy > now,
           let text = LocalTime(instant: leaveBy, zone: flight.from.zone)?.timeText {
            items.append(("Leave by", text))
        }
        if beforeTakeOff, let connection = snapshot.connection(before: step) {
            items.append(("Layover", WidgetText.shortDuration(connection.layover)))
        }
        return items.map { (label: $0.0, value: $0.1) }
    }

    private func detailStrip(_ items: [(label: String, value: String)]) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...items.count).reversed(), id: \.self) { count in
                stripRow(Array(items.prefix(count)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.wPage.opacity(0.7)))
    }

    private func stripRow(_ items: [(label: String, value: String)]) -> some View {
        HStack(spacing: 14) {
            ForEach(items, id: \.label) { item in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(item.label.uppercased())
                        .font(.caption2.weight(.bold))
                        .tracking(0.4)
                        .foregroundStyle(Color.wSecondary)
                    Text(item.value)
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.wText)
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
    }

    // MARK: Footer

    /// The small countdown (or the connection) and what comes after landing.
    private struct Footer {
        var lead: String?
        var then: WidgetStep?
    }

    private var footerParts: Footer? {
        var lead = WidgetText.flightCountdown(flight, leaveBy: leaveBy, at: now)
        if lead == nil, phase == .upcoming || phase == .boarding, let connection = snapshot.connection(before: step) {
            lead = "Connecting in \(connection.city)"
        }
        let then = showsThen ? snapshot.step(after: step)?.step : nil
        if lead == nil, then == nil { return nil }
        return Footer(lead: lead, then: then)
    }

    /// The countdown, then what follows landing while at least a few words of it fit; else the
    /// countdown alone (or, with no countdown, the next step cut short).
    private func footerLine(_ parts: Footer) -> some View {
        ViewThatFits(in: .horizontal) {
            footerRow(parts, thenIdealWidth: nil)
            footerRow(parts, thenIdealWidth: 90)
            if parts.lead != nil {
                footerRow(Footer(lead: parts.lead, then: nil), thenIdealWidth: nil)
            }
            footerRow(parts, thenIdealWidth: 0)
        }
    }

    /// `thenIdealWidth`: nil to ask for the whole "Then" line, else the width it asks for (it takes
    /// what is left and cuts its title to fit).
    private func footerRow(_ parts: Footer, thenIdealWidth: CGFloat?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let lead = parts.lead {
                Text(lead)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.wAccentText)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let then = parts.then {
                if parts.lead != nil {
                    Text("·").font(.caption).foregroundStyle(Color.wSecondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    thenLead(then).fixedSize()
                    let title = Text(then.title).foregroundStyle(Color.wText).lineLimit(1)
                    if let thenIdealWidth {
                        title.frame(minWidth: 0, idealWidth: thenIdealWidth, maxWidth: .infinity, alignment: .leading)
                    } else {
                        title.fixedSize()
                    }
                }
                .font(.caption)
                .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
    }

    /// "Then 2:05 PM", before the title of the step after landing (the time first, so a long
    /// title is what gets cut).
    private func thenLead(_ next: WidgetStep) -> Text {
        let lead = Text("Then").fontWeight(.semibold).foregroundStyle(Color.wSecondary)
        guard let time = next.timeText else { return lead }
        return Text("\(lead) \(Text(time).fontWeight(.semibold).foregroundStyle(Color.wText))")
    }
}

/// The route between the two codes: a dotted line still to fly, a solid one flown, and the plane.
private struct RouteLine: View {
    /// Where the plane sits, 0 to 1.
    var progress: Double
    /// Draw the part behind the plane as flown.
    var flown: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, mid = geometry.size.height / 2
            let inset: CGFloat = 9
            let x = inset + (width - 2 * inset) * progress
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 3, y: mid))
                    path.addLine(to: CGPoint(x: width - 3, y: mid))
                }
                .stroke(Color.wSecondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.1, 4.5]))
                if flown {
                    Path { path in
                        path.move(to: CGPoint(x: 3, y: mid))
                        path.addLine(to: CGPoint(x: x, y: mid))
                    }
                    .stroke(Color.wAccentText, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                Circle().fill(flown ? Color.wAccentText : Color.wSecondary.opacity(0.8))
                    .frame(width: 5, height: 5).position(x: 2.5, y: mid)
                Circle().stroke(Color.wSecondary.opacity(0.8), lineWidth: 1.2)
                    .frame(width: 5, height: 5).position(x: width - 2.5, y: mid)
                Image(systemName: "airplane")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.wAccentText)
                    .padding(3)
                    .background(Circle().fill(Color.wCard))
                    .position(x: x, y: mid)
            }
        }
    }
}
