import CoreLocation
import SwiftUI
import TripCore

/// What the banner over the map says for the active step.
struct GuidanceContent {
    var symbol: String
    /// The big line ("In 120 m, turn right", "Get off at Shibuya").
    var headline: String
    /// The line under it ("Step 2 of 3 · 450 m · 6 min left").
    var detail: String?
    /// A line badge for a ride.
    var leg: JourneyLeg?
    /// How far along a ride (0 to 1), drawn as a bar in the line's colour.
    var progress: Double?
}

@MainActor
enum Guidance {
    /// The banner for the active step at `location` (a walk's live position).
    static func content(
        for step: DayStep, context: DayContext, routes: WalkingRoutes, location: CLLocation?
    ) -> GuidanceContent {
        let trip = context.trip
        switch step.kind {
        case .leg(let leg, let itemId, let index):
            let count = trip.journeys[itemId]?.legs.count ?? 1
            let position = "Step \(index + 1) of \(count)"
            switch leg.kind {
            case .walk: return walk(leg, position: position, routes: routes, location: location)
            case .ride: return ride(leg, position: position, now: context.now, location: location)
            default:
                return GuidanceContent(symbol: leg.kind.symbol, headline: leg.title,
                                       detail: [position, leg.notes].compactMap { $0 }.joined(separator: " · "))
            }
        case .landing:
            var detail: [String] = []
            if let bookingId = step.entry?.landingBookingId, case .flight(let flight)? = trip.bookings[bookingId]?.details {
                detail.append(flight.number)
                if let terminal = flight.to.terminal, !terminal.isEmpty {
                    detail.append(terminal.lowercased().hasPrefix("terminal") ? terminal : "Terminal \(terminal)")
                }
                let estimate = flight.estimatedArrive ?? flight.scheduledArrive
                detail.append("lands \(estimate.timeText)")
            }
            if let next = DaySteps.nextStartable(after: step.id, in: context.steps, trip: trip) {
                detail.append("then " + StepText.title(next, in: trip).lowercasedFirst)
            }
            return GuidanceContent(symbol: "airplane.arrival", headline: StepText.title(step, in: trip),
                                   detail: detail.joined(separator: " · "))
        default:
            var detail: String?
            if let entry = step.entry, !entry.isUntimed {
                detail = entry.start.time(inDay: context.day.zone)
                    + (entry.end.instant > entry.start.instant ? " to " + entry.end.time(inDay: context.day.zone) : "")
            }
            return GuidanceContent(symbol: StepText.symbol(step, in: trip), headline: StepText.title(step, in: trip),
                                   detail: detail)
        }
    }

    /// The walking route to guide along: Apple's, else the transit planner's geometry for the walk
    /// (no turn instructions, but distance left and "continue to"), else nil.
    static func walkRoute(_ leg: JourneyLeg, routes: WalkingRoutes) -> StoredWalkRoute? {
        if let route = routes.shownRoute(for: leg) { return route }
        let points = leg.routeCoordinates
        guard points.count >= 2 else { return nil }
        let meters = WalkGuidance.length(of: points)
        let minutes = Double(leg.minutes ?? JourneyRules.walkMinutes(meters: meters))
        return StoredWalkRoute(points: points, steps: [WalkStep(instructions: "", distanceMeters: meters)], meters: meters,
                               seconds: minutes * 60, computedAt: .distantPast)
    }

    private static func walk(_ leg: JourneyLeg, position: String, routes: WalkingRoutes, location: CLLocation?) -> GuidanceContent {
        guard let route = walkRoute(leg, routes: routes) else {
            return GuidanceContent(symbol: "figure.walk", headline: leg.title,
                                   detail: position + " · working out the walking route…")
        }
        if let location {
            let progress = WalkGuidance.progress(at: JourneyCoordinate(location.coordinate), route: route.points, steps: route.steps)
            if WalkGuidance.isFarAway(progress), let start = leg.from, let c = start.coordinate {
                let away = JourneyCoordinate(location.coordinate).distance(to: c)
                return GuidanceContent(symbol: "figure.walk", headline: leg.title,
                                       detail: "Starts at \(start.name), \(WalkGuidance.distanceText(away)) from you")
            }
            if var line = WalkGuidance.bannerText(progress, steps: route.steps) {
                if line == "Continue to the destination", let to = leg.to?.name { line = "Continue to \(to)" }
                let instruction = progress.upcomingStepIndex.map { route.steps[$0].instructions } ?? line
                let left = progress.metersRemaining
                return GuidanceContent(
                    symbol: line == "You have arrived" ? "mappin.circle.fill"
                        : (progress.upcomingStepIndex == nil ? "arrow.up" : turnSymbol(instruction)), headline: line,
                    detail: "\(position) · \(WalkGuidance.distanceText(left)) · \(minutesLeft(route, metersLeft: left)) min to \(leg.to?.name ?? "the end")")
            }
        }
        let first = route.steps.first { !$0.instructions.trimmingCharacters(in: .whitespaces).isEmpty }
        return GuidanceContent(symbol: first.map { turnSymbol($0.instructions) } ?? "figure.walk", headline: first?.instructions ?? leg.title,
                               detail: "\(position) · \(WalkGuidance.distanceText(route.meters)) · \(route.minutes) min")
    }

