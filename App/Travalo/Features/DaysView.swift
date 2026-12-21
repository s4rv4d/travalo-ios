import SwiftUI
import TripCore

struct AddTarget: Identifiable {
    let id = UUID()
    var dayId: String
    var startHour: Int?
    var startMinute: Int?
}

struct DaysView: View {
    @Environment(TripStore.self) private var store
    @State private var selectedDayId: String?
    @State private var editMode: EditMode = .inactive
    @State private var addTarget: AddTarget?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Group {
                if let trip = store.trip, !trip.days.isEmpty {
                    let day = currentDay(in: trip)
                    VStack(spacing: 0) {
                        DayPicker(days: trip.days, selectedId: day.id) { selectedDayId = $0 }
                        DayTimeline(trip: trip, day: day, editMode: editMode.isEditing) { addTarget = $0 }
                            .environment(\.editMode, $editMode)
                    }
                } else {
                    Text("This trip has no days.").tvSecondaryText().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .pageBackground()
            .navigationTitle("Days")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(editMode.isEditing ? "Done" : "Reorder") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if let trip = store.trip, !trip.days.isEmpty {
                            addTarget = AddTarget(dayId: currentDay(in: trip).id)
                        }
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add something")
                }
                SettingsButton(isPresented: $showSettings)
            }
            .tripDestinations()
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(item: $addTarget) { target in AddItemSheet(target: target) }
        }
    }

    /// The chosen day, else the day that contains "now", else the first day.
    private func currentDay(in trip: EffectiveTrip) -> Day {
        if let id = selectedDayId, let day = trip.day(id: id) { return day }
        let now = store.now()
        if let today = trip.days.first(where: { LocalTime(instant: now, zone: $0.zone)?.day == $0.date }) { return today }
        return trip.days.first ?? Day(id: "none", date: CalendarDate(year: 2000, month: 1, day: 1) ?? CalendarDate("2000-01-01")!, city: "", zone: "UTC")
    }
}

// MARK: - Day picker

