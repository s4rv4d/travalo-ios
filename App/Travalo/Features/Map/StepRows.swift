import SwiftUI
import TripCore

// The day's steps in two levels on one continuous line, transit-app style. Top-level steps (the
// landing, "Go to" a place, booked items, free time) sit on the main line with their time on the
// left. A journey's legs are the children of its "Go to" step: indented on an inner line that
// branches off the main line and joins it again after the last leg. Every node is the step's
// status control; tapping the words opens the step's details.

/// Where things sit across a row (points from the leading edge).
enum StepGrid {
    static let timeWidth: CGFloat = 56
    static let mainX: CGFloat = 74
    static let innerX: CGFloat = 104
    static let topContent: CGFloat = 98
    static let childContent: CGFloat = 126
    static let topNodeY: CGFloat = 26
    static let childNodeY: CGFloat = 24
}

/// One row of the list, worked out from the groups.
struct StepRowModel: Identifiable {
    var step: DayStep
    var isChild: Bool
    var spec: RailSpec
    /// For a parent row: its group (children, collapsed or not).
    var group: DayStepGroup?
    var isExpanded = false
    var isLastChild = false
    var id: String { step.id }
}

@MainActor
enum StepRows {
    /// Rows for the groups, with the line's pieces: the trunk joins the top-level steps; each
    /// expanded journey hangs its legs on a branch.
    static func rows(_ groups: [DayStepGroup], expanded: (DayStepGroup) -> Bool) -> [StepRowModel] {
        var rows: [StepRowModel] = []
        for (g, group) in groups.enumerated() {
            let isFirst = g == 0, isLast = g == groups.count - 1
            let parentStyle: RailStyle = group.parent.kind.isFree ? .free : .plain
            let nextIsFree = !isLast && groups[g + 1].parent.kind.isFree
            let above: RailStyle? = isFirst ? nil : (group.parent.kind.isFree || groups[g - 1].parent.kind.isFree ? .free : .plain)
            let below: RailStyle? = isLast ? nil : (nextIsFree || group.parent.kind.isFree ? .free : parentStyle)
            let open = !group.children.isEmpty && expanded(group)
            rows.append(StepRowModel(
                step: group.parent, isChild: false,
                spec: RailSpec(mainX: StepGrid.mainX, innerX: StepGrid.innerX, nodeY: StepGrid.topNodeY,
                               mainAbove: above, mainBelow: open ? .plain : below),
                group: group.children.isEmpty ? nil : group, isExpanded: open))
            guard open else { continue }
            let styles = group.children.map { RailStyle.own($0) }
            for (index, child) in group.children.enumerated() {
                let own = styles[index]
                let last = index == group.children.count - 1
                var spec = RailSpec(mainX: StepGrid.mainX, innerX: StepGrid.innerX, nodeY: StepGrid.childNodeY,
                                    mainAbove: isLast ? nil : .plain, isChild: true)
                spec.innerAbove = index == 0 ? (own.isRide ? .walk : own) : tail(index - 1, styles)
                spec.branchIn = index == 0
                // The branch joins the main line again, unless nothing follows on the day.
                spec.innerBelow = last ? (isLast ? nil : (own.isRide ? .walk : own)) : tail(index, styles)
                spec.rejoin = last && !isLast
                if own.isRide { spec.ride = own }
                rows.append(StepRowModel(step: child, isChild: true, spec: spec, isLastChild: last))
            }
        }
        return rows
    }

    /// The inner line leaving child `index`: a ride hands over to what follows once you are off
    /// the train; anything else keeps its own look.
    private static func tail(_ index: Int, _ styles: [RailStyle]) -> RailStyle {
        guard styles[index].isRide else { return styles[index] }
        let next = index + 1 < styles.count ? styles[index + 1] : .walk
        return next.isRide ? .transfer : next
    }
}

extension RailStyle {
    var isRide: Bool { if case .ride = self { return true } else { return false } }
}

extension DayStep.Kind {
    var isFree: Bool { if case .free = self { return true } else { return false } }
}

