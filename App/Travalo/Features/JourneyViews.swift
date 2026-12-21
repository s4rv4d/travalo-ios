import CoreLocation
import MapKit
import SwiftUI
import TripCore

// MARK: - Small pieces

extension JourneyLegKind {
    var symbol: String {
        switch self {
        case .walk: return "figure.walk"
        case .ride: return "tram.fill"
        case .other, .unknown: return "ellipsis.circle"
        }
    }

    var label: String {
        switch self {
        case .walk: return "Walk"
        case .ride: return "Ride"
        case .other, .unknown: return "Other"
        }
    }
}

extension JourneyLegSource {
    var label: String {
        switch self {
        case .router: return "From the transit planner"
        case .mapkit: return "Suggested from Apple Maps"
        case .owner, .unknown: return "Yours"
        }
    }
}

/// A line's name on its own colour, like the sign on the train.
struct LineBadge: View {
    let leg: JourneyLeg
    var large = false

    var body: some View {
        if let line = leg.line {
            Text(line)
                .font(large ? .system(.headline).weight(.bold) : .system(.caption).weight(.bold))
                .foregroundStyle(Color(hexString: leg.lineTextColor) ?? Color.white)
                .lineLimit(1)
                .padding(.vertical, large ? 5 : 2).padding(.horizontal, large ? 12 : 8)
                .background(Color(hexString: leg.lineColor) ?? Color.tvAccent, in: Capsule())
                .accessibilityLabel("Line " + line)
        }
    }
}

/// The attribution Transitous asks for: visible, linking to its list of sources.
struct TransitAttribution: View {
    static let sourcesURL = URL(string: "https://transitous.org/sources/")!

    var body: some View {
        Link(destination: Self.sourcesURL) {
            Label("Transit data: Transitous", systemImage: "link")
                .font(.caption)
                .foregroundStyle(Color.tvAccentText)
        }
        .accessibilityHint("Opens the list of data sources")
    }
}

/// A circle for a leg's status: an outline with the kind's symbol (upcoming), filled (active),
/// a green tick (done).
struct LegStatusIcon: View {
    let leg: JourneyLeg

