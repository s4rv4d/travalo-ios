import CoreLocation
import SwiftUI
import TripCore

// MARK: - The pill over the tab bar

/// The tab bar's bottom accessory: home, how long, and the first train (or the walk). Shown on
/// every tab while there is a stay to go back to; compact when the tab bar is minimised.
struct HomePill: View {
    @Environment(GoHomeModel.self) private var home
    @Environment(TripStore.self) private var store
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let onTap: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let words = HomePillText(home: home, trip: store.trip, now: home.now(store, at: timeline.date))
            Button(action: onTap) {
                if placement == .inline {
                    compact(words)
                } else {
                    expanded(words)
                }
            }
            .buttonStyle(.plain)
            // A solid dark-blue fill with a border: the accessory's glass would otherwise let the
            // day's steps scrolling behind show through the text.
            .background { HomePillSurface() }
            // Where the accessory is, so each tab can put a solid shape behind it (HomePillBacking).
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { home.pillFrame = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words.accessibility)
            .accessibilityHint("Shows the way back to your stay")
        }
    }

    private func expanded(_ words: HomePillText) -> some View {
        HStack(spacing: 10) {
            icon(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(words.title)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Color.tvText)
                    .lineLimit(1)
                if let detail = words.detail {
                    Text(detail)
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(Color.tvSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.tvAccentText)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func compact(_ words: HomePillText) -> some View {
        HStack(spacing: 6) {
            icon(size: 24)
            Text(words.compact)
                .font(.footnote.weight(.semibold)).monospacedDigit()
                .foregroundStyle(Color.tvText)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: home.isUnderWay(in: store.trip) ? "figure.walk" : "house.fill")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(Color.tvAccent, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The pill's fill: fully opaque (the page colour under the accent surface), with the card border.
struct HomePillSurface: View {
    var body: some View {
        ZStack {
            Capsule().fill(Color.tvPage)
            Capsule().fill(Color.tvAccentSurface)
            Capsule().strokeBorder(Color.tvBorder, lineWidth: 1)
        }
    }
}

/// The accessory's glass is drawn over its content and lets what scrolls behind it show through,
/// so each tab puts an opaque capsule of the page colour exactly where the pill sits: the pill
/// then reads cleanly over any content (maps, lists, the day's steps).
struct HomePillBacking: ViewModifier {
    @Environment(GoHomeModel.self) private var home

    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { geo in
                if home.target != nil, let frame = home.pillFrame, frame.width > 1, frame.height > 1 {
                    let origin = geo.frame(in: .global).origin
                    Capsule()
                        .fill(Color.tvPage)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The pill's words for the moment.
struct HomePillText {
    var title: String
    var detail: String?
    var compact: String
    var accessibility: String

    @MainActor
    init(home: GoHomeModel, trip: EffectiveTrip?, now: Date) {
        let label = home.target?.label ?? "Home"
        if let active = home.activeLeg(in: trip) {
            title = "Going home"
            detail = "Step \(active.index + 1) of \(active.journey.legs.count) · " + active.leg.title
            compact = "Going home"
            accessibility = "Going home. " + active.leg.title
            return
        }
        let zone = home.target?.checkIn.timeZone ?? TimeZone(identifier: "Asia/Tokyo")!
        if home.here != nil, let route = home.route, route.stamp.bookingId == home.target?.bookingId,
           let summary = route.summary(now: now) {
            if let minutes = summary.minutes {
                title = "\(label) · \(minutes) min"
                compact = "\(minutes) min"
            } else {
                title = label
                compact = label
            }
            detail = summary.detail(zone: zone) ?? route.legs.first(where: { $0.kind == .ride })?.from?.name
            accessibility = ([title] + [detail].compactMap { $0 }).joined(separator: ". ")
            return
        }
        title = label
        compact = label
        if home.here != nil, home.isPlanning {
            detail = "Finding the way back…"
        } else {
            detail = home.target?.name
        }
        accessibility = ([label] + [home.target?.name].compactMap { $0 }).joined(separator: ". ")
    }
}

/// Puts the pill over the tab bar (iOS 26.1 hides the accessory when disabled; on 26.0 the
/// accessory has no off switch, so it holds the pill only when there is one to show).
struct HomeAccessory<Pill: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let pill: () -> Pill

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) { pill() }
        } else {
            content.tabViewBottomAccessory { if isEnabled { pill() } }
        }
    }
}

// MARK: - The route home

/// "Go home": the route from where you are to tonight's stay, planned again as you move until
/// you start it; Start hands it to the step tracker like any journey of the day.
struct GoHomeSheet: View {
    @Environment(GoHomeModel.self) private var home
    @Environment(TripStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(StepTracker.self) private var tracker
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var showTaxiCard = false
    @State private var speaker = Speaker()
    @State private var startFailed = false
    @State private var detent: PresentationDetent = .large

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                let now = home.now(store, at: timeline.date)
                ScrollView {
                    if let target = home.target {
                        content(target, now: now)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                    } else {
                        Text("You're home.").tvSecondaryText().padding(.top, 40)
                    }
                }
            }
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle("Go home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackground(Color.tvPage)
        .fullScreenCover(isPresented: $showTaxiCard) {
            if let target = home.target {
                ShowToStaffView(japanese: target.addressJapanese ?? target.address, romaji: "",
                                english: taxiNote(target), speaker: speaker)
            }
        }
        .alert("Couldn't start the route", isPresented: $startFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Today is not a day of this trip. Apple Maps can take you home instead.")
        }
    }

    @ViewBuilder
    private func content(_ target: HomeTarget, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            header(target)
            if home.here == nil {
                noLocation(target)
            } else if let route = home.route, route.stamp.bookingId == target.bookingId {
                routeView(route, target: target, now: now)
            } else if home.isPlanning || !home.lastFailed {
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView().tint(Color.tvSecondary)
                    Text("Finding the way back from where you are…").tvSecondaryText()
                }
                .card()
                links(target, route: nil)
            } else {
                Text("No route could be found just now (no signal, or the planner had nothing). Apple Maps can take you home, or show the address to a taxi driver.")
                    .tvSecondaryText()
                    .card()
                links(target, route: nil)
            }
        }
        .padding(.top, 8)
    }

    private func header(_ target: HomeTarget) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "house.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.tvAccentText)
                .frame(width: 44, height: 44)
                .background(Color.tvAccentSurface, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.label).tvOverline()
                Text(target.name).font(.tvTitle).lineLimit(2)
                if let area = target.area { Text(area).tvSecondaryText() }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Route

    @ViewBuilder
    private func routeView(_ route: GoHomeModel.Route, target: HomeTarget, now: Date) -> some View {
        let summary = route.summary(now: now)
        let zone = target.checkIn.timeZone
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let minutes = summary?.minutes {
                    Text("\(minutes)").font(.system(size: 52, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("min").font(.title3.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                } else {
                    Text("Time not known").font(.title2.weight(.bold))
                }
            }
            if let leave = summary?.leave, let arrive = summary?.arrive {
                Text("Leave \(LocalTime(instant: leave, zone: zone).timeText) · home \(LocalTime(instant: arrive, zone: zone).timeText)")
                    .font(.headline).monospacedDigit()
            }
            if route.estimateMinutes != nil {
                Text("Apple Maps' estimate: the train times are not known.").tvSecondaryText()
            }
            updatedLine(route, now: now)
        }
        .accessibilityElement(children: .combine)

        chips(route.legs)
        legList(route.legs, target: target)

        Button {
            start()
        } label: {
            Label("Start", systemImage: "location.north.line.fill")
        }
        .buttonStyle(.tvPrimary)
        .accessibilityHint("Follows the route step by step, like a journey of your day")

        links(target, route: route)
        if route.usedTransit { TransitAttribution() }
    }

    /// "Updated just now · from your location", or "Updating…" while the old route stays.
    private func updatedLine(_ route: GoHomeModel.Route, now: Date) -> some View {
        HStack(spacing: 6) {
            if home.isPlanning {
                ProgressView().controlSize(.mini).tint(Color.tvSecondary)
                Text("Updating…")
            } else {
                Image(systemName: "location.fill").imageScale(.small).foregroundStyle(Color.tvAccentText)
                Text("Updated \(Self.ago(route.stamp.plannedAt, now: now)) · from your location")
            }
        }
        .font(.caption)
        .foregroundStyle(Color.tvSecondary)
        .animation(.easeInOut(duration: 0.2), value: home.isPlanning)
    }

    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "just now"
        case 1: return "1 min ago"
        default: return "\(minutes) min ago"
        }
    }

    /// Walk › Midosuji › walk.
    private func chips(_ legs: [JourneyLeg]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(legs.enumerated()), id: \.element.id) { index, leg in
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(Color.tvSecondary)
                    }
                    if leg.kind == .ride, leg.line != nil {
                        LineBadge(leg: leg)
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: leg.kind.symbol)
                            if let minutes = JourneyRules.minutes(of: leg) { Text("\(minutes)") }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.tvSecondary)
                        .padding(.vertical, 2).padding(.horizontal, 6)
                        .background(Color.tvRaised, in: Capsule())
                    }
                }
            }
        }
        .accessibilityLabel(routeSummary(legs))
    }

    private func legList(_ legs: [JourneyLeg], target: HomeTarget) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(legs.enumerated()), id: \.element.id) { index, leg in
                if index > 0 { Divider().overlay(Color.tvHairline).padding(.leading, 44) }
                HomeLegRow(leg: leg, isLast: index == legs.count - 1,
                           exit: exitHint(for: leg, index: index, legs: legs, target: target),
                           zone: target.checkIn.timeZone)
                    .padding(.vertical, 10)
            }
        }
        .card(padding: 12)
    }

    /// The exit to leave by, for the walk after the last ride, when the trip lists the stay's exits.
    private func exitHint(for leg: JourneyLeg, index: Int, legs: [JourneyLeg], target: HomeTarget) -> String? {
        guard leg.kind == .walk, index > 0, legs[index - 1].kind == .ride, let station = leg.from?.name ?? legs[index - 1].to?.name,
              let exit = HomeRoute.exit(atStation: station, line: legs[index - 1].line, exits: target.exits) else { return nil }
        let parts = exit.components(separatedBy: ",")
        let tail = parts.dropFirst().joined(separator: ",").trimmingCharacters(in: .whitespaces)
        return tail.isEmpty ? exit : tail.prefix(1).uppercased() + tail.dropFirst()
    }

    // MARK: Without a position

    @ViewBuilder
    private func noLocation(_ target: HomeTarget) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Where you are isn't known", systemImage: "location.slash").font(.headline)
            Text(location.isAuthorized
                 ? "Waiting for your position. Apple Maps can plan the way home meanwhile, or show the address to a taxi driver."
                 : "Allow location to see the way home from where you are. Apple Maps can take you home meanwhile, or show the address to a taxi driver.")
                .tvSecondaryText()
            if !location.isAuthorized {
                Button("Use my location") {
                    if location.authorization == .notDetermined {
                        Task { await location.requestPermissionIfNeeded() }
                    } else if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.tvSecondaryCompact)
            }
        }
        .card()
        Text(target.address).font(.callout).foregroundStyle(Color.tvSecondary).textSelection(.enabled)
        links(target, route: nil)
    }

    // MARK: Other ways

    private func links(_ target: HomeTarget, route: GoHomeModel.Route?) -> some View {
        HStack(spacing: 8) {
            if let route, !route.otherRoutes.isEmpty {
                Menu {
                    ForEach(Array(route.otherRoutes.enumerated()), id: \.offset) { index, legs in
                        Button(routeSummary(legs)) { home.useOtherRoute(at: index) }
                    }
                } label: {
                    linkLabel("Other routes", systemImage: "arrow.triangle.branch")
                }
            }
            Button { showTaxiCard = true } label: { linkLabel("Taxi address", systemImage: "car.fill") }
                .accessibilityHint("Shows the stay's address large, for a driver")
            if let coordinate = target.coordinate {
                Button {
                    Directions.openAppleMaps(from: nil, fromName: nil, to: coordinate.cl, toName: target.name, mode: .transit)
                } label: { linkLabel("Apple Maps", systemImage: "map.fill") }
                    .accessibilityHint("Opens public transport directions to the stay in Apple Maps")
            }
        }
    }

    private func linkLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage).font(.body.weight(.semibold))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(Color.tvAccentText)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(Color.tvRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
    }

    private func taxiNote(_ target: HomeTarget) -> String {
        if target.addressJapanese != nil { return target.name + "\n" + target.address }
        return target.name + "\n(No Japanese address in the booking: this is the address as booked.)"
    }

    // MARK: Start

    private func start() {
        guard let started = home.start(store: store, now: home.now(store)) else {
            startFailed = true
            return
        }
        Task {
            await tracker.prepareForTracking()
            tracker.sync(store: store)
        }
        home.isSheetOpen = false
        navigation.showOnMap(dayId: started.dayId, stepId: started.stepId)
    }
}

