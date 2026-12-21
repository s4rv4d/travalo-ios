import SwiftUI
import TripCore

// MARK: - Detail

struct ItemDetailView: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemId: String
    @State private var editing = false
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if let bookingId = LandingRow.bookingId(fromItemId: itemId), store.trip?.bookings[bookingId] != nil {
                // The "Land at" row is derived from the flight booking: its details are the booking's.
                BookingDetailView(bookingId: bookingId)
            } else if let trip = store.trip, let item = trip.items[itemId] {
                content(trip: trip, item: item)
            } else {
                Text("This item no longer exists.").tvSecondaryText().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .pageBackground()
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(trip: EffectiveTrip, item: PlanItem) -> some View {
        let role = trip.stayRole(of: item)
        let fixedByBooking = trip.isBookingFixed(item) && role == nil
        let booking = trip.booking(for: item)
        let day = trip.day(containing: item.id)
        let stay: StayDetails? = { if case .stay(let s)? = booking?.details { return s } else { return nil } }()
        let place = DirectionsTarget.place(for: item, in: trip)
        let title = role.flatMap { r in stay.map { StaySteps.title(for: r, name: $0.name) } } ?? item.title
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    KindBadge(symbol: item.kind.symbol)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.tvTitle)
                        Text(item.kind.label).tvSecondaryText()
                    }
                }

                if JourneyCoordinator.canHaveJourney(item.id, in: trip) {
                    JourneyCard(itemId: item.id)
                }

                if let place {
                    PlaceCard(place: place, target: DirectionsTarget(item: item, in: trip), title: stay?.name, city: day?.city)
                }

                VStack(alignment: .leading, spacing: 12) {
                    if let day { DetailRow(label: "Day", value: day.date.displayText + (day.city.isEmpty ? "" : ", " + day.city)) }
                    if let role, let stay {
                        // The booking's times, as information only: they do not drive the day.
                        DetailRow(label: "When", value: role == .goTo
                                  ? "No set time. Go whenever you are ready."
                                  : "No set time. Leave when you are ready to move on.")
                        DetailRow(label: "Check-in", value: "From " + stay.checkIn.shownDateTime)
                        DetailRow(label: "Check-out", value: "By " + stay.checkOut.shownDateTime)
                    } else if item.awaitsTime {
                        DetailRow(label: "When", value: "On this day. The time is not set yet.")
                        TimeNotSetPill(itemId: item.id)
                    } else {
                        switch item.timing {
                        case .fixed(let start, let end):
                            DetailRow(label: "Starts", value: start.shownDateTime)
                            if let end { DetailRow(label: "Ends", value: end.shownDateTime) }
                        case .flexible(let minutes, let preferred):
                            DetailRow(label: "Length", value: minutes == 0 ? "No set length" : durationText(minutes: minutes))
                            if let preferred { DetailRow(label: "Preferred start", value: preferred.shown) }
                            else { DetailRow(label: "Start", value: "Follows the order of the day") }
                        }
                    }
                    if place == nil, let place = trip.place(for: item) {
                        DetailRow(label: "Place", value: place.name + (place.nameJapanese.map { " (\($0))" } ?? ""))
                        if let address = place.address { DetailRow(label: "Address", value: address) }
                    }
                    if let notes = item.notes, !notes.isEmpty { DetailRow(label: "Notes", value: notes) }
                }
                .card()

                if fixedByBooking {
                    Label("Fixed by booking. To change the time, change the booking.", systemImage: "lock.fill")
                        .font(.tvCaption).foregroundStyle(Color.tvAccentText)
                }

                if let booking, !booking.steps.isEmpty, booking.anchors.first.map({ trip.anchor(of: item) == $0.anchor }) ?? false {
                    BookingStepsCard(steps: booking.steps, dayZone: day?.zone)
                }

                if let booking {
                    NavigationLink(value: BookingRoute(id: booking.id)) {
                        HStack(spacing: 10) {
                            KindBadge(symbol: booking.type.symbol)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Booking").font(.tvOverline).textCase(.uppercase).foregroundStyle(Color.tvSecondary)
                                Text(booking.provider).font(.tvHeadline)
                                StatusPill(status: booking.status)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
                        }
                        .card()
                    }
                    .buttonStyle(.plain)
                }

                VStack(spacing: 10) {
                    Button("Edit") { editing = true }.buttonStyle(.tvSecondary)
                    if !trip.isBookingFixed(item) {
                        Button("Delete", role: .destructive) { confirmDelete = true }
                            .buttonStyle(.tvSecondary)
                    }
                }
            }
            .padding(16)
        }
        .sheet(isPresented: $editing) { EditItemSheet(itemId: item.id) }
        .confirmationDialog("Delete this item?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if store.deleteItem(id: item.id) { dismiss() }
            }
        }
    }
}

struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).tvOverline()
            Text(value).font(.tvBody).foregroundStyle(Color.tvText).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Edit

struct EditItemSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemId: String

    @State private var title = ""
    @State private var notes = ""
    @State private var minutes = 60
    @State private var hasStart = false
    @State private var startTime = Date()
    @State private var loaded = false
    @FocusState private var focus: Field?

    private enum Field { case title, notes }

    private var item: PlanItem? { store.trip?.items[itemId] }

    var body: some View {
        FormSheet(title: "Edit", confirmDisabled: title.trimmingCharacters(in: .whitespaces).isEmpty, onConfirm: save) {
            if let item, let trip = store.trip {
                FormContextHeader(
                    symbol: item.kind.symbol, tint: item.kind.tint, title: item.title,
                    subtitle: [item.kind.label, trip.day(containing: item.id)?.date.displayText].compactMap { $0 }.joined(separator: " · "))
                SettingsCard(icon: "textformat", title: "Title", tint: item.kind.tint) {
                    TextField("", text: $title, prompt: tvPrompt("Title"))
                        .font(.tvBody)
                        .focused($focus, equals: .title)
                        .submitLabel(.done)
                        .tvField(focused: focus == .title)
                        .accessibilityLabel("Title")
                }
                timeCard(item, in: trip)
                SettingsCard(icon: "note.text", title: "Notes", tint: .tvKindPlan) {
                    TextField("", text: $notes, prompt: tvPrompt("Anything to remember: a table booked, what to order…"), axis: .vertical)
                        .font(.tvBody)
                        .lineLimit(3...8)
                        .focused($focus, equals: .notes)
                        .tvField(focused: focus == .notes)
                        .accessibilityLabel("Notes")
                }
            }
        }
        .onAppear(perform: load)
    }

    @ViewBuilder
    private func timeCard(_ item: PlanItem, in trip: EffectiveTrip) -> some View {
        if trip.isBookingFixed(item) {
            SettingsCard(icon: "lock.fill", title: "Time", pill: ("Fixed by booking", .tvAccentText, nil)) {
                FormNote(symbol: "info.circle", text: "The time comes from the booking, so it cannot be moved here.")
            }
        } else if trip.stayRole(of: item) != nil {
            SettingsCard(icon: "house.fill", title: "Time", tint: .tvKindStay, pill: ("No set time", .tvSecondary, nil)) {
                FormNote(symbol: "info.circle",
                         text: "A stay is a place, not an appointment. Drag it in the Days list to change where it comes in the day.")
            }
        } else if item.awaitsTime {
            SettingsCard(icon: "clock.badge.questionmark", title: "Time", tint: .tvAmber) {
                TimeNotSetPill(itemId: item.id)
                FormNote(symbol: "info.circle", text: "Set the time and its time zone once you know them.")
            }
        } else if case .flexible = item.timing {
            SettingsCard(icon: "clock", title: "Time") {
                FormToggle(title: "Fixed start time",
                           detail: hasStart ? nil : "Without one it follows the order of the day.", isOn: $hasStart.animation(.snappy))
                if hasStart {
                    FormRow(title: "Starts") {
                        DatePicker("Starts", selection: $startTime, displayedComponents: .hourAndMinute)
                            .labelsHidden().tint(Color.tvAccent)
                            .environment(\.locale, Locale(identifier: "en_US"))
                    }
                }
                SettingsDivider()
                FormStepper(title: "Length", value: $minutes, range: 0...720, step: 15, presets: [30, 60, 90, 120]) {
                    $0 == 0 ? "None" : durationText(minutes: $0)
                }
            }
        }
    }

    private func load() {
        guard !loaded, let item else { return }
        loaded = true
        title = item.title
        notes = item.notes ?? ""
        if case .flexible(let m, let preferred) = item.timing {
            minutes = m
            if let preferred {
                hasStart = true
                startTime = Calendar.current.date(bySettingHour: preferred.hour, minute: preferred.minute, second: 0, of: Date()) ?? Date()
            }
        }
    }

    private func save() {
        guard let item, let trip = store.trip else { return }
        var timing: Timing?
        if !trip.isBookingFixed(item), trip.stayRole(of: item) == nil, !item.awaitsTime, case .flexible = item.timing,
           let day = trip.day(containing: item.id) {
            var preferred: LocalTime?
            if hasStart {
                let c = Calendar.current.dateComponents([.hour, .minute], from: startTime)
                preferred = day.time(hour: c.hour ?? 9, minute: c.minute ?? 0)
            }
            timing = .flexible(minutes: minutes, preferredStart: preferred)
        }
        if store.updateItem(id: item.id, title: title, notes: notes, timing: timing) { dismiss() }
    }
}