/// The rows of the day on the line.
struct StepRail: View {
    let groups: [DayStepGroup]
    let context: DayContext
    var selectedId: String?
    var expanded: (DayStepGroup) -> Bool = { _ in true }
    var onToggle: (DayStepGroup) -> Void = { _ in }
    /// The collapsed sheet's journeys, by row id: the "Go to" row shows a one-line summary of
    /// its legs instead of folding them, and Start begins the first open leg.
    var folded: [String: UpNextRow] = [:]
    var onOpen: (DayStep) -> Void
    var onStart: (DayStep) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(StepRows.rows(groups, expanded: expanded).enumerated()), id: \.element.id) { index, row in
                StepRow(row: row, context: context, isSelected: row.id == selectedId, folded: folded[row.id],
                        onOpen: { onOpen(row.step) }, onStart: onStart, onToggle: { row.group.map(onToggle) },
                        onOpenStep: onOpen)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .slideIn(index: index)
            }
        }
    }
}

/// One row: time, node on the line, words, and the Start or Stop control (or, for a journey,
/// the button that folds its legs away).
struct StepRow: View {
    @Environment(TripStore.self) private var store
    @Environment(WalkingRoutes.self) private var routes
    @Environment(StepTracker.self) private var tracker
    let row: StepRowModel
    let context: DayContext
    var isSelected = false
    /// Set on a journey row of the collapsed sheet (see `StepRail.folded`).
    var folded: UpNextRow?
    var onOpen: () -> Void = {}
    var onStart: (DayStep) -> Void = { _ in }
    var onToggle: () -> Void = {}
    /// Opens any step of the day (the "Go to" row's badge opens the first step with a finding).
    var onOpenStep: (DayStep) -> Void = { _ in }

    private var step: DayStep { row.step }
    private var trip: EffectiveTrip { context.trip }
    private var status: JourneyLegStatus { step.status(in: trip) }
    private var groupHoldsActive: Bool { row.group?.legs.contains(where: \.isActive) ?? false }

    var body: some View {
        switch step.kind {
        case .free(let block): freeRow(block)
        case .transfer: transferRow
        default: mainRow
        }
    }

    // MARK: Main rows