    private static func ride(_ leg: JourneyLeg, position: String, now: Date, location: CLLocation?) -> GuidanceContent {
        var detail: [String] = [position]
        if let progress = RideTracking.progress(of: leg, fix: StepTracker.fix(location), now: now) {
            switch progress.stopsToGo {
            case 0: detail.append("you're there")
            case 1: detail.append("get off at the next stop")
            default:
                detail.append("\(progress.stopsToGo) stops to go" + (progress.nextStop.map { " · next: \($0.name)" } ?? ""))
            }
            if progress.source == .timetable { detail.append("estimated from the timetable") }
        } else if let stops = leg.stopsBeforeYours(at: now) {
            detail.append(stops == 0 ? "yours is the next stop" : (stops == 1 ? "1 stop before yours" : "\(stops) stops before yours"))
        }
        if let arrives = leg.arrives { detail.append("arrives \(arrives.timeText)") }
        if let direction = leg.direction, leg.departs.map({ $0.instant > now }) ?? true {
            detail.append("toward \(TransitousPlan.displayHeadsign(direction))")
        }
        return GuidanceContent(symbol: "tram.fill", headline: "Get off at " + (leg.to?.name ?? "your stop"),
                               detail: detail.joined(separator: " · "), leg: leg,
                               progress: RideTracking.progress(of: leg, fix: StepTracker.fix(location), now: now)?.fraction)
    }

    /// Compass bearing (degrees) to look along the route from `here`: towards a point about
    /// 40 m further on.
    static func heading(along route: StoredWalkRoute, from here: CLLocationCoordinate2D) -> Double? {
        let progress = WalkGuidance.progress(at: JourneyCoordinate(here), route: route.points, steps: route.steps)
        var walked = 0.0
        var ahead: JourneyCoordinate?
        for (a, b) in zip(route.points, route.points.dropFirst()) {
            walked += a.distance(to: b)
            if walked > progress.metersAlong + 40 { ahead = b; break }
        }
        guard let target = ahead ?? route.points.last else { return nil }
        let p1 = here.latitude * .pi / 180, p2 = target.lat * .pi / 180
        let dl = (target.lon - here.longitude) * .pi / 180
        let y = sin(dl) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    static func minutesLeft(_ route: StoredWalkRoute, metersLeft: Double) -> Int {
        guard route.meters > 0 else { return route.minutes }
        return max(1, Int((route.seconds * metersLeft / route.meters / 60).rounded()))
    }

    static func turnSymbol(_ instruction: String) -> String {
        let text = instruction.lowercased()
        if text.contains("arrive") || text.contains("destination") { return "mappin.circle.fill" }
        if text.contains("slight right") || text.contains("bear right") { return "arrow.up.right" }
        if text.contains("slight left") || text.contains("bear left") { return "arrow.up.left" }
        if text.contains("right") { return "arrow.turn.up.right" }
        if text.contains("left") { return "arrow.turn.up.left" }
        if text.contains("u-turn") { return "arrow.uturn.down" }
        return "arrow.up"
    }
}

/// The banner at the top of the map while a step is active, with a compact Done button.
struct GuidanceBanner: View {
    let content: GuidanceContent
    let onDone: () -> Void
    let onTap: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onTap) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: content.symbol).font(.system(size: 26, weight: .bold))
                        .frame(width: 48, height: 48)
                        .background(Color.tvAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 4) {
                        if let leg = content.leg, leg.line != nil { LineBadge(leg: leg) }
                        Text(content.headline).font(.system(.title3).weight(.bold)).foregroundStyle(Color.tvText)
                            .multilineTextAlignment(.leading).lineLimit(3).minimumScaleFactor(0.75)
                        if let detail = content.detail {
                            Text(detail).font(.tvCaption).foregroundStyle(Color.tvSecondary)
                                .multilineTextAlignment(.leading).lineLimit(3)
                        }
                        if let progress = content.progress {
                            ProgressView(value: progress)
                                .tint(Color(hexString: content.leg?.lineColor) ?? .tvAccent)
                                .accessibilityLabel("Progress along the ride")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityHint("Shows the details of this step")
            Button(action: onDone) {
                Label("Done", systemImage: "checkmark").labelStyle(.titleAndIcon)
                    .font(.system(.caption).weight(.bold))
                    .foregroundStyle(Color.tvGreen)
                    .padding(.vertical, 8).padding(.horizontal, 10)
                    .background(Color.tvGreen.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Done with this step")
        }
        .padding(12)
        .background(Color.tvPage.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }
}

/// After "Done": the next step, offered to start.
struct NextStepOffer: View {
    let title: String
    let onStart: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Color.tvGreen).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Step done. Next:").tvOverline()
                Text(title).font(.tvHeadline).foregroundStyle(Color.tvText).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Start", action: onStart)
                .font(.system(.subheadline).weight(.bold)).foregroundStyle(.white)
                .padding(.vertical, 8).padding(.horizontal, 14)
                .background(Color.tvAccent, in: Capsule())
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 30, height: 30)
                    .background(Color.tvRaised, in: Circle())
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Not now")
        }
        .padding(12)
        .background(Color.tvPage.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

/// Before the system asks for "Always": why Travalo wants it.
struct AlwaysLocationExplainer: View {
    @Environment(StepTracker.self) private var tracker

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "location.circle.fill").font(.system(size: 52)).foregroundStyle(Color.tvAccentText)
                .accessibilityHidden(true)
            Text("Follow your trip with the screen off").font(.tvTitle).multilineTextAlignment(.center)
            Text("So Travalo can follow your trip and tell you when to get off, even with the screen off. Choose \"Change to Always Allow\" on the next screen. Location is used only while a step is active and stays on this phone.")
                .tvSecondaryText().multilineTextAlignment(.center)
            Button("Continue") { tracker.requestAlways() }.buttonStyle(.tvPrimary).padding(.top, 8)
            Button("Not now") { tracker.declineAlways() }.buttonStyle(.tvSecondary)
        }
        .padding(28)
        .presentationDetents([.medium])
        .presentationBackground(Color.tvPage)
        .interactiveDismissDisabled()
    }
}