    var body: some View {
        ZStack {
            switch leg.status {
            case .active:
                Circle().fill(Color.tvAccent)
                Image(systemName: leg.kind.symbol).font(.caption.weight(.bold)).foregroundStyle(.white)
            case .done:
                Circle().fill(Color.tvGreen.opacity(0.18))
                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.tvGreen)
            default:
                Circle().strokeBorder(Color.tvBorder, lineWidth: 1.5).background(Circle().fill(Color.tvCard))
                Image(systemName: leg.kind.symbol).font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityLabel(statusText(leg.status))
    }
}

func statusText(_ status: JourneyLegStatus) -> String {
    switch status {
    case .active: return "Active"
    case .done: return "Done"
    default: return "Up next"
    }
}

/// "1.2 km · 15 min", "Keisei Line · 6 stops · 40 min", or the notes of another step.
@MainActor
func legSummary(_ leg: JourneyLeg, routes: WalkingRoutes) -> String? {
    switch leg.kind {
    case .walk:
        if let route = routes.route(for: leg) {
            return "\(WalkGuidance.distanceText(route.meters)) · \(route.minutes) min walk"
        }
        guard let meters = leg.straightMeters else { return nil }
        let walking = meters * 1.25
        return "About \(WalkGuidance.distanceText(walking)) · \(JourneyRules.walkMinutes(meters: walking)) min walk"
    case .ride:
        var parts: [String] = []
        if let line = leg.line { parts.append(line) }
        if let departs = leg.departs, let arrives = leg.arrives { parts.append("\(departs.timeText) to \(arrives.timeText)") }
        if let stops = leg.stops { parts.append(stops == 1 ? "1 stop" : "\(stops) stops") }
        if let minutes = leg.minutes, leg.departs == nil || leg.arrives == nil { parts.append("\(minutes) min") }
        if parts.isEmpty { return "Add the line and stops" }
        return parts.joined(separator: " · ")
    case .other, .unknown:
        return leg.notes
    }
}

/// The summary of a ride minus its line name (the badge shows that).
func summaryWithoutLine(_ summary: String, leg: JourneyLeg) -> String {
    guard let line = leg.line, summary.hasPrefix(line) else { return summary }
    return String(summary.dropFirst(line.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
}

/// "2 rides · 85 min · leaves 12:50": one line for a route in the list of other routes.
func routeSummary(_ legs: [JourneyLeg]) -> String {
    let rides = legs.filter { $0.kind == .ride }
    var parts: [String] = []
    switch rides.count {
    case 0: parts.append("Walk only")
    case 1: parts.append("1 ride")
    default: parts.append("\(rides.count) rides, \(rides.count - 1) \(rides.count == 2 ? "change" : "changes")")
    }
    if let first = rides.first?.departs, let last = rides.last?.arrives {
        let minutes = Int(last.instant.timeIntervalSince(first.instant) / 60)
        if minutes > 0 { parts.append("rides \(durationText(minutes: minutes))") }
        parts.append("\(first.timeText) to \(last.timeText)")
    }
    return parts.joined(separator: " · ")
}

// MARK: - Journey card in the item's details

/// "Getting there": the legs with their status; tapping one shows it on the map, where its
/// details, edits and directions are. Journey-wide actions (re-plan, other routes) stay here.
struct JourneyCard: View {
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var coordinator
    @Environment(PlaceResolver.self) private var resolver
    @Environment(WalkingRoutes.self) private var routes
    @Environment(AppNavigation.self) private var navigation
    let itemId: String

    @State private var confirmReplan = false
    @State private var confirmTransit = false
    @State private var replanningTransit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Getting there").tvOverline()
                Spacer()
                if store.trip?.journeys[itemId] != nil { journeyMenu }
            }
            if let journey = store.trip?.journeys[itemId] {
                VStack(spacing: 0) {
                    ForEach(journey.legs) { leg in
                        legRow(leg)
                        if leg.id != journey.legs.last?.id { Divider().overlay(Color.tvHairline).padding(.leading, 40) }
                    }
                }
                if journey.legs.isEmpty {
                    Text("No steps yet. Add a walk, a ride or something else.").tvSecondaryText()
                    addMenu
                }
                if replanningTransit {
                    Label("Looking up train details…", systemImage: "tram.fill").tvSecondaryText()
                } else if coordinator.transitMissing.contains(itemId), !journey.legs.contains(where: { $0.source == .router }) {
                    Text("Couldn't get train details; you can add them").font(.caption).foregroundStyle(Color.tvWarning)
                }
                if !journey.otherRoutes.isEmpty, !journey.hasOwnerLegs { otherRoutes(journey) }
                if journey.legs.contains(where: { $0.source == .router }) { TransitAttribution() }
            } else if coordinator.failed.contains(itemId) {
                Text("Could not find stations for this journey. Check the connection and try again.").tvSecondaryText()
                Button("Try again") { Task { await coordinator.ensureJourney(for: itemId, store: store, resolver: resolver, force: true) } }
                    .buttonStyle(.tvSecondaryCompact)
            } else {
                Label("Planning the journey…", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .tvSecondaryText()
            }
        }
        .card()
        .task(id: itemId) {
            await coordinator.ensureJourney(for: itemId, store: store, resolver: resolver)
            // Keep walking routes on the phone for later, offline.
            for leg in store.trip?.journeys[itemId]?.legs ?? [] where leg.kind == .walk { await routes.refresh(leg) }
        }
        .confirmationDialog("Plan this journey again?", isPresented: $confirmReplan, titleVisibility: .visible) {
            Button("Plan again", role: .destructive) {
                Task { await coordinator.replan(itemId, store: store, resolver: resolver) }
            }
        } message: {
            Text("Your changes to the steps of this journey are replaced by a new suggestion.")
        }
        .confirmationDialog("Re-plan with transit data?", isPresented: $confirmTransit, titleVisibility: .visible) {
            Button("Re-plan") {
                replanningTransit = true
                Task {
                    await coordinator.replanWithTransit(itemId, store: store, resolver: resolver)
                    replanningTransit = false
                }
            }
        } message: {
            Text("The steps are replaced by train and walking steps from Transitous, with lines and times. Steps you changed yourself are never replaced.")
        }
    }

    /// The other itineraries a router found, to switch to.
    private func otherRoutes(_ journey: Journey) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(journey.otherRoutes.enumerated()), id: \.offset) { index, legs in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(routeSummary(legs)).font(.tvBody).foregroundStyle(Color.tvText)
                        HStack(spacing: 6) {
                            ForEach(legs.filter { $0.kind == .ride }) { LineBadge(leg: $0) }
                        }
                        Button("Use this route") { store.useOtherRoute(at: index, ofItem: itemId) }
                            .buttonStyle(.tvSecondaryCompact)
                    }
                    if index < journey.otherRoutes.count - 1 { Divider().overlay(Color.tvHairline) }
                }
            }
            .padding(.top, 6)
        } label: {
            Text("Other routes (\(journey.otherRoutes.count))").font(.system(.footnote).weight(.semibold))
                .foregroundStyle(Color.tvAccentText)
        }
        .tint(Color.tvAccentText)
    }

    private var journeyMenu: some View {
        Menu {
            Button("Set every step to not started", systemImage: "arrow.counterclockwise") { store.resetJourney(ofItem: itemId) }
            if coordinator.canUseTransit, store.trip?.journeys[itemId]?.hasOwnerLegs == false {
                Button("Re-plan with transit data", systemImage: "tram.fill") { confirmTransit = true }
            }
            Button("Plan again", systemImage: "wand.and.stars") { confirmReplan = true }
        } label: {
            Image(systemName: "ellipsis.circle").foregroundStyle(Color.tvAccentText)
        }
        .accessibilityLabel("Journey options")
    }

    private var addMenu: some View {
        Menu {
            Button("Walk", systemImage: "figure.walk") { store.addLeg(kind: .walk, at: nil, toItem: itemId) }
            Button("Ride", systemImage: "tram.fill") { store.addLeg(kind: .ride, at: nil, toItem: itemId) }
            Button("Something else", systemImage: "ellipsis.circle") {
                store.addLeg(kind: .other, text: "Taxi", at: nil, toItem: itemId)
            }
        } label: {
            Label("Add a step", systemImage: "plus").font(.system(.footnote).weight(.semibold))
        }
        .padding(.top, 4)
    }

    private func legRow(_ leg: JourneyLeg) -> some View {
        Button {
            navigation.showOnMap(dayId: store.trip?.day(containing: itemId)?.id, stepId: leg.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                LegStatusIcon(leg: leg)
                VStack(alignment: .leading, spacing: 3) {
                    Text(leg.title).font(.tvHeadline).foregroundStyle(leg.isDone ? Color.tvSecondary : Color.tvText)
                        .multilineTextAlignment(.leading)
                    if leg.kind == .ride, leg.line != nil {
                        HStack(spacing: 8) {
                            LineBadge(leg: leg)
                            if let direction = leg.direction { Text(TransitousPlan.displayHeadsign(direction)).tvSecondaryText().lineLimit(1) }
                        }
                    }
                    if let summary = legSummary(leg, routes: routes) {
                        Text(leg.kind == .ride && leg.line != nil ? summaryWithoutLine(summary, leg: leg) : summary).tvSecondaryText()
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "map").font(.footnote).foregroundStyle(Color.tvAccentText)
                    .padding(.top, 6)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this step on the map")
    }
}

// MARK: - Days: legs under their item

/// Where the Days timeline's line runs: the main line beside the items, and the inner line the
/// legs of a journey hang on.
enum DaysGrid {
    static let mainX: CGFloat = 74
    static let innerX: CGFloat = 102
    static let content: CGFloat = 124
}

/// "Getting there · 3 steps": where a journey branches off the day's line; folds its legs away.
struct JourneyToggleRow: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(TripStore.self) private var store
    let itemId: String
    let dayId: String
    let legs: [JourneyLeg]
    let expanded: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggle
            RouteCheckBadge(itemId: itemId, legId: nil, onEdit: editFlagged)
                .padding(.leading, DaysGrid.content).padding(.bottom, 6)
        }
        .background(alignment: .topLeading) {
            // Reaches a little above the row to meet the item card's line without a seam.
            RailCanvas(spec: RailSpec(mainX: DaysGrid.mainX, innerX: DaysGrid.innerX, nodeY: 32, mainAbove: .plain,
                                      mainBelow: .plain))
                .padding(.top, -8)
        }
    }

    /// Shows the first step with a finding on the map, where it can be changed.
    private func editFlagged() {
        let check = store.trip?.journeys[itemId]?.check
        let leg = legs.first { check?.activeWarnings(forLeg: $0.id).isEmpty == false } ?? legs.first
        if let leg { navigation.showOnMap(dayId: dayId, stepId: leg.id) }
    }

    private var toggle: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Color.clear.frame(width: DaysGrid.content - 26, height: 1)
                Text("Getting there").font(.caption.weight(.semibold)).textCase(.uppercase).tracking(0.5)
                    .foregroundStyle(Color.tvSecondary)
                Text(summary).font(.caption).foregroundStyle(Color.tvSecondary.opacity(0.8)).lineLimit(1)
                if !expanded {
                    ForEach(legs.filter { $0.kind == .ride }) { LineBadge(leg: $0) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Color.tvAccentText)
                    .rotationEffect(.degrees(expanded ? 0 : -90))
                    .frame(width: 44, height: 36)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Hide the steps of this journey" : "Show the steps of this journey")
        .accessibilityValue(summary)
    }

    private var summary: String {
        let done = legs.filter(\.isDone).count
        var text = legs.count == 1 ? "1 step" : "\(legs.count) steps"
        if done > 0 { text += " · \(done) done" }
        if legs.contains(where: \.isActive) { text += " · under way" }
        return text
    }
}