    private var mainRow: some View {
        HStack(alignment: .top, spacing: 0) {
            timeColumn
            Color.clear.frame(width: (row.isChild ? StepGrid.childContent : StepGrid.topContent) - StepGrid.timeWidth, height: 1)
            VStack(alignment: .leading, spacing: 0) {
                Button(action: onOpen) {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, row.isChild ? 12 : 14)
                        .padding(.bottom, row.isChild ? 12 : 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the details of this step")
                checkBadge
            }
            trailing
        }
        .padding(.trailing, 8)
        .frame(minHeight: row.isChild ? 48 : 56, alignment: .top)
        .overlay(alignment: .bottom) {
            if row.isChild, !row.isLastChild {
                Rectangle().fill(Color.tvHairline).frame(height: 1).padding(.leading, StepGrid.childContent).padding(.trailing, 16)
            }
        }
        .background(alignment: .topLeading) { RailCanvas(spec: row.spec) }
        .overlay(alignment: .topLeading) { node }
        .background {
            if status == .active || isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(status == .active ? Color.tvAccentSurface : Color.tvRaised.opacity(0.45))
                    .overlay {
                        if status == .active {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvAccent.opacity(0.55), lineWidth: 1)
                        }
                    }
                    .padding(.leading, row.isChild ? StepGrid.innerX - 22 : StepGrid.mainX - 24)
                    .padding(.trailing, 4)
                    .padding(.vertical, 2)
            }
        }
        .opacity(status == .done && step.leg != nil ? 0.5 : (status == .done ? 0.6 : 1))
        .animation(.snappy, value: status)
        .id(step.id)
    }

    /// "Check this route": on a step with findings, and on the "Go to" row when any step has one.
    @ViewBuilder
    private var checkBadge: some View {
        switch step.kind {
        case .leg(let leg, let itemId, _):
            RouteCheckBadge(itemId: itemId, legId: leg.id, onEdit: onOpen).padding(.bottom, 8)
        case .arrival:
            if let itemId = step.itemId {
                RouteCheckBadge(itemId: itemId, legId: nil, onEdit: openFlaggedStep).padding(.bottom, 8)
            }
        default:
            EmptyView()
        }
    }

    /// The first step of this journey with a warning, else the "Go to" step itself.
    private func openFlaggedStep() {
        let check = step.itemId.flatMap { trip.journeys[$0]?.check }
        let flagged = context.steps.first { candidate in
            guard let leg = candidate.leg, candidate.itemId == step.itemId else { return false }
            return check?.activeWarnings(forLeg: leg.id).isEmpty == false
        }
        onOpenStep(flagged ?? step)
    }

    /// The time on the left of the main line.
    @ViewBuilder
    private var timeColumn: some View {
        let text = timeText
        // "8:50" over a small "PM" (and a zone city, when the time is in another zone): the
        // column is narrow, so the meridiem sits beneath instead of squeezing the clock.
        let parts = (text ?? "").split(separator: " ", maxSplits: 2).map(String.init)
        let stacked = parts.count >= 2 && (parts[1] == "AM" || parts[1] == "PM")
        VStack(alignment: .trailing, spacing: 0) {
            Text(stacked ? parts[0] : (text ?? ""))
                .font(row.isChild ? .caption.weight(.semibold) : .tvTime(.subheadline))
                .monospacedDigit()
                .foregroundStyle(row.isChild ? Color.tvSecondary : Color.tvText)
                .lineLimit(1).minimumScaleFactor(0.7)
            if stacked {
                Text(parts[1]).font(.caption2.weight(.semibold)).foregroundStyle(Color.tvSecondary).lineLimit(1)
                if parts.count == 3 {
                    Text(parts[2]).font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.tvSecondary)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
            }
        }
        .frame(width: StepGrid.timeWidth - 6, alignment: .trailing)
        .padding(.top, row.isChild ? 14 : 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text ?? "")
        .accessibilityHidden(text == nil)
    }

    private var timeText: String? {
        switch step.kind {
        case .leg(let leg, _, _): return leg.departs?.timeText
        case .landing: return step.entry?.start.time(inDay: context.day.zone)
        case .item:
            guard let entry = step.entry, !entry.isUntimed else { return nil }
            return entry.start.time(inDay: context.day.zone)
        case .arrival: return journeyTiming.flatMap { LocalTime(instant: $0.start, zone: context.day.zone)?.timeText }
        default: return nil
        }
    }

    @ViewBuilder
    private var node: some View {
        let symbol = StepText.symbol(step, in: trip)
        Button(action: toggleStatus) {
            Group {
                if row.isChild {
                    ChildNode(status: status, style: RailStyle.own(step))
                } else if step.entry?.isTimeNotSet == true, status != .active, status != .done {
                    TimeNotSetNode(symbol: symbol)
                } else {
                    TopNode(status: status, symbol: symbol, holdsActive: groupHoldsActive)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!step.isStartable)
        .offset(x: (row.isChild ? StepGrid.innerX : StepGrid.mainX) - 22,
                y: (row.isChild ? StepGrid.childNodeY : StepGrid.topNodeY) - 22)
        .accessibilityLabel(statusText(status))
        .accessibilityHint(step.isStartable ? (status == .active ? "Stops this step" : "Starts this step") : "")
    }

    @ViewBuilder
    private var trailing: some View {
        if let group = row.group {
            Button(action: onToggle) {
                VStack(spacing: 2) {
                    Image(systemName: "chevron.down").font(.system(.footnote).weight(.bold))
                        .rotationEffect(.degrees(row.isExpanded ? 0 : -90))
                    Text("\(group.legs.count)").font(.caption2.weight(.semibold)).monospacedDigit()
                }
                .foregroundStyle(Color.tvAccentText)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.isExpanded ? "Hide the \(group.legs.count) steps" : "Show the \(group.legs.count) steps")
        } else if let folded {
            startPill(for: folded.startStep).padding(.top, 6)
        } else if step.isStartable {
            statusPill.padding(.top, row.isChild ? 4 : 6)
        }
    }

    private func startPill(for target: DayStep) -> some View {
        Button { onStart(target) } label: {
            Text("Start").font(.system(.caption).weight(.bold)).foregroundStyle(Color.tvAccentText)
                .padding(.vertical, 8).padding(.horizontal, 14)
                .background(Color.tvAccentSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.tvAccent.opacity(0.45), lineWidth: 1))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start: " + StepText.title(step, in: trip))
    }

    @ViewBuilder
    private var statusPill: some View {
        switch status {
        case .active:
            Button { withAnimation(.snappy) { _ = store.stop(step) } } label: {
                Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    .font(.system(.caption).weight(.bold)).foregroundStyle(Color.white)
                    .padding(.vertical, 8).padding(.horizontal, 12)
                    .background(Color.tvAccent, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop: " + StepText.title(step, in: trip))
        case .done:
            Color.clear.frame(width: 8, height: 44)
        default:
            Button { onStart(step) } label: {
                Text("Start").font(.system(.caption).weight(.bold)).foregroundStyle(Color.tvAccentText)
                    .padding(.vertical, 8).padding(.horizontal, 14)
                    .background(Color.tvAccentSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.tvAccent.opacity(0.45), lineWidth: 1))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start: " + StepText.title(step, in: trip))
        }
    }

    /// The node: start when not started, stop when active, back to not started when done.
    private func toggleStatus() {
        guard step.isStartable else { return }
        withAnimation(.snappy) {
            switch status {
            case .active: _ = store.stop(step)
            case .done: _ = store.reopen(step)
            default: onStart(step)
            }
        }
    }

    // MARK: Words

    @ViewBuilder
    private var content: some View {
        switch step.kind {
        case .leg(let leg, let itemId, _):
            switch leg.kind {
            case .ride: rideContent(leg)
            case .walk: walkContent(leg, itemId: itemId)
            default: words(leg.title, secondary: [leg.minutes.map { durationText(minutes: $0) }, leg.notes].compactMap { $0 }.joined(separator: " · "))
            }
        case .landing:
            words(StepText.title(step, in: trip), secondary: landingDetail)
        case .item:
            itemContent
        case .arrival:
            if let folded { foldedContent(folded) } else { parentContent }
        default:
            EmptyView()
        }
    }

    /// A journey in the collapsed sheet: where it goes and its legs on one line
    /// ("Skyliner → JR → Keiō · 87 min").
    private func foldedContent(_ folded: UpNextRow) -> some View {
        words(StepText.title(step, in: trip), secondary: folded.summary)
    }

    /// Title, a secondary line (time, duration) and an optional tertiary line (details).
    private func words(_ title: String, secondary: String?, tertiary: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(row.isChild ? .system(.subheadline).weight(.semibold) : .tvHeadline)
                .foregroundStyle(Color.tvText)
                .multilineTextAlignment(.leading)
                .strikethrough(step.entry?.isCancelled == true && !row.isChild)
            if let secondary, !secondary.isEmpty {
                Text(secondary).font(.tvCaption).foregroundStyle(Color.tvSecondary).multilineTextAlignment(.leading)
            }
            if let tertiary, !tertiary.isEmpty {
                Text(tertiary).font(.caption).foregroundStyle(Color.tvSecondary.opacity(0.75)).multilineTextAlignment(.leading)
            }
        }
    }

    private var landingDetail: String? {
        guard let bookingId = step.entry?.landingBookingId, case .flight(let flight)? = trip.bookings[bookingId]?.details else { return nil }
        var parts = [flight.number, "from \(flight.from.label)"]
        if let terminal = flight.to.terminal?.trimmingCharacters(in: .whitespaces), !terminal.isEmpty {
            parts.append(terminal.lowercased().hasPrefix("terminal") ? terminal : "Terminal \(terminal)")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var itemContent: some View {
        if let entry = step.entry {
            VStack(alignment: .leading, spacing: 6) {
                words(StepText.itemTitle(entry.item, in: trip), secondary: itemDetail(entry), tertiary: placeLine(entry))
                plannedRideEstimate(entry)
                if entry.isTimeNotSet { TimeNotSetPill(itemId: entry.item.id) }
                bookingSteps(entry)
            }
        }
    }

    /// A train planned but not bought yet: about how long it takes ("Ride about 2 h 15 min"),
    /// until the ticket's times are added.
    @ViewBuilder
    private func plannedRideEstimate(_ entry: ScheduledItem) -> some View {
        if let minutes = entry.estimatedRideMinutes {
            Label("Ride about \(durationText(minutes: minutes)) · arrive about \(entry.end.time(inDay: context.day.zone))",
                  systemImage: "tram.fill")
                .font(.tvCaption).foregroundStyle(Color.tvSecondary)
        }
    }

    /// A booking's own timed steps (meet, the bus leaves, arrive), under the item that stands
    /// for it.
    @ViewBuilder
    private func bookingSteps(_ entry: ScheduledItem) -> some View {
        if let booking = trip.booking(for: entry.item), !booking.steps.isEmpty,
           entry.anchor != nil, entry.anchor == booking.anchors.first?.anchor {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(booking.steps) { bookingStep in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(bookingStep.time.map { $0.time(inDay: context.day.zone) } ?? "")
                            .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Color.tvSecondary)
                            .frame(minWidth: 40, alignment: .leading)
                        Text(bookingStep.title).font(.caption).foregroundStyle(Color.tvSecondary)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(Color.tvBorder).frame(width: 2) }
        }
    }

    private func itemDetail(_ entry: ScheduledItem) -> String? {
        var parts: [String] = []
        if !entry.isUntimed, entry.end.instant > entry.start.instant {
            let minutes = Int(entry.end.instant.timeIntervalSince(entry.start.instant) / 60)
            parts.append("until \(entry.end.time(inDay: context.day.zone)) · \(durationText(minutes: minutes))")
        }
        if let booking = trip.booking(for: entry.item) {
            if entry.isCancelled { parts.append("Cancelled") }
            else if booking.status != .confirmed { parts.append(booking.status.label) }
            else if trip.isBookingFixed(entry.item), entry.stayRole == nil { parts.append("Booked") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func placeLine(_ entry: ScheduledItem) -> String? {
        guard entry.stayRole == nil, let place = trip.destinationPlace(of: entry.item), place.name != entry.item.title else { return nil }
        return place.name
    }

    private var journeyTiming: JourneyTiming? {
        guard let entry = step.entry, let journey = trip.journeys[entry.item.id] else { return nil }
        return JourneyRules.timing(of: journey, for: entry, in: trip, now: context.isToday ? context.now : nil) {
            $0.kind == .walk ? StepText.walkMinutes($0, routes: routes) : nil
        }
    }

    /// The "Go to" step over its legs: total time, rides and changes, arrival; while folded, the
    /// leg under way.
    private var parentContent: some View {
        let legs = row.group?.legs ?? []
        let rides = legs.filter { $0.kind == .ride }.count
        var secondary: [String] = []
        if let timing = journeyTiming {
            secondary.append(durationText(minutes: timing.minutes))
            if let arrive = LocalTime(instant: timing.arrival, zone: context.day.zone) { secondary.append("arrive \(arrive.timeText)") }
        } else if status == .done {
            secondary.append("Arrived")
        }
        var tertiary: [String] = []
        switch rides {
        case 0: tertiary.append("On foot")
        case 1: tertiary.append("1 ride, no changes")
        default: tertiary.append("\(rides) rides, \(rides - 1) \(rides == 2 ? "change" : "changes")")
        }
        if !row.isExpanded, let active = row.group?.children.first(where: { $0.leg?.isActive == true }) {
            tertiary = ["Now: " + StepText.title(active, in: trip)]
        } else if let area = step.entry.flatMap({ trip.destinationPlace(of: $0.item)?.address.flatMap(PlaceLookup.area(fromAddress:)) }) {
            tertiary.append(area)
        }
        return VStack(alignment: .leading, spacing: 6) {
            words(StepText.title(step, in: trip), secondary: secondary.joined(separator: " · "),
                  tertiary: tertiary.joined(separator: " · "))
            if let entry = step.entry {
                plannedRideEstimate(entry)
                if entry.isTimeNotSet, entry.estimatedRideMinutes != nil { TimeNotSetPill(itemId: entry.item.id) }
                bookingSteps(entry)
            }
            if !row.isExpanded {
                HStack(spacing: 4) {
                    ForEach(legs) { leg in
                        if leg.kind == .ride { LineBadge(leg: leg) } else {
                            Image(systemName: leg.kind.symbol).font(.caption2).foregroundStyle(Color.tvSecondary)
                        }
                        if leg.id != legs.last?.id {
                            Image(systemName: "chevron.compact.right").font(.caption2).foregroundStyle(Color.tvSecondary.opacity(0.6))
                        }
                    }
                }
            }
        }
    }

    private func walkContent(_ leg: JourneyLeg, itemId: String) -> some View {
        var parts: [String] = []
        if let minutes = StepText.walkMinutes(leg, routes: routes) { parts.append("\(minutes) min") }
        if let meters = StepText.walkMeters(leg, routes: routes) { parts.append(WalkGuidance.distanceText(meters)) }
        return words(StepText.title(step, in: trip), secondary: parts.joined(separator: " · "), tertiary: leg.notes)
    }

    private func rideContent(_ leg: JourneyLeg) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text("Board").font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                LineBadge(leg: leg)
                if let direction = leg.direction {
                    Text("toward \(TransitousPlan.displayHeadsign(direction))").font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            if let from = leg.from?.name {
                Text("at \(from)" + (leg.departs.map { " · dep \($0.timeText)" } ?? "")).font(.tvCaption).foregroundStyle(Color.tvSecondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            if leg.isActive, let progress = RideTracking.progress(of: leg, fix: StepTracker.fix(tracker.location), now: context.now) {
                // Where the train is: stops to go and a bar in the line's colour.
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress.stopsToGo <= 1 ? "Get off at the next stop"
                         : "\(progress.stopsToGo) stops to go" + (progress.nextStop.map { " · next: \($0.name)" } ?? ""))
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.tvAccentText)
                    ProgressView(value: progress.fraction).tint(Color(hexString: leg.lineColor) ?? .tvAccent)
                    if progress.source == .timetable {
                        Text("Estimated from the timetable").font(.caption2).foregroundStyle(Color.tvSecondary)
                    }
                }
                .padding(.vertical, 2)
            } else {
                Text(rideMiddle(leg)).font(.caption).foregroundStyle(Color.tvSecondary.opacity(0.75))
                    .padding(.vertical, 2)
            }
            Text("Get off at " + (leg.to?.name ?? "your stop") + (leg.arrives.map { " · \($0.timeText)" } ?? ""))
                .font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
            if let notes = leg.notes { Text(notes).font(.caption).foregroundStyle(Color.tvSecondary.opacity(0.75)) }
        }
    }

    private func rideMiddle(_ leg: JourneyLeg) -> String {
        var parts: [String] = []
        if let stops = leg.stops { parts.append(stops == 1 ? "1 stop" : "\(stops) stops") }
        if let minutes = JourneyRules.minutes(of: leg) { parts.append(durationText(minutes: minutes)) }
        if leg.line == nil && leg.stops == nil { parts.append("Add the line and stops") }
        return parts.joined(separator: " · ")
    }

    // MARK: Small rows

    private var transferRow: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: StepGrid.childContent, height: 1)
            Label(StepText.title(step, in: trip), systemImage: "arrow.triangle.swap")
                .font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            Spacer(minLength: 0)
        }
        .frame(height: 32)
        .background(alignment: .topLeading) { RailCanvas(spec: row.spec) }
        .overlay(alignment: .topLeading) {
            Circle().fill(Color.tvPage).frame(width: 10, height: 10)
                .overlay(Circle().strokeBorder(Color.tvSecondary, lineWidth: 2))
                .offset(x: StepGrid.innerX - 5, y: row.spec.nodeY - 5)
        }
        .accessibilityElement(children: .combine)
    }

    private func freeRow(_ block: FreeBlock) -> some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: StepGrid.topContent, height: 1)
            Text("Free until \(block.end.time(inDay: context.day.zone))")
                .font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            Text(durationText(minutes: block.minutes)).font(.caption).foregroundStyle(Color.tvSecondary.opacity(0.65))
            Spacer(minLength: 0)
        }
        .frame(height: 36)
        .background(alignment: .topLeading) {
            RailCanvas(spec: RailSpec(mainX: StepGrid.mainX, innerX: StepGrid.innerX, nodeY: 18,
                                      mainAbove: row.spec.mainAbove == nil ? nil : .free, mainBelow: row.spec.mainBelow == nil ? nil : .free))
        }
        .accessibilityElement(children: .combine)
    }
}