private struct DayPicker: View {
    let days: [Day]
    let selectedId: String
    let onSelect: (String) -> Void

    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(days) { day in
                        let selected = day.id == selectedId
                        Button { onSelect(day.id) } label: {
                            VStack(spacing: 2) {
                                Text(Self.weekdays[day.date.weekdayIndex]).font(.tvOverline)
                                Text(String(day.date.day)).tvTimeStyle(.title3, color: selected ? .white : .tvText)
                                Text(day.date.displayText.split(separator: " ").last.map(String.init) ?? "")
                                    .font(.caption2)
                            }
                            .foregroundStyle(selected ? Color.white : Color.tvSecondary)
                            .frame(width: 56)
                            .padding(.vertical, 8)
                            .background(selected ? Color.tvAccent : Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(selected ? Color.clear : Color.tvBorder, lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(day.id)
                        .accessibilityLabel(day.date.displayText + (day.city.isEmpty ? "" : ", " + day.city))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .onAppear { proxy.scrollTo(selectedId, anchor: .center) }
            .onChange(of: selectedId) { _, id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
        }
    }
}

// MARK: - Timeline

private enum TimelineRow: Identifiable {
    case item(ScheduledItem)
    case leg(TransitLeg, forItemId: String)
    case journeyToggle(itemId: String, legs: [JourneyLeg], expanded: Bool)
    case journeyLeg(JourneyLeg, itemId: String, legs: [JourneyLeg], index: Int)
    case free(FreeBlock)

    var id: String {
        switch self {
        case .item(let entry): return "item-" + entry.item.id
        case .leg(_, let itemId): return "leg-" + itemId
        case .journeyToggle(let itemId, _, _): return "journey-toggle-" + itemId
        case .journeyLeg(let leg, let itemId, _, _): return "journey-" + itemId + "-" + leg.id
        case .free(let block): return "free-\(block.start.local)-\(block.afterItemId ?? "start")"
        }
    }

    var itemId: String? {
        // The derived "Land at" row is not an item of the day: it cannot be moved or deleted.
        if case .item(let entry) = self, !entry.isLanding { return entry.item.id }
        return nil
    }
}

private struct DayTimeline: View {
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var journeys
    @Environment(PlaceResolver.self) private var resolver
    let trip: EffectiveTrip
    let day: Day
    let editMode: Bool
    let onAdd: (AddTarget) -> Void
    /// Journeys the person folded or unfolded; others show their legs unless finished.
    @State private var expandedOverrides: [String: Bool] = [:]

    private var schedule: DaySchedule { TripCore.schedule(day, in: trip) }

    private func isExpanded(_ itemId: String, _ journey: Journey) -> Bool {
        expandedOverrides[itemId] ?? (journey.activeLeg != nil || !journey.isFinished)
    }

    private func rows(_ plan: DaySchedule) -> [TimelineRow] {
        if editMode { return plan.entries.map { .item($0) } }
        var result: [TimelineRow] = []
        for block in plan.freeBlocks where block.afterItemId == nil { result.append(.free(block)) }
        for entry in plan.entries {
            let journey = entry.isCancelled ? nil : trip.journeys[entry.item.id]
            if journey == nil, let leg = entry.legBefore, !entry.isCancelled { result.append(.leg(leg, forItemId: entry.item.id)) }
            result.append(.item(entry))
            // The journey's legs, under the step they lead to, on a branch of the line.
            if let journey, !journey.legs.isEmpty {
                let open = isExpanded(entry.item.id, journey)
                result.append(.journeyToggle(itemId: entry.item.id, legs: journey.legs, expanded: open))
                if open {
                    for (index, leg) in journey.legs.enumerated() {
                        result.append(.journeyLeg(leg, itemId: entry.item.id, legs: journey.legs, index: index))
                    }
                }
            }
            for block in plan.freeBlocks where block.afterItemId == entry.item.id { result.append(.free(block)) }
        }
        return result
    }

    var body: some View {
        let plan = schedule
        let rows = rows(plan)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.date.displayText).font(.tvHeadline)
                    if !day.city.isEmpty { Text(day.city).tvSecondaryText() }
                    if let note = timesShownNote(dayZone: day.zone, at: day.time(hour: 12).instant) {
                        Text(note).tvSecondaryText()
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 6)

            if plan.entries.isEmpty {
                EmptyDay { onAdd(AddTarget(dayId: day.id)) }
            } else {
                List {
                    ForEach(rows) { row in
                        rowView(row)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .moveDisabled(row.itemId == nil)
                            .deleteDisabled(!canDelete(row))
                    }
                    .onMove { source, destination in
                        var order = rows
                        order.move(fromOffsets: source, toOffset: destination)
                        store.setOrder(order.compactMap(\.itemId), forDay: day.id)
                    }
                    .onDelete { offsets in
                        for index in offsets { if let id = rows[index].itemId { store.deleteItem(id: id) } }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        // Plan a default journey for each step of the day that leads somewhere new.
        // Also when a step becomes plannable or loses its journey (a train's stations found on
        // the map after launch, a journey that skipped the train dropped).
        .task(id: day.id + "|" + plan.entries.map(\.item.id).joined(separator: ",") + "|"
              + plan.entries.filter { JourneyRules.needsJourney($0, in: trip) }
                .map { $0.item.id + (trip.journeys[$0.item.id] == nil ? "?" : "") }.joined(separator: ",")) {
            for entry in plan.entries where journeys.needsAttention(entry, in: trip) {
                await journeys.ensureJourney(for: entry.item.id, store: store, resolver: resolver)
            }
        }
    }

    private func canDelete(_ row: TimelineRow) -> Bool {
        guard let id = row.itemId, let item = trip.items[id] else { return false }
        return !trip.isBookingFixed(item)
    }

    @ViewBuilder
    private func rowView(_ row: TimelineRow) -> some View {
        switch row {
        case .item(let entry):
            NavigationLink(value: ItemRoute(id: entry.item.id)) {
                ItemRow(trip: trip, entry: entry, dayZone: day.zone)
            }
            .buttonStyle(.plain)
        case .leg(let leg, _):
            LegRow(leg: leg)
        case .journeyToggle(let itemId, let legs, let expanded):
            JourneyToggleRow(itemId: itemId, dayId: day.id, legs: legs, expanded: expanded) {
                withAnimation(.snappy) { expandedOverrides[itemId] = !expanded }
            }
        case .journeyLeg(_, let itemId, let legs, let index):
            JourneyLegSubRow(itemId: itemId, dayId: day.id, legs: legs, index: index)
        case .free(let block):
            FreeRow(block: block, dayZone: day.zone) {
                onAdd(AddTarget(dayId: day.id, startHour: block.start.hour, startMinute: block.start.minute))
            }
        }
    }
}

private struct Rail: View {
    var dot: Color?
    var topInset: CGFloat = 0

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(Color.tvBorder).frame(width: 2)
            if let dot {
                Circle().fill(dot).frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(Color.tvPage, lineWidth: 2))
                    .padding(.top, 16 + topInset)
            }
        }
        .frame(width: 16)
        .accessibilityHidden(true)
    }
}

private struct ItemRow: View {
    let trip: EffectiveTrip
    let entry: ScheduledItem
    let dayZone: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: 2) {
                if entry.isTimeNotSet {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.subheadline).foregroundStyle(Color.tvAmber).accessibilityHidden(true)
                } else if entry.isUntimed {
                    // A stay is a place, not an appointment: no time, just its place in the day.
                    Image(systemName: entry.stayRole == .leave ? "door.left.hand.open" : "house.fill")
                        .font(.subheadline).foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
                } else {
                    Text(entry.start.time(inDay: dayZone)).tvTimeStyle(.subheadline)
                        .minimumScaleFactor(0.7).lineLimit(2).multilineTextAlignment(.trailing)
                    if !entry.isCancelled, entry.end.instant > entry.start.instant {
                        Text(entry.end.time(inDay: dayZone)).font(.caption2).foregroundStyle(Color.tvSecondary).monospacedDigit()
                    }
                }
            }
            .frame(width: 58, alignment: .trailing)
            .padding(.top, 14)