/// One leg under its item on the Days timeline, on the journey's inner line. The node starts or
/// stops the leg; the words show it on the map.
struct JourneyLegSubRow: View {
    @Environment(TripStore.self) private var store
    @Environment(WalkingRoutes.self) private var routes
    @Environment(AppNavigation.self) private var navigation
    let itemId: String
    let dayId: String
    let legs: [JourneyLeg]
    let index: Int

    private var leg: JourneyLeg { legs[index] }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: DaysGrid.content, height: 1)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    navigation.showOnMap(dayId: dayId, stepId: leg.id)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(title).font(.system(.subheadline).weight(.semibold))
                                .foregroundStyle(Color.tvText).multilineTextAlignment(.leading)
                            if leg.kind == .ride { LineBadge(leg: leg) }
                        }
                        if let summary = legSummary(leg, routes: routes) {
                            Text(leg.kind == .ride && leg.line != nil ? summaryWithoutLine(summary, leg: leg) : summary)
                                .font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows this step on the map")
                RouteCheckBadge(itemId: itemId, legId: leg.id,
                                onEdit: { navigation.showOnMap(dayId: dayId, stepId: leg.id) })
                    .padding(.bottom, 6)
            }
            Image(systemName: "map").font(.footnote).foregroundStyle(Color.tvAccentText)
                .frame(width: 36, height: 40).accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) {
            if index < legs.count - 1 {
                Rectangle().fill(Color.tvHairline).frame(height: 1).padding(.leading, DaysGrid.content)
            }
        }
        .background(alignment: .topLeading) { RailCanvas(spec: spec) }
        .overlay(alignment: .topLeading) {
            Button(action: toggle) {
                ChildNode(status: leg.status, style: style(leg)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: DaysGrid.innerX - 22, y: 22 - 22)
            .accessibilityLabel(statusText(leg.status))
            .accessibilityHint(leg.isActive ? "Stops this step" : "Starts this step")
        }
        .background {
            if leg.isActive {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.tvAccentSurface)
                    .padding(.leading, DaysGrid.innerX - 20).padding(.vertical, 2)
            }
        }
        .opacity(leg.isDone ? 0.55 : 1)
        .animation(.snappy, value: leg.status)
        .contextMenu {
            if !leg.isDone {
                Button("Mark done", systemImage: "checkmark") { store.markLegDone(leg.id, ofItem: itemId, activateNext: false) }
            }
        }
    }

    private var title: String {
        guard leg.kind == .ride else { return leg.title }
        return "Board" + (leg.from.map { " at \($0.name)" } ?? "")
    }

    private func style(_ leg: JourneyLeg) -> RailStyle {
        switch leg.kind {
        case .ride: return .ride(Color(hexString: leg.lineColor) ?? .tvAccent)
        case .walk: return .walk
        default: return .plain
        }
    }

    /// The trunk passes by; the inner line branches off above the first leg and joins again below the last.
    private var spec: RailSpec {
        let own = style(leg)
        var spec = RailSpec(mainX: DaysGrid.mainX, innerX: DaysGrid.innerX, nodeY: 22, mainAbove: .plain, isChild: true)
        let first = index == 0, last = index == legs.count - 1
        spec.innerAbove = first ? (own.isRide ? .walk : own) : tail(index - 1)
        spec.branchIn = first
        spec.innerBelow = last ? (own.isRide ? .walk : own) : tail(index)
        spec.rejoin = last
        if own.isRide { spec.ride = own; spec.alightFromBottom = 12 }
        return spec
    }

    private func tail(_ i: Int) -> RailStyle {
        let own = style(legs[i])
        guard own.isRide else { return own }
        let next = i + 1 < legs.count ? style(legs[i + 1]) : .walk
        return next.isRide ? .transfer : next
    }

    private func toggle() {
        withAnimation(.snappy) {
            if leg.isActive { store.deactivateLeg(leg.id, ofItem: itemId) }
            else if leg.isDone { _ = store.commit { edits, _ in try edits.reopenLeg(leg.id, ofItem: itemId) } }
            else { store.activateLeg(leg.id, ofItem: itemId) }
        }
    }
}

