import CoreLocation
import MapKit
import SwiftUI
import TripCore

// A step's details in the map sheet. Top to bottom: the title block (kind-coloured icon, title,
// day and status), the times card (large, scannable times with their places), the actions (Start
// or Stop, AR on a walk, Apple Maps), then cards in the Settings style: the journey's route, the
// stops or directions of a leg, the place, the stay's check-in and check-out, the booking, notes,
// and for a leg the edits.

/// The top of the sheet while a step's details are open: back, the step's icon, title, day and status.
struct StepDetailHeader: View {
    let step: DayStep
    let context: DayContext
    /// "Back to the steps", or "Back to the journey" for a leg opened from its journey.
    var backLabel = "Back to the steps"
    let onClose: () -> Void

    private var trip: EffectiveTrip { context.trip }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "chevron.left").font(.system(.subheadline).weight(.bold))
                    .foregroundStyle(Color.tvAccentText)
                    .frame(width: 34, height: 34).background(Color.tvRaised, in: Circle())
                    .overlay { Circle().strokeBorder(Color.tvBorder, lineWidth: 1) }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(backLabel)
            HStack(alignment: .center, spacing: 12) {
                KindBadge(symbol: StepText.symbol(step, in: trip), tint: StepText.tint(step, in: trip), size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(StepText.title(step, in: trip))
                        .font(.system(.title3).weight(.bold)).foregroundStyle(Color.tvText)
                        .lineLimit(3).minimumScaleFactor(0.8)
                        .strikethrough(step.entry?.isCancelled == true)
                    HStack(spacing: 6) {
                        Text(subtitle).font(.tvCaption).foregroundStyle(Color.tvSecondary).lineLimit(1)
                        StepStatusChip(status: step.status(in: trip), cancelled: step.entry?.isCancelled == true)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
        .padding(.leading, 6).padding(.trailing, 16)
        .padding(.bottom, 10)
    }

    private var subtitle: String {
        var parts = [context.day.date.displayText]
        if case .leg(_, let itemId, let index) = step.kind, let count = trip.journeys[itemId]?.legs.count {
            parts.append("Step \(index + 1) of \(count)")
        }
        return parts.joined(separator: " · ")
    }
}

/// "Up next", "Under way", "Done" or "Cancelled", as a quiet chip.
struct StepStatusChip: View {
    let status: JourneyLegStatus
    var cancelled = false

    var body: some View {
        if cancelled {
            Pill(text: "Cancelled", color: .tvWarning)
        } else {
            switch status {
            case .active: Pill(text: "Under way", color: .tvAccentText, icon: "location.fill")
            case .done: Pill(text: "Done", color: .tvGreen, icon: "checkmark")
            default: Pill(text: statusText(status), color: .tvSecondary)
            }
        }
    }
}

extension StepText {
    /// The quiet category tint of a step's icon.
    static func tint(_ step: DayStep, in trip: EffectiveTrip) -> Color {
        switch step.kind {
        case .landing: return .tvKindFlight
        case .item, .arrival:
            guard let entry = step.entry else { return .tvKindPlan }
            if entry.stayRole != nil || trip.stayRole(of: entry.item) != nil { return .tvKindStay }
            if entry.isTimeNotSet { return .tvAmber }
            return entry.item.kind.tint
        case .leg(let leg, _, _):
            switch leg.kind {
            case .ride: return .tvKindTransit
            case .walk: return .tvKindWalk
            default: return .tvKindPlan
            }
        case .transfer: return .tvKindTransit
        case .free: return .tvKindPlan
        }
    }
}

/// Everything about one step, with Start or Stop, AR and Open in Apple Maps; for a leg, the
/// edits (stations, details, add, move, delete) too.
struct StepDetailBody: View {
    @Environment(TripStore.self) private var store
    @Environment(WalkingRoutes.self) private var routes
    @Environment(PlaceResolver.self) private var resolver
    @Environment(LocationService.self) private var location
    let step: DayStep
    let context: DayContext
    let onStart: (DayStep) -> Void
    let onClose: () -> Void
    /// Opens another step of the day (a leg from its journey's route).
    var onOpenStep: (DayStep) -> Void = { _ in }

    @State private var editing: LegRoute?
    @State private var stationChoice: StationChoice?
    @State private var confirmDelete = false
    @State private var transitMinutes: Int?
    @State private var transitLookupDone = false

    private var trip: EffectiveTrip { context.trip }
    private var status: JourneyLegStatus { step.status(in: trip) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                times
                actions
                sections
                checkFindings
                if case .leg(let leg, let itemId, let index) = step.kind {
                    manage(leg, itemId: itemId, index: index)
                }
                moreLink
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        // Each step opens at its top (a leg opened from a scrolled journey, say).
        .id(step.id)
        .task(id: step.id) { await prepare() }
        .sheet(item: $editing) { LegDetailsSheet(route: $0) }
        .sheet(item: $stationChoice) { StationChooserSheet(choice: $0) }
        .confirmationDialog("Delete this step?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete step", role: .destructive) {
                if case .leg(let leg, let itemId, _) = step.kind, store.deleteLeg(leg.id, ofItem: itemId) { onClose() }
            }
        } message: {
            Text("The journey keeps its other steps. Plan it again from its details to get the suggestion back.")
        }
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 10) {
            if step.isStartable {
                Button {
                    withAnimation(.snappy) { if status == .active { _ = store.stop(step) } else { onStart(step) } }
                } label: {
                    Label(status == .active ? "Stop" : (status == .done ? "Start again" : "Start"),
                          systemImage: status == .active ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.tvPrimary)
            }
            let showsAR = ARWalkAvailability.isWalk(step)
            if showsAR || appleMaps != nil {
                HStack(spacing: 10) {
                    // AR only where it can help: a walking step. Flights, rides, stays and plans show no AR button.
                    if showsAR {
                        ARWalkButton(step: step, context: context)
                    }
                    if let open = appleMaps {
                        Button(action: open) {
                            Label(showsAR ? "Apple Maps" : "Open in Apple Maps", systemImage: "map")
                                .lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .buttonStyle(.tvSecondary)
                        .accessibilityLabel("Open in Apple Maps")
                    }
                }
            }
        }
    }

    /// Apple Maps from the step's start to its end: by public transport for a ride, on foot for
    /// a walk; to the place (from where you are) for an item.
    private var appleMaps: (() -> Void)? {
        switch step.kind {
        case .leg(let leg, _, _):
            guard let to = leg.to?.clCoordinate else { return nil }
            let mode: Directions.Mode = leg.kind == .walk ? .walking : .transit
            return { Directions.openAppleMaps(from: leg.from?.clCoordinate, fromName: leg.from?.name, to: to,
                                              toName: leg.to?.name ?? "", mode: mode) }
        case .item, .arrival:
            guard let entry = step.entry, let target = DirectionsTarget(item: entry.item, in: trip) else { return nil }
            return {
                Task {
                    await location.requestPermissionIfNeeded()
                    Directions.openAppleMaps(to: target.coordinate, name: target.name)
                }
            }
        case .landing:
            guard let c = StepGeometry.landingCoordinate(step, trip: trip, resolver: resolver) else { return nil }
            return { Directions.openAppleMaps(to: c, name: StepText.title(step, in: trip)) }
        default:
            return nil
        }
    }

    // MARK: Times

    /// The card with the step's key times, large.
    @ViewBuilder
    private var times: some View {
        switch step.kind {
        case .leg(let leg, _, _):
            switch leg.kind {
            case .ride: rideTimes(leg)
            case .walk: walkTimes(leg)
            default: otherLegTimes(leg)
            }
        case .landing:
            if let flight = landingFlight { flightTimes(flight, landing: true) }
        case .item, .arrival:
            itemTimes
        default:
            EmptyView()
        }
    }

    private var landingFlight: FlightDetails? {
        guard let bookingId = step.entry?.landingBookingId, case .flight(let flight)? = trip.bookings[bookingId]?.details else { return nil }
        return flight
    }

    private var entryFlight: FlightDetails? {
        guard let entry = step.entry, entry.item.kind == .flight,
              case .flight(let flight)? = trip.booking(for: entry.item)?.details else { return nil }
        return flight
    }

    private var stay: StayDetails? {
        guard let entry = step.entry, case .stay(let stay)? = trip.booking(for: entry.item)?.details else { return nil }
        return stay
    }

    /// A booked ride (train, bus) the step stands for.
    private var ride: TransportDetails? {
        guard let entry = step.entry, case .transport(let ride)? = trip.booking(for: entry.item)?.details,
              ride.mode != .walk else { return nil }
        return ride
    }

    /// A booked ride with no journey to it shown: departure and arrival with their stations, and
    /// when to be at the station (the leave-by keeps the boarding buffer).
    private func rideItemTimes(_ entry: ScheduledItem, ride: TransportDetails) -> some View {
        let depart = ride.depart ?? entry.start
        let arrive = ride.arrive ?? (entry.end.instant > entry.start.instant ? entry.end : nil)
        let minutes = arrive.map { Int($0.instant.timeIntervalSince(depart.instant) / 60) } ?? 0
        func station(_ id: String?) -> String? { id.flatMap { trip.places[$0]?.name }.map(DisplayText.titled) }
        let buffer = JourneyRules.rideBufferMinutes(ride, title: entry.item.title)
        return VStack(alignment: .leading, spacing: 10) {
            TimePair(
                start: TimePoint(caption: "Departs", time: depart, place: station(ride.fromPlaceId),
                                 detail: ride.platform?.nonEmpty.map { "Platform \($0)" }),
                end: arrive.map { TimePoint(caption: "Arrives", time: $0, dayOffset: depart.day.days(until: $0.day),
                                            place: station(ride.toPlaceId)) },
                symbol: ride.mode.symbol, middle: minutes > 0 ? durationText(minutes: minutes) : nil)
            if let leaveBy = entry.leaveBy, let leave = LocalTime(instant: leaveBy, zone: context.day.zone) {
                Label {
                    Text("Leave by \(leave.timeText) · at the station \(buffer) min early")
                        .font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                } icon: {
                    Image(systemName: "figure.walk.departure").foregroundStyle(Color.tvKindTransit)
                }
                .padding(.vertical, 6).padding(.horizontal, 10)
                .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .card(padding: 16)
    }

    private var journeyTiming: JourneyTiming? {
        guard let entry = step.entry, let journey = trip.journeys[entry.item.id] else { return nil }
        return JourneyRules.timing(of: journey, for: entry, in: trip, now: context.isToday ? context.now : nil) {
            $0.kind == .walk ? StepText.walkMinutes($0, routes: routes) : nil
        }
    }

    /// The amber line under a journey to a fixed time: it arrives after the start, or arriving in
    /// time means leaving before the item before it ends. Nil when the times work.
    private func latenessText(_ entry: ScheduledItem) -> String? {
        guard let timing = journeyTiming else { return nil }
        switch JourneyRules.lateness(of: timing, for: entry,
                                     earliestDeparture: JourneyRules.earliestDeparture(for: entry, in: context.plan)) {
        case .arrivesAfterStart?:
            return "you arrive after it starts"
        case .leavesBeforePreviousEnds(_, let previousId)?:
            if context.plan.entries.first(where: { $0.item.id == previousId })?.isLanding == true {
                return "you'd leave before you are through the airport"
            }
            let title = trip.items[previousId]?.title
            return "you'd leave before \(title.map { "“\($0)”" } ?? "the step before") ends"
        case nil:
            return nil
        }
    }

    /// A flight: departure and arrival, each with its airport, the time in between, and the
    /// flight's facts (number, terminal, seat…).
    private func flightTimes(_ flight: FlightDetails, landing: Bool) -> some View {
        let depart = flight.estimatedDepart ?? flight.scheduledDepart
        let arrive = flight.estimatedArrive ?? flight.scheduledArrive
        let minutes = Int(arrive.instant.timeIntervalSince(depart.instant) / 60)
        let days = depart.day.days(until: arrive.day)
        var facts: [(String, String)] = [("Flight", flight.number)]
        let terminal = landing ? flight.to.terminalNumber : flight.from.terminalNumber
        if let terminal { facts.append((landing ? "Arrival terminal" : "Terminal", terminal)) }
        if !landing {
            if let seat = flight.seat?.nonEmpty { facts.append(("Seat", seat)) }
            if let cabin = flight.cabin?.nonEmpty { facts.append(("Cabin", cabin)) }
            if let baggage = flight.baggage?.nonEmpty { facts.append(("Baggage", baggage)) }
        }
        return VStack(alignment: .leading, spacing: 14) {
            TimePair(
                start: TimePoint(caption: landing ? "Departed" : "Departs", time: depart,
                                 place: flight.from.label, detail: flight.from.iata.isEmpty ? nil : flight.from.city.nonEmpty.map(DisplayText.titled),
                                 was: flight.estimatedDepart.flatMap { $0 == flight.scheduledDepart ? nil : flight.scheduledDepart }),
                end: TimePoint(caption: landing ? "Lands" : "Arrives", time: arrive, dayOffset: days,
                               place: flight.to.label, detail: flight.to.iata.isEmpty ? nil : flight.to.city.nonEmpty.map(DisplayText.titled),
                               was: flight.estimatedArrive.flatMap { $0 == flight.scheduledArrive ? nil : flight.scheduledArrive }),
                symbol: "airplane", middle: minutes > 0 ? durationText(minutes: minutes) : nil,
                emphasis: landing ? .end : .both)
            FactGrid(facts: facts)
            if landing, let next = DaySteps.nextStartable(after: step.id, in: context.steps, trip: trip) {
                SettingsDivider()
                Label("Then: " + StepText.title(next, in: trip), systemImage: "arrow.turn.down.right")
                    .font(.tvCaption).foregroundStyle(Color.tvSecondary)
            }
        }
        .card(padding: 16)
    }

    @ViewBuilder
    private var itemTimes: some View {
        if let entry = step.entry {
            if let flight = entryFlight, !entry.isUntimed {
                flightTimes(flight, landing: false)
            } else if entry.isTimeNotSet {
                timeNotSetCard(entry)
            } else if case .arrival = step.kind, let journey = trip.journeys[entry.item.id] {
                journeyTimes(entry, journey: journey)
            } else if entry.stayRole != nil, let stay {
                stayTimes(stay, role: entry.stayRole)
            } else if !entry.isUntimed, let ride {
                rideItemTimes(entry, ride: ride)
            } else if !entry.isUntimed {
                plainTimes(entry)
            }
        }
    }

    /// A booked or planned item: start and end with the length between them.
    private func plainTimes(_ entry: ScheduledItem) -> some View {
        let hasEnd = entry.end.instant > entry.start.instant
        let minutes = Int(entry.end.instant.timeIntervalSince(entry.start.instant) / 60)
        let fixed = entry.isFixed
        return VStack(alignment: .leading, spacing: 10) {
            TimePair(
                start: TimePoint(caption: fixed ? "Starts" : "Starts about", time: entry.start),
                end: hasEnd ? TimePoint(caption: fixed ? "Ends" : "Ends about", time: entry.end,
                                        dayOffset: entry.start.day.days(until: entry.end.day)) : nil,
                symbol: "clock", middle: hasEnd ? durationText(minutes: minutes) : nil)
            if !fixed {
                Text("Follows the order of the day.").font(.caption).foregroundStyle(Color.tvSecondary)
            }
        }
        .card(padding: 16)
    }

    /// The journey to a place: when to leave and when you get there, the time it takes and its rides.
    private func journeyTimes(_ entry: ScheduledItem, journey: Journey) -> some View {
        let legs = journey.legs
        let rides = legs.filter { $0.kind == .ride }.count
        let origin = legs.first?.from?.name
        let destination = StepText.destinationName(entry, in: trip)
        let open = legs.filter { !$0.isDone }
        let known = open.map { JourneyRules.minutes(of: $0, fallback: $0.kind == .walk ? StepText.walkMinutes($0, routes: routes) : nil) }
        // A ride with no times or minutes: its length is unknown, so no total is given.
        let total = known.contains(where: { $0 == nil }) ? 0 : known.compactMap { $0 }.reduce(0, +)
        return VStack(alignment: .leading, spacing: 12) {
            if let timing = journeyTiming,
               let leave = LocalTime(instant: timing.start, zone: context.day.zone),
               let arrive = LocalTime(instant: timing.arrival, zone: context.day.zone) {
                TimePair(
                    start: TimePoint(caption: "Leave about", time: leave, place: origin),
                    end: TimePoint(caption: "Arrive about", time: arrive, dayOffset: leave.day.days(until: arrive.day), place: destination),
                    symbol: rides > 0 ? "tram.fill" : "figure.walk", middle: durationText(minutes: timing.minutes))
            } else if status == .done {
                Label("Arrived", systemImage: "checkmark.circle.fill").font(.tvHeadline).foregroundStyle(Color.tvGreen)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Leave when you are ready").tvOverline()
                    Text(total > 0 ? "About \(durationText(minutes: total))" : "Time not known yet")
                        .font(.system(.title, design: .rounded).weight(.bold)).foregroundStyle(Color.tvText)
                    if total == 0, rides > 0 {
                        Text("Add the ride's minutes in its details to see when you arrive.")
                            .font(.caption).foregroundStyle(Color.tvSecondary)
                    }
                    if let origin { Text("From \(origin) to \(destination)").tvSecondaryText() }
                }
            }
            if !entry.isUntimed, entry.stayRole == nil {
                // What the journey leads to has its own time: "Starts 10:15", in amber when the
                // planned arrival is after it or the plan leaves before the step before it ends.
                let warning = latenessText(entry)
                let late = warning != nil
                Label {
                    Text("\(entry.isFixed ? "Starts" : "Starts about") \(entry.start.time(inDay: context.day.zone))"
                         + (warning.map { " · " + $0 } ?? ""))
                        .font(.system(.subheadline).weight(.semibold)).foregroundStyle(late ? Color.tvAmber : Color.tvText)
                } icon: {
                    Image(systemName: late ? "exclamationmark.triangle.fill" : "flag.checkered")
                        .foregroundStyle(late ? Color.tvAmber : StepText.tint(step, in: trip))
                }
                .padding(.vertical, 6).padding(.horizontal, 10)
                .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 6) {
                Text(rides == 0 ? "On foot" : (rides == 1 ? "1 ride, no changes" : "\(rides) rides, \(rides - 1) \(rides == 2 ? "change" : "changes")"))
                    .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                Spacer(minLength: 0)
                ForEach(legs.filter { $0.kind == .ride }) { LineBadge(leg: $0) }
            }
            .accessibilityElement(children: .combine)
        }
        .card(padding: 16)
    }

    /// A stay with no journey to it: check-in and check-out.
    private func stayTimes(_ stay: StayDetails, role: StayRole?) -> some View {
        let nights = stay.checkIn.day.days(until: stay.checkOut.day)
        return VStack(alignment: .leading, spacing: 10) {
            TimePair(
                start: TimePoint(caption: "Check-in from", time: stay.checkIn, place: stay.checkIn.dateText),
                end: TimePoint(caption: "Check-out by", time: stay.checkOut, place: stay.checkOut.dateText),
                symbol: "moon.stars.fill", middle: nights > 0 ? (nights == 1 ? "1 night" : "\(nights) nights") : nil,
                emphasis: role == .leave ? .end : .start)
            Text(role == .leave ? "No set time. Leave when you are ready to move on."
                 : "No set time. Go whenever you are ready.")
                .font(.caption).foregroundStyle(Color.tvSecondary)
        }
        .card(padding: 16)
    }

    private func timeNotSetCard(_ entry: ScheduledItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Time not set").tvOverline()
            Text("It is on this day without a time. Set it once you know it, with its time zone.")
                .font(.tvBody).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
            if let minutes = entry.estimatedRideMinutes {
                Text("The ride takes about \(durationText(minutes: minutes)), so the next step is planned after it. The ticket's times replace this.")
                    .tvSecondaryText().fixedSize(horizontal: false, vertical: true)
            }
            TimeNotSetPill(itemId: entry.item.id)
        }
        .card(fill: Color.tvAmber.opacity(0.06), border: Color.tvAmber.opacity(0.4), padding: 16)
    }

    /// A ride: the line and direction, then boarding and getting off with their times.
    private func rideTimes(_ leg: JourneyLeg) -> some View {
        var middle: [String] = []
        if let stops = leg.stops { middle.append(stops == 1 ? "1 stop" : "\(stops) stops") }
        if let minutes = JourneyRules.minutes(of: leg) { middle.append(durationText(minutes: minutes)) }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LineBadge(leg: leg, large: true).layoutPriority(1)
                if let direction = leg.direction {
                    Text("toward \(TransitousPlan.displayHeadsign(direction))").font(.tvHeadline).foregroundStyle(Color.tvText).lineLimit(2)
                } else if leg.line == nil {
                    Text("Add the line and stops").font(.tvBody).foregroundStyle(Color.tvSecondary)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 0) {
                rideEnd("Board", time: leg.departs, station: leg.from?.name ?? "Boarding station", first: true, color: leg.lineColor)
                if !middle.isEmpty {
                    Text(middle.joined(separator: " · "))
                        .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                        .padding(.leading, 30).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(alignment: .leading) {
                            Rectangle().fill(Color(hexString: leg.lineColor) ?? .tvKindTransit).frame(width: 4).padding(.leading, 6)
                        }
                }
                rideEnd("Get off", time: leg.arrives, station: leg.to?.name ?? "Your stop", first: false, color: leg.lineColor)
            }
        }
        .card(padding: 16)
    }

    /// Boarding or getting off: a node on the line, the station, and the time large on the right.
    private func rideEnd(_ caption: String, time: LocalTime?, station: String, first: Bool, color: String?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Circle().fill(Color.tvCard).frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(Color(hexString: color) ?? .tvKindTransit, lineWidth: 3.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(caption).tvOverline()
                Text(station).font(.tvHeadline).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let time {
                VStack(alignment: .trailing, spacing: 2) {
                    Text.clock(time.timeText, big: .system(.title, design: .rounded).weight(.bold),
                               small: .system(.footnote, design: .rounded).weight(.bold)).monospacedDigit()
                        .foregroundStyle(Color.tvText)
                    if let note = TimePoint(caption: "", time: time).zoneNote {
                        Text(note).font(.caption2.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func walkTimes(_ leg: JourneyLeg) -> some View {
        let route = routes.shownRoute(for: leg)
        let meters = route?.meters ?? StepText.walkMeters(leg, routes: routes)
        let minutes = route?.minutes ?? StepText.walkMinutes(leg, routes: routes)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Walk").tvOverline()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let minutes {
                    Text("\(minutes) min").font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
                        .foregroundStyle(Color.tvText)
                }
                if let meters {
                    Text(WalkGuidance.distanceText(meters)).font(.tvTime(.title3)).foregroundStyle(Color.tvSecondary)
                }
                Spacer(minLength: 0)
                if routes.isSavedOnly(leg) { Pill(text: "Saved route", color: .tvWarning, icon: "icloud.slash") }
            }
            if let from = leg.from?.name, let to = leg.to?.name {
                Text("From \(from) to \(to)").font(.tvCaption).foregroundStyle(Color.tvSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .card(padding: 16)
    }

    private func otherLegTimes(_ leg: JourneyLeg) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(leg.kind.label).tvOverline()
            Text(leg.minutes.map { durationText(minutes: $0) } ?? "No set length")
                .font(.system(.title, design: .rounded).weight(.bold)).foregroundStyle(Color.tvText)
            if let text = leg.text?.nonEmpty, text != StepText.title(step, in: trip) { Text(text).tvSecondaryText() }
        }
        .accessibilityElement(children: .combine)
        .card(padding: 16)
    }

    // MARK: Sections

    @ViewBuilder
    private var sections: some View {
        switch step.kind {
        case .leg(let leg, _, _):
            switch leg.kind {
            case .ride: rideSections(leg)
            case .walk: walkSections(leg)
            default: notesCard(leg.notes)
            }
        case .item, .arrival:
            itemSections
        default:
            EmptyView()
        }
    }

    /// What "Check this route" found about this step (or, on the "Go to" step, the whole route).
    @ViewBuilder
    private var checkFindings: some View {
        if let itemId = step.itemId {
            switch step.kind {
            case .leg(let leg, _, _): RouteCheckFindingsList(itemId: itemId, legId: leg.id)
            case .arrival: RouteCheckFindingsList(itemId: itemId, legId: nil)
            default: EmptyView()
            }
        }
    }

    private func rideSections(_ leg: JourneyLeg) -> some View {
        Group {
            SettingsCard(icon: "point.topleft.down.to.point.bottomright.curvepath", title: "Stops", tint: .tvKindTransit) {
                stopsList(leg)
            }
            SettingsCard(icon: "info.circle", title: "About this ride") {
                if let operatorName = leg.operatorName { SettingsRow(title: operatorName, symbol: "building.2") }
                if let notes = leg.notes?.nonEmpty { SettingsRow(title: notes, symbol: "note.text") }
                if leg.source != .router {
                    if let transitMinutes {
                        SettingsRow(title: "Apple Maps estimate: about \(durationText(minutes: transitMinutes)) by public transport",
                                    symbol: "tram.circle")
                    } else if transitLookupDone {
                        SettingsRow(title: "No public transport estimate available right now", symbol: "tram.circle")
                    }
                }
                if leg.source == .router {
                    TransitAttribution()
                } else {
                    Text("Train details come from what you enter; Apple Maps can show live train times").tvSecondaryText()
                }
            }
        }
    }

    /// Boarding station, the stops in between (with times when known), and where to get off.
    private func stopsList(_ leg: JourneyLeg) -> some View {
        let color = Color(hexString: leg.lineColor) ?? .tvAccent
        var rows: [(name: String, time: String?, end: Bool)] = []
        rows.append((leg.from?.name ?? "Boarding station", leg.departs?.timeText, true))
        rows += leg.intermediateStops.map { ($0.name, $0.arrives?.timeText, false) }
        rows.append((leg.to?.name ?? "Your stop", leg.arrives?.timeText, true))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        VStack(spacing: 0) {
                            Rectangle().fill(index == 0 ? Color.clear : color).frame(width: 6)
                            Rectangle().fill(index == rows.count - 1 ? Color.clear : color).frame(width: 6)
                        }
                        Circle().fill(Color.tvCard).frame(width: row.end ? 16 : 10, height: row.end ? 16 : 10)
                            .overlay(Circle().strokeBorder(row.end ? color : Color.white.opacity(0.85), lineWidth: row.end ? 3.5 : 2))
                    }
                    .frame(width: 24)
                    Text(row.name).font(row.end ? .system(.subheadline).weight(.semibold) : .tvCaption)
                        .foregroundStyle(row.end ? Color.tvText : Color.tvSecondary)
                    Spacer(minLength: 4)
                    if let time = row.time { Text(time).font(.caption).monospacedDigit().foregroundStyle(Color.tvSecondary) }
                }
                .frame(minHeight: row.end ? 34 : 26)
            }
            if leg.intermediateStops.isEmpty, let stops = leg.stops, stops > 0 {
                Text(stops == 1 ? "1 stop in between" : "\(stops) stops in between").font(.caption)
                    .foregroundStyle(Color.tvSecondary).padding(.leading, 36).padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func walkSections(_ leg: JourneyLeg) -> some View {
        let route = routes.shownRoute(for: leg)
        SettingsCard(icon: "arrow.triangle.turn.up.right.diamond.fill", title: "Directions", tint: .tvKindWalk) {
            if let route {
                let rows = route.steps.filter { !$0.instructions.trimmingCharacters(in: .whitespaces).isEmpty }
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, turn in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: Guidance.turnSymbol(turn.instructions)).font(.headline).frame(width: 28)
                                .foregroundStyle(Color.tvAccentText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(turn.instructions).font(.tvBody).foregroundStyle(Color.tvText)
                                if turn.distanceMeters > 0 {
                                    Text("then \(WalkGuidance.distanceText(turn.distanceMeters))").font(.caption).foregroundStyle(Color.tvSecondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                        .accessibilityElement(children: .combine)
                        if index < rows.count - 1 { SettingsDivider().padding(.leading, 40) }
                    }
                }
            } else if routes.isSavedOnly(leg) {
                Label("The walking route could not be worked out. Check the connection.", systemImage: "wifi.slash").tvSecondaryText()
            } else {
                HStack { ProgressView(); Text("Working out the walking route…").tvSecondaryText() }
            }
        }
        notesCard(leg.notes)
    }

    @ViewBuilder
    private var itemSections: some View {
        if let entry = step.entry {
            if case .arrival = step.kind, let itemId = step.itemId, trip.journeys[itemId] != nil {
                JourneyRouteCard(itemId: itemId, context: context, onOpen: onOpenStep)
            }
            if let stay, case .arrival = step.kind { stayCard(stay) }
            if trip.stayRole(of: entry.item) == .leave, let bookingId = entry.item.bookingId,
               let move = LuggageMoves.move(leaving: bookingId, in: trip) {
                LuggageCard(move: move)
            }
            if ride != nil, let bookingId = entry.item.bookingId {
                // The train's own card: seat, platform, tickets and its stations.
                RideDetailsCard(bookingId: bookingId)
            } else if let place = trip.destinationPlace(of: entry.item), entryFlight == nil {
                placeCard(place)
            }
            if let booking = trip.booking(for: entry.item) {
                bookingCard(booking)
                if !booking.steps.isEmpty, entry.anchor != nil, entry.anchor == booking.anchors.first?.anchor {
                    BookingStepsCard(steps: booking.steps, dayZone: context.day.zone)
                }
            }
            notesCard(entry.item.notes)
        }
    }

    private func stayCard(_ stay: StayDetails) -> some View {
        SettingsCard(icon: "bed.double.fill", title: "Stay", tint: .tvKindStay) {
            SettingsRow(title: "Check-in", symbol: "key.fill") {
                SettingsValue("from \(stay.checkIn.timeText), \(stay.checkIn.dateText)")
            }
            SettingsDivider()
            SettingsRow(title: "Check-out", symbol: "door.left.hand.open") {
                SettingsValue("by \(stay.checkOut.timeText), \(stay.checkOut.dateText)")
            }
        }
    }

    private func placeCard(_ place: Place) -> some View {
        SettingsCard(icon: "mappin.and.ellipse", title: "Place") {
            VStack(alignment: .leading, spacing: 4) {
                Text(place.name).font(.tvHeadline).foregroundStyle(Color.tvText)
                if let japanese = place.nameJapanese?.nonEmpty, japanese != place.name { Text(japanese).tvSecondaryText() }
                if let address = place.address?.nonEmpty {
                    Text(address).font(.tvBody).foregroundStyle(Color.tvSecondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                }
            }
            .accessibilityElement(children: .combine)
            if place.isApproximate { ApproximatePill() }
        }
    }

    private func bookingCard(_ booking: Booking) -> some View {
        SettingsCard(icon: booking.type.symbol, title: "Booking", tint: StepText.tint(step, in: trip),
                     pill: booking.isPlannedRide ? ("Not booked yet", Color.tvAmber, "ticket" as String?)
                        : (booking.status.label, booking.status.color,
                           booking.status == .confirmed ? "checkmark.circle.fill" : (booking.status.isUncertain ? "exclamationmark.circle.fill" : nil))) {
            SettingsRow(title: DisplayText.titled(booking.provider)) {
                if let reference = booking.reference?.nonEmpty {
                    Text(reference).font(.system(.body, design: .monospaced)).foregroundStyle(Color.tvSecondary)
                        .textSelection(.enabled)
                }
            }
            if let review = booking.review { NeedsCheckPill(bookingId: booking.id, count: review.fields.count) }
            NavigationLink(value: BookingRoute(id: booking.id)) {
                NavRowLabel(title: "Booking and documents", symbol: "doc.text")
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func notesCard(_ notes: String?) -> some View {
        if let notes = notes?.nonEmpty {
            SettingsCard(icon: "note.text", title: "Notes", tint: .tvKindPlan) {
                Text(notes).font(.tvBody).foregroundStyle(Color.tvText).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var moreLink: some View {
        if let itemId = step.itemId, trip.items[itemId] != nil {
            NavigationLink(value: ItemRoute(id: itemId)) {
                NavRowLabel(title: step.leg != nil ? "The whole journey and other routes" : "More details", symbol: "info.circle")
            }
            .buttonStyle(.plain)
        } else if let bookingId = step.entry?.landingBookingId {
            NavigationLink(value: BookingRoute(id: bookingId)) {
                NavRowLabel(title: "The flight booking", symbol: "airplane")
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Editing a leg

    private func manage(_ leg: JourneyLeg, itemId: String, index: Int) -> some View {
        let journey = trip.journeys[itemId]
        let count = journey?.legs.count ?? 1
        return SettingsCard(icon: "slider.horizontal.3", title: "Change this step") {
            VStack(alignment: .leading, spacing: 0) {
                switch leg.kind {
                case .ride:
                    manageButton("Ride details", "pencil") { editing = LegRoute(itemId: itemId, legId: leg.id) }
                    manageButton("Change start station", "tram") { choose(leg, .from, itemId: itemId, journey: journey) }
                    manageButton("Change end station", "tram.fill") { choose(leg, .to, itemId: itemId, journey: journey) }
                case .walk:
                    if leg.to?.isStation == true {
                        manageButton("Change station", "tram") { choose(leg, .to, itemId: itemId, journey: journey) }
                    }
                    if leg.from?.isStation == true {
                        manageButton("Change start station", "tram") { choose(leg, .from, itemId: itemId, journey: journey) }
                    }
                    manageButton("Notes", "pencil") { editing = LegRoute(itemId: itemId, legId: leg.id) }
                default:
                    manageButton("Edit", "pencil") { editing = LegRoute(itemId: itemId, legId: leg.id) }
                }
                Menu {
                    Section("Before this step") {
                        Button("Walk", systemImage: "figure.walk") { store.addLeg(kind: .walk, at: index, toItem: itemId) }
                        Button("Ride", systemImage: "tram.fill") { store.addLeg(kind: .ride, at: index, toItem: itemId) }
                        Button("Something else", systemImage: "ellipsis.circle") { store.addLeg(kind: .other, text: "Taxi", at: index, toItem: itemId) }
                    }
                    Section("After this step") {
                        Button("Walk", systemImage: "figure.walk") { store.addLeg(kind: .walk, at: index + 1, toItem: itemId) }
                        Button("Ride", systemImage: "tram.fill") { store.addLeg(kind: .ride, at: index + 1, toItem: itemId) }
                        Button("Something else", systemImage: "ellipsis.circle") { store.addLeg(kind: .other, text: "Taxi", at: index + 1, toItem: itemId) }
                    }
                } label: {
                    manageLabel("Add a step", "plus")
                }
                if index > 0 {
                    manageButton("Move up", "arrow.up") { store.moveLeg(leg.id, toIndex: index - 1, ofItem: itemId) }
                }
                if index < count - 1 {
                    manageButton("Move down", "arrow.down") { store.moveLeg(leg.id, toIndex: index + 1, ofItem: itemId) }
                }
                if !leg.isDone {
                    manageButton("Mark done", "checkmark") { store.markDone(step) }
                } else {
                    manageButton("Set back to not started", "arrow.counterclockwise") { store.reopen(step) }
                }
                SettingsDivider().padding(.vertical, 4)
                Button(role: .destructive) { confirmDelete = true } label: {
                    manageLabel("Delete step", "trash", color: .tvWarning)
                }
            }
            Text(leg.source.label).font(.caption).foregroundStyle(Color.tvSecondary)
        }
    }

    private func manageButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { manageLabel(title, symbol) }
    }

    private func manageLabel(_ title: String, _ symbol: String, color: Color = .tvAccentText) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(color)
            Text(title).font(.tvBody).foregroundStyle(color == .tvWarning ? color : Color.tvText)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func choose(_ leg: JourneyLeg, _ end: Edits.LegEnd, itemId: String, journey: Journey?) {
        let current = end == .from ? leg.from : leg.to
        // Stations for the start of a ride are looked for near where the journey starts, for its
        // end near the destination; a walk's station near that station.
        let anchor: JourneyStop? = leg.kind == .ride ? (end == .from ? journey?.origin : journey?.destination) : current
        stationChoice = StationChoice(itemId: itemId, legId: leg.id, end: end, current: current,
                                      anchor: anchor?.coordinate ?? current?.coordinate)
    }

    // MARK: Loading

    private func prepare() async {
        guard let leg = step.leg else { return }
        switch leg.kind {
        case .walk:
            await routes.refresh(leg, maxAge: 6 * 3600)
        case .ride:
            transitMinutes = nil
            transitLookupDone = false
            if leg.source != .router, let a = leg.from?.clCoordinate, let b = leg.to?.clCoordinate {
                transitMinutes = await Self.transitMinutes(from: a, to: b)
            }
            transitLookupDone = true
        default:
            break
        }
    }

    /// Apple Maps' public transport time between two points (no route: Apple gives none to apps).
    static func transitMinutes(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> Int? {
        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        request.transportType = .transit
        return await withCheckedContinuation { continuation in
            MKDirections(request: request).calculateETA { response, _ in
                continuation.resume(returning: response.map { max(1, Int(($0.expectedTravelTime / 60).rounded())) })
            }
        }
    }
}

// MARK: - Times

/// One end of a stretch of time: "Departs 20:50 SIN Singapore".
struct TimePoint {
    var caption: String
    var time: LocalTime?
    /// Days after the start ("+1" when a flight lands the next day).
    var dayOffset = 0
    var place: String?
    var detail: String?
    /// The time it replaced (a delay), shown struck through.
    var was: LocalTime?

    /// "local time · UTC+5:30" when the phone shows a different clock at that moment, so the
    /// time is read where it happens.
    var zoneNote: String? {
        guard let time, time.needsZoneLabel(deviceZone: .current) else { return nil }
        return "local time · " + time.zoneLabel
    }
}

/// Two times side by side, large, with what lies between them; stacked when they do not fit.
struct TimePair: View {
    enum Emphasis { case start, end, both }
    let start: TimePoint
    var end: TimePoint?
    var symbol = "arrow.right"
    var middle: String?
    var emphasis: Emphasis = .both

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side, the long names wrapping in their column; stacked at accessibility sizes.
        Group {
            if !typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 6) {
                    column(start, alignment: .leading, strong: emphasis != .end)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let end {
                        connector.frame(width: 72).padding(.top, 26)
                        column(end, alignment: .trailing, strong: emphasis != .start)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            } else {
                stacked
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 10) {
            column(start, alignment: .leading, strong: emphasis != .end)
            if let end {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
                    if let middle { Text(middle).font(.tvCaption).foregroundStyle(Color.tvSecondary) }
                }
                column(end, alignment: .leading, strong: emphasis != .start)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var connector: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                line
                Image(systemName: symbol).font(.system(.footnote).weight(.semibold)).foregroundStyle(Color.tvSecondary)
                line
            }
            if let middle {
                Text(middle).font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }

    private var line: some View {
        Rectangle().fill(Color.tvBorder).frame(height: 1.5).frame(maxWidth: .infinity)
    }

    private func column(_ point: TimePoint, alignment: HorizontalAlignment, strong: Bool) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(point.caption).tvOverline()
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text.clock(point.time?.timeText ?? "–", big: .system(.largeTitle, design: .rounded).weight(.bold),
                           small: .system(.callout, design: .rounded).weight(.bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(strong ? Color.tvText : Color.tvText.opacity(0.75))
                if point.dayOffset > 0 {
                    Text("+\(point.dayOffset)").font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(Color.tvAmber)
                        .accessibilityLabel(point.dayOffset == 1 ? "next day" : "\(point.dayOffset) days later")
                }
            }
            if let was = point.was {
                Text(was.timeText).font(.caption).strikethrough().foregroundStyle(Color.tvSecondary)
                    .accessibilityLabel("was \(was.timeText)")
            }
            if let place = point.place {
                Text(place).font(.tvHeadline).foregroundStyle(Color.tvText)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .leading).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail = point.detail { Text(detail).font(.tvCaption).foregroundStyle(Color.tvSecondary) }
            if let note = point.zoneNote {
                Text(note).font(.caption2.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.vertical, 2).padding(.horizontal, 6)
                    .background(Color.tvRaised, in: Capsule())
            }
        }
    }
}

/// Small labelled facts in a row that wraps: "Flight SA123", "Terminal 2"…
struct FactGrid: View {
    let facts: [(String, String)]

    var body: some View {
        if !facts.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(facts.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(facts[index].0).tvOverline()
                        Text(facts[index].1).font(.tvTime(.subheadline)).foregroundStyle(Color.tvText).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8).padding(.horizontal, 10)
                    .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// A row that leads somewhere, in the look of a Settings action.
struct NavRowLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 20)
            Text(title).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
        }
        .font(.tvHeadline)
        .foregroundStyle(Color.tvAccentText)
        .padding(.vertical, 11).padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.tvRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .contentShape(Rectangle())
    }
}

// MARK: - The journey's route

/// The legs of a journey as a compact timeline: the line in its colour, direction, stops and
/// times; tapping a leg opens its own details.
struct JourneyRouteCard: View {
    @Environment(WalkingRoutes.self) private var routes
    let itemId: String
    let context: DayContext
    let onOpen: (DayStep) -> Void

    private var trip: EffectiveTrip { context.trip }

    var body: some View {
        let steps = context.steps.filter { step in
            guard step.itemId == itemId else { return false }
            switch step.kind {
            case .leg, .transfer: return true
            default: return false
            }
        }
        SettingsCard(icon: "point.topleft.down.to.point.bottomright.curvepath", title: "Route", tint: .tvKindTransit,
                     pill: steps.isEmpty ? nil : ("\(steps.filter { $0.leg != nil }.count) steps", .tvSecondary, nil)) {
            if steps.isEmpty {
                Text("No steps yet. Add them from More details.").tvSecondaryText()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                        row(step, first: index == 0, last: index == steps.count - 1)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ step: DayStep, first: Bool, last: Bool) -> some View {
        switch step.kind {
        case .leg(let leg, _, _):
            Button { onOpen(step) } label: { legRow(leg, step: step, first: first, last: last) }
                .buttonStyle(.plain)
                .accessibilityHint("Shows this step's details")
        case .transfer:
            HStack(spacing: 10) {
                Color.clear.frame(width: 30, height: 1)
                Label(StepText.title(step, in: trip), systemImage: "arrow.triangle.swap")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 30)
            .background(alignment: .topLeading) { rail(color: .tvBorder, dashed: false, first: first, last: last) }
            .accessibilityElement(children: .combine)
        default:
            EmptyView()
        }
    }

    private func legRow(_ leg: JourneyLeg, step: DayStep, first: Bool, last: Bool) -> some View {
        let lineColor = Color(hexString: leg.lineColor) ?? .tvKindTransit
        let color: Color = leg.kind == .ride ? lineColor : (leg.kind == .walk ? .tvKindWalk : .tvKindPlan)
        return HStack(alignment: .top, spacing: 10) {
            node(leg, color: color)
            VStack(alignment: .leading, spacing: 3) {
                switch leg.kind {
                case .ride:
                    if leg.line != nil {
                        LineBadge(leg: leg)
                    }
                    Text(leg.direction.map { "toward \(TransitousPlan.displayHeadsign($0))" } ?? "Ride")
                        .font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                        .multilineTextAlignment(.leading)
                    Text([leg.from?.name, leg.to?.name].compactMap { $0 }.joined(separator: " → "))
                        .font(.tvCaption).foregroundStyle(Color.tvSecondary).lineLimit(2)
                    let extra = [leg.stops.map { $0 == 1 ? "1 stop" : "\($0) stops" },
                                 JourneyRules.minutes(of: leg).map { durationText(minutes: $0) }].compactMap { $0 }
                    if !extra.isEmpty { Text(extra.joined(separator: " · ")).font(.caption).foregroundStyle(Color.tvSecondary.opacity(0.8)) }
                case .walk:
                    Text(StepText.title(step, in: trip)).font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                        .multilineTextAlignment(.leading)
                    let parts = [StepText.walkMinutes(leg, routes: routes).map { "\($0) min" },
                                 StepText.walkMeters(leg, routes: routes).map { WalkGuidance.distanceText($0) }].compactMap { $0 }
                    if !parts.isEmpty { Text(parts.joined(separator: " · ")).font(.tvCaption).foregroundStyle(Color.tvSecondary) }
                default:
                    Text(leg.title).font(.system(.subheadline).weight(.semibold)).foregroundStyle(Color.tvText)
                    if let minutes = leg.minutes { Text(durationText(minutes: minutes)).font(.tvCaption).foregroundStyle(Color.tvSecondary) }
                }
            }
            .padding(.top, 5)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                if let departs = leg.departs {
                    Text(departs.time(inDay: context.day.zone)).font(.tvTime(.subheadline)).foregroundStyle(Color.tvText)
                }
                if let arrives = leg.arrives, leg.kind == .ride {
                    Text(arrives.time(inDay: context.day.zone)).font(.caption).monospacedDigit().foregroundStyle(Color.tvSecondary)
                }
            }
            .padding(.top, 5)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                .padding(.top, 9).accessibilityHidden(true)
        }
        .padding(.bottom, last ? 0 : 12)
        .background(alignment: .topLeading) {
            rail(color: leg.kind == .ride ? lineColor : Color.tvSecondary.opacity(0.6), dashed: leg.kind != .ride, first: first, last: last)
        }
        .opacity(leg.isDone ? 0.55 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(statusText(leg.status))
    }

    private func node(_ leg: JourneyLeg, color: Color) -> some View {
        ZStack {
            if leg.isDone {
                Circle().fill(Color.tvCard)
                Circle().fill(Color.tvGreen.opacity(0.18))
                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.tvGreen)
            } else if leg.isActive {
                Circle().fill(Color.tvAccent)
                Image(systemName: leg.kind.symbol).font(.caption.weight(.bold)).foregroundStyle(.white)
            } else if leg.kind == .ride {
                Circle().fill(color)
                Image(systemName: leg.kind.symbol).font(.caption.weight(.bold))
                    .foregroundStyle(Color(hexString: leg.lineTextColor) ?? .white)
            } else {
                Circle().fill(Color.tvCard)
                Circle().strokeBorder(color.opacity(0.8), lineWidth: 1.5)
                Image(systemName: leg.kind.symbol).font(.caption.weight(.semibold)).foregroundStyle(color)
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }

    /// The line behind the nodes, from the first node to the last.
    private func rail(color: Color, dashed: Bool, first: Bool, last: Bool) -> some View {
        GeometryReader { geo in
            Path { path in
                path.move(to: CGPoint(x: 15, y: first ? 15 : 0))
                path.addLine(to: CGPoint(x: 15, y: last ? 15 : geo.size.height))
            }
            .stroke(color, style: StrokeStyle(lineWidth: dashed ? 2.5 : 4, lineCap: .round, dash: dashed ? [1, 5] : []))
        }
        .accessibilityHidden(true)
    }
}