            Rail(dot: entry.item.kind.isUnknown ? .tvSecondary : (entry.isFixed ? .tvAccentText : .tvGreen))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    KindBadge(symbol: entry.isLanding ? "airplane.arrival" : entry.item.kind.symbol)
                    Text(title)
                        .font(.tvHeadline)
                        .strikethrough(entry.isCancelled)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    if entry.isTimeNotSet {
                        TimeNotSetPill(itemId: entry.item.id)
                        if let minutes = entry.estimatedRideMinutes {
                            Text("about \(durationText(minutes: minutes))").tvSecondaryText()
                        }
                    } else if entry.isUntimed {
                        if let area { Text(area).tvSecondaryText() }
                    } else if entry.isLanding {
                        Pill(text: "Flight arrival", color: .tvAccentText, icon: "airplane.arrival")
                    } else if trip.isBookingFixed(entry.item) {
                        Pill(text: "Fixed by booking", color: .tvAccentText, icon: "lock.fill")
                    } else if entry.item.kind.isUnknown {
                        Pill(text: entry.item.kind.label, color: .tvSecondary)
                    }
                    if let status = entry.bookingStatus, status != .confirmed { StatusPill(status: status) }
                }
                if !entry.isLanding, let booking = trip.booking(for: entry.item), let review = booking.review {
                    NeedsCheckPill(bookingId: booking.id, count: review.fields.count)
                }
                if !entry.isCancelled, entry.stayRole != .leave, let target = DirectionsTarget(item: entry.item, in: trip),
                   target.isApproximate {
                    ApproximatePill()
                }
                if trip.journeys[entry.item.id] == nil, JourneyRules.needsJourney(entry, in: trip) {
                    Label("Planning the journey…", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                }
                if let booking = trip.booking(for: entry.item), !booking.steps.isEmpty,
                   entry.anchor != nil, entry.anchor == booking.anchors.first?.anchor {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(booking.steps) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(step.time.map { $0.time(inDay: dayZone) } ?? "")
                                    .font(.caption).monospacedDigit().foregroundStyle(Color.tvSecondary)
                                    .frame(minWidth: 40, alignment: .leading)
                                Text(step.title).font(.tvCaption).foregroundStyle(Color.tvSecondary)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
                if let conflict = entry.conflict {
                    Label(conflictText(conflict), systemImage: "exclamationmark.triangle.fill")
                        .font(.tvCaption).foregroundStyle(Color.tvWarning)
                }
            }
            .card(padding: 12)
            .padding(.vertical, 5)
        }
        .accessibilityElement(children: .contain)
    }

    private var stay: StayDetails? {
        guard entry.isUntimed, case .stay(let stay)? = trip.booking(for: entry.item)?.details else { return nil }
        return stay
    }

    /// Stay steps read "Go to <stay>" / "Leave <stay>" whatever the stored title says.
    private var title: String {
        if let stay, let role = entry.stayRole { return StaySteps.title(for: role, name: stay.name) }
        return entry.item.title
    }

    private var area: String? {
        stay.flatMap { PlaceLookup.area(fromAddress: $0.address) }
    }

    private func conflictText(_ conflict: ScheduleConflict) -> String {
        switch conflict.kind {
        case .tight: return "Tight: about \(conflict.minutesShort) min short to get here in time"
        case .overlap: return "Overlaps the item before by \(conflict.minutesShort) min"
        }
    }
}

private struct LegRow: View {
    let leg: TransitLeg

    var body: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 58)
            Rail(dot: nil)
            HStack(spacing: 6) {
                Image(systemName: leg.mode.symbol).accessibilityHidden(true)
                Text("\(leg.mode.label), \(leg.minutes) min")
                if leg.source == .estimate {
                    Pill(text: "estimate", color: .tvSecondary)
                }
                Spacer(minLength: 0)
            }
            .font(.tvCaption)
            .foregroundStyle(Color.tvSecondary)
            .padding(.vertical, 6)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FreeRow: View {
    let block: FreeBlock
    let dayZone: String
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Color.clear.frame(width: 58)
            Rail(dot: nil)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "sparkles").foregroundStyle(Color.tvAccentText).accessibilityHidden(true)
                    Text("Free \(block.start.time(inDay: dayZone)) to \(block.end.time(inDay: dayZone))")
                        .font(.tvHeadline)
                }
                Text(durationText(minutes: block.minutes) + " with nothing planned").tvSecondaryText()
                Button("Add something", action: onAdd).buttonStyle(.tvSecondaryCompact)
            }
            .card(fill: .clear, border: .tvBorder, dashed: true, padding: 12)
            .padding(.vertical, 5)
        }
    }
}

private struct EmptyDay: View {
    let onAdd: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "sun.max").font(.system(size: 40)).foregroundStyle(Color.tvAccentText).accessibilityHidden(true)
            Text("A free day").font(.tvTitle)
            Text("Nothing planned yet. Add a plan, a meal or a note.").tvSecondaryText().multilineTextAlignment(.center)
            Button("Add something", action: onAdd).buttonStyle(.tvPrimary).padding(.horizontal, 40).padding(.top, 8)
            Spacer()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