extension Color {
    /// `#RRGGBB` or `RRGGBB`; nil for anything else.
    init?(hexString: String?) {
        guard var text = hexString?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(hex: value)
    }
}

// MARK: - Choosing a station

struct StationChoice: Identifiable {
    var itemId: String
    var legId: String
    var end: Edits.LegEnd
    var current: JourneyStop?
    var anchor: JourneyCoordinate?
    /// The sheet's title, when it is not a leg's start or end ("Boarding station").
    var title: String?
    /// Search text to start with (the station's name as the ticket prints it).
    var initialQuery: String = ""
    /// Called with the chosen station instead of changing a leg (a booked ride's station on the
    /// Confirm screen or the booking).
    var onPick: (@MainActor (JourneyStop) -> Void)?
    var id: String { itemId + legId + (end == .from ? "from" : "to") }

    init(itemId: String, legId: String, end: Edits.LegEnd, current: JourneyStop?, anchor: JourneyCoordinate?) {
        self.itemId = itemId
        self.legId = legId
        self.end = end
        self.current = current
        self.anchor = anchor
    }

    /// Choosing one station of a booked ride.
    init(rideStation key: String, title: String, current: JourneyStop?, anchor: JourneyCoordinate?, query: String,
         onPick: @escaping @MainActor (JourneyStop) -> Void) {
        self.init(itemId: "ride", legId: key, end: key == "to" ? .to : .from, current: current, anchor: anchor)
        self.title = title
        self.initialQuery = query
        self.onPick = onPick
    }
}