// MARK: - Add

struct AddItemSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: AddTarget

    @State private var title = ""
    @State private var kind: ItemKind = .plan
    @State private var dayId = ""
    @State private var hasStart = false
    @State private var startTime = Date()
    @State private var minutes = 60
    @FocusState private var titleFocused: Bool

    var body: some View {
        FormSheet(title: "Add something", confirmTitle: "Add",
                  confirmDisabled: title.trimmingCharacters(in: .whitespaces).isEmpty, onConfirm: add) {
            SettingsCard(icon: kind.symbol, title: "What", tint: kind.tint) {
                FormField(label: "Title") {
                    TextField("", text: $title, prompt: tvPrompt(prompt))
                        .font(.tvBody)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .tvField(focused: titleFocused)
                        .accessibilityLabel("Title")
                }
                FormField(label: "Kind") {
                    ChoiceChips(options: ItemKind.addable.map { .init(value: $0, title: $0.label, symbol: $0.symbol, tint: $0.tint) },
                                selection: $kind)
                }
            }
            SettingsCard(icon: "calendar", title: "When") {
                FormRow(title: "Day", symbol: "calendar") {
                    Picker("Day", selection: $dayId) {
                        ForEach(store.trip?.days ?? []) { day in
                            Text(day.date.displayText + (day.city.isEmpty ? "" : " · " + day.city)).tag(day.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Color.tvAccentText)
                    .fixedSize()
                }
                SettingsDivider()
                FormToggle(title: "Fixed start time",
                           detail: hasStart ? nil : "Without one it follows the order of the day.",
                           symbol: "clock", isOn: $hasStart.animation(.snappy))
                if hasStart {
                    FormRow(title: "Starts", symbol: "clock.fill") {
                        DatePicker("Starts", selection: $startTime, displayedComponents: .hourAndMinute)
                            .labelsHidden().tint(Color.tvAccent)
                            .environment(\.locale, Locale(identifier: "en_US"))
                    }
                }
                SettingsDivider()
                FormStepper(title: "Length", value: $minutes, range: 0...720, step: 15, presets: [30, 60, 90, 120]) {
                    $0 == 0 ? "None" : durationText(minutes: $0)
                }
            }
        }
        .onAppear {
            dayId = target.dayId
            if let h = target.startHour, let m = target.startMinute {
                hasStart = true
                startTime = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
            }
        }
    }

    private var prompt: String {
        switch kind {
        case .activity: return "For example Museum visit"
        case .transport: return "For example Bus to the lake"
        case .note: return "For example Buy a travel card"
        default: return "For example Lunch near the station"
        }
    }

    private func add() {
        var hour: Int?, minute: Int?
        if hasStart {
            let c = Calendar.current.dateComponents([.hour, .minute], from: startTime)
            hour = c.hour; minute = c.minute
        }
        if store.addItem(title: title, kind: kind, dayId: dayId, startHour: hour, startMinute: minute, minutes: minutes) {
            dismiss()
        }
    }
}