/// One step of the route home: a walk (to the station, or home with the exit to take) or a ride
/// (line colour, direction, departure, stops, where to get off).
struct HomeLegRow: View {
    let leg: JourneyLeg
    let isLast: Bool
    let exit: String?
    let zone: TimeZone

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            marker
            VStack(alignment: .leading, spacing: 4) {
                switch leg.kind {
                case .ride: ride
                default: walk
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var marker: some View {
        ZStack {
            if leg.kind == .ride {
                Circle().fill(Color(hexString: leg.lineColor) ?? Color.tvKindTransit)
                Image(systemName: "tram.fill").font(.caption.weight(.bold))
                    .foregroundStyle(Color(hexString: leg.lineTextColor) ?? Color.white)
            } else {
                Circle().strokeBorder(Color.tvBorder, lineWidth: 1.5).background(Circle().fill(Color.tvCard))
                Image(systemName: leg.kind.symbol).font(.caption.weight(.semibold)).foregroundStyle(Color.tvKindWalk)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var walk: some View {
        Text(walkTitle).font(.tvHeadline)
        let facts = [JourneyRules.minutes(of: leg).map { "\($0) min walk" }, exit].compactMap { $0 }
        if !facts.isEmpty { Text(facts.joined(separator: " · ")).tvSecondaryText() }
    }

    private var walkTitle: String {
        if isLast { return "Walk home" }
        if let name = leg.to?.name { return "Walk to " + name }
        return "Walk"
    }

    @ViewBuilder
    private var ride: some View {
        HStack(spacing: 8) {
            LineBadge(leg: leg)
            if leg.line == nil, let name = leg.operatorName { Text(name).font(.tvHeadline) }
            if let direction = leg.direction { Text("to " + direction).font(.subheadline).foregroundStyle(Color.tvText).lineLimit(1) }
        }
        if let departs = leg.departs {
            Text("\(departs.instant.formattedClock(zone)) from \(leg.from?.name ?? "the station")")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
        } else if let from = leg.from?.name {
            Text("From " + from).font(.subheadline.weight(.semibold))
        }
        let stops = leg.stops.map { $0 == 1 ? "1 stop" : "\($0) stops" }
        let off = leg.to.map { "get off at " + $0.name }
        let line = [stops, off].compactMap { $0 }.joined(separator: " · ")
        if !line.isEmpty { Text(line.prefix(1).uppercased() + line.dropFirst()).tvSecondaryText() }
    }
}

private extension Date {
    func formattedClock(_ zone: TimeZone) -> String { LocalTime(instant: self, zone: zone).timeText }
}