/// Stations near the right end of the journey, nearest walk first, or any station by name.
struct StationChooserSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let choice: StationChoice

    @State private var nearby: [JourneyRules.StationCandidate] = []
    @State private var loadingNearby = true
    @State private var query = ""
    @State private var results: [JourneyStop] = []
    @State private var searching = false

    @FocusState private var searchFocused: Bool

    var body: some View {
        FormSheet(title: choice.title ?? (choice.end == .from ? "Start station" : "End station"), confirmTitle: "Search",
                  onConfirm: { Task { await search() } }) {
            if let current = choice.current {
                HStack(spacing: 8) {
                    Text("Now").tvOverline()
                    Label(current.name, systemImage: "checkmark.circle.fill")
                        .font(.tvBody).foregroundStyle(Color.tvAccentText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
                .accessibilityElement(children: .combine)
            }
            SettingsCard(icon: "magnifyingglass", title: "Search by name", tint: .tvKindTransit) {
                FormField(label: "Station", hint: "Pick the station you have to get to. Results are limited to Japan.") {
                    HStack(spacing: 8) {
                        TextField("", text: $query, prompt: tvPrompt("Station name, for example Chofu"))
                            .font(.tvBody)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($searchFocused)
                            .onSubmit { Task { await search() } }
                            .accessibilityLabel("Station name")
                        if searching { ProgressView().controlSize(.small) }
                    }
                    .tvField(focused: searchFocused)
                }
                if !results.isEmpty {
                    resultRows(results.map { ($0, distanceFromAnchor($0)) })
                }
            }
            SettingsCard(icon: "location.circle", title: "Nearby", tint: .tvKindTransit) {
                if loadingNearby {
                    HStack { ProgressView(); Text("Looking for stations…").tvSecondaryText() }
                } else if nearby.isEmpty {
                    Text("No stations found nearby. Search by name above.").tvSecondaryText()
                } else {
                    resultRows(nearby.map { candidate in
                        (candidate.stop, candidate.walkMeters.map {
                            "\(WalkGuidance.distanceText($0)) walk · \(JourneyRules.walkMinutes(meters: $0)) min"
                        } ?? distanceFromAnchor(candidate.stop))
                    })
                }
            }
        }
        .task {
            if !choice.initialQuery.isEmpty, query.isEmpty {
                query = choice.initialQuery
                Task { await search() }
            }
            if let anchor = choice.anchor {
                nearby = await StationFinder.nearby(anchor.cl)
            }
            loadingNearby = false
        }
    }

    private func resultRows(_ rows: [(stop: JourneyStop, detail: String?)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { SettingsDivider() }
                stationButton(row.stop, detail: row.detail)
            }
        }
    }

    private func stationButton(_ stop: JourneyStop, detail: String?) -> some View {
        Button {
            var picked = stop
            picked.isStation = true
            if let onPick = choice.onPick {
                onPick(picked)
            } else {
                store.setLegStop(picked, end: choice.end, ofLeg: choice.legId, ofItem: choice.itemId)
            }
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "tram.fill").font(.footnote).foregroundStyle(Color.tvKindTransit).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.name).font(.tvBody).foregroundStyle(Color.tvText)
                    if let detail { Text(detail).tvSecondaryText() }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            }
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func distanceFromAnchor(_ stop: JourneyStop) -> String? {
        guard let anchor = choice.anchor, let c = stop.coordinate else { return nil }
        return WalkGuidance.distanceText(anchor.distance(to: c)) + " away"
    }

    private func search() async {
        searching = true
        results = await StationFinder.search(name: query, near: choice.anchor?.cl)
        searching = false
    }
}

// MARK: - Ride and step details

/// The person's details for a leg: for a ride the line, direction, stops, minutes; for another
/// step its text; notes for every leg.
struct LegDetailsSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let route: LegRoute

    @State private var line = ""
    @State private var direction = ""
    @State private var stops = 0
    @State private var minutes = 0
    @State private var notes = ""
    @State private var text = ""
    @State private var loaded = false

    private var leg: JourneyLeg? {
        store.trip?.journeys[route.itemId]?.legs.first { $0.id == route.legId }
    }

    @FocusState private var focus: Field?
    private enum Field { case line, direction, text, notes }

    var body: some View {
        FormSheet(title: leg?.kind == .ride ? "Ride details" : "Step", onConfirm: save) {
            if let leg {
                FormContextHeader(
                    symbol: leg.kind.symbol, tint: leg.kind == .ride ? .tvKindTransit : (leg.kind == .walk ? .tvKindWalk : .tvKindPlan),
                    title: leg.kind == .ride ? "\(leg.from?.name ?? "?") → \(leg.to?.name ?? "?")" : leg.title,
                    subtitle: leg.kind.label)
                switch leg.kind {
                case .ride:
                    SettingsCard(icon: "tram.fill", title: "The ride", tint: .tvKindTransit) {
                        FormField(label: "Line") {
                            TextField("", text: $line, prompt: tvPrompt("For example Keisei Line"))
                                .font(.tvBody).focused($focus, equals: .line).submitLabel(.next)
                                .onSubmit { focus = .direction }
                                .tvField(focused: focus == .line).accessibilityLabel("Line")
                        }
                        FormField(label: "Direction", hint: "The last stop shown on the train, as on the platform sign.") {
                            TextField("", text: $direction, prompt: tvPrompt("For example for Ueno"))
                                .font(.tvBody).focused($focus, equals: .direction).submitLabel(.next)
                                .onSubmit { focus = .notes }
                                .tvField(focused: focus == .direction).accessibilityLabel("Direction")
                        }
                        SettingsDivider()
                        FormStepper(title: "Stops", value: $stops, range: 0...80) { $0 == 0 ? "Not set" : ($0 == 1 ? "1 stop" : "\($0) stops") }
                        SettingsDivider()
                        FormStepper(title: "Minutes", value: $minutes, range: 0...600, presets: [5, 10, 15, 30]) {
                            $0 == 0 ? "Not set" : durationText(minutes: $0)
                        }
                        FormNote(symbol: "info.circle",
                                 text: "From \(leg.from?.name ?? "?") to \(leg.to?.name ?? "?"). Change the stations from the step's menu.")
                    }
                case .walk:
                    EmptyView()
                default:
                    SettingsCard(icon: "ellipsis.circle", title: "What", tint: .tvKindPlan) {
                        TextField("", text: $text, prompt: tvPrompt("For example Taxi, or Immigration and baggage"))
                            .font(.tvBody).focused($focus, equals: .text).submitLabel(.next)
                            .onSubmit { focus = .notes }
                            .tvField(focused: focus == .text).accessibilityLabel("What")
                    }
                }
                SettingsCard(icon: "note.text", title: "Notes", tint: .tvKindPlan) {
                    TextField("", text: $notes, prompt: tvPrompt("Platform, car, exit…"), axis: .vertical)
                        .font(.tvBody).lineLimit(2...6).focused($focus, equals: .notes)
                        .tvField(focused: focus == .notes).accessibilityLabel("Notes")
                }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard !loaded, let leg else { return }
        loaded = true
        line = leg.line ?? ""
        direction = leg.direction ?? ""
        stops = leg.stops ?? 0
        minutes = leg.minutes ?? 0
        notes = leg.notes ?? ""
        text = leg.text ?? ""
    }

    private func save() {
        guard let leg else { return }
        var details = JourneyLegDetails(leg: leg)
        details.notes = notes
        switch leg.kind {
        case .ride:
            details.line = line
            details.direction = direction
            details.stops = stops == 0 ? nil : stops
            details.minutes = minutes == 0 ? nil : minutes
        case .walk:
            break
        default:
            details.text = text
        }
        if store.setLegDetails(details, ofLeg: leg.id, ofItem: route.itemId) { dismiss() }
    }
}
