import SwiftUI
import TripCore

/// Manual booking entry. It builds a draft exactly like an extraction would, so the result goes
/// through the same Confirm and commit path.
struct ManualBookingForm: View {
    @Bindable var session: ImportSession
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable, Identifiable {
        case flight = "Flight", stay = "Stay", activity = "Activity", transport = "Transport"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .flight: return "airplane"
            case .stay: return "bed.double.fill"
            case .activity: return "ticket.fill"
            case .transport: return "tram.fill"
            }
        }
        var tint: Color {
            switch self {
            case .flight: return .tvKindFlight
            case .stay: return .tvKindStay
            case .activity: return .tvKindActivity
            case .transport: return .tvKindTransit
            }
        }
        var key: String {
            switch self {
            case .flight: return "flight"
            case .stay: return "stay"
            case .activity: return "activity"
            case .transport: return "transport"
            }
        }
    }

    @State private var kind: Kind = .flight
    @State private var text: [String: String] = [:]
    @State private var start = Date()
    @State private var end = Date()
    @State private var setTime = false
    @State private var setMeetTime = true
    @State private var setArrive = false
    @State private var collectTickets = false
    @State private var startZone = ""
    @State private var endZone = ""
    @State private var status = "confirmed"
    @State private var problem: String?
    @State private var seeded = false

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { text[key] ?? "" }, set: { text[key] = $0 })
    }

    @FocusState private var focus: String?

    var body: some View {
        FormSheet(title: "Add by hand", confirmTitle: "Add", onConfirm: add) {
            SettingsCard(icon: "square.grid.2x2", title: "Type") {
                ChoiceChips(options: Kind.allCases.map { .init(value: $0, title: $0.rawValue, symbol: $0.symbol, tint: $0.tint) },
                            selection: $kind)
            }
            switch kind {
            case .flight: flightSection
            case .stay: staySection
            case .activity: activitySection
            case .transport: transportSection
            }
            SettingsCard(icon: "checkmark.seal", title: "Booking") {
                field("reference", "Booking reference", prompt: "For example ABC123", optional: true, caps: .characters, code: true)
                FormRow(title: "Status", symbol: "circle.dashed") {
                    Picker("Status", selection: $status) {
                        ForEach(["confirmed", "waitlisted", "standby", "cancelled"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(Color.tvAccentText)
                }
            }
            if let problem { FormProblem(text: problem) }
        }
        .onAppear(perform: seedDates)
    }

    /// New values start on the trip's first day (when it has dates), at 9:00 and 11:00.
    private func seedDates() {
        guard !seeded else { return }
        seeded = true
        let day = session.hintStart.flatMap { start in
            Calendar.current.date(from: DateComponents(year: start.year, month: start.month, day: start.day))
        } ?? Date()
        self.start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        self.end = Calendar.current.date(bySettingHour: 11, minute: 0, second: 0, of: day) ?? day
    }

    // MARK: Sections

    private var flightSection: some View {
        Group {
            SettingsCard(icon: "airplane", title: "Flight", tint: .tvKindFlight) {
                HStack(alignment: .top, spacing: 10) {
                    field("number", "Flight number", prompt: "JL5", caps: .characters, code: true)
                    field("airline", "Airline", prompt: "Airline", optional: true)
                }
            }
            SettingsCard(icon: "airplane.departure", title: "From", tint: .tvKindFlight) {
                airportFields(code: "fromIata", city: "fromCity", codePrompt: "DEL", cityPrompt: "Delhi")
                dateRow("Departs", $start, zone: $startZone)
            }
            SettingsCard(icon: "airplane.arrival", title: "To", tint: .tvKindFlight) {
                airportFields(code: "toIata", city: "toCity", codePrompt: "HND", cityPrompt: "Tokyo")
                dateRow("Arrives", $end, zone: $endZone)
            }
            SettingsCard(icon: "suitcase.rolling", title: "Extras", pill: ("Optional", .tvSecondary, nil)) {
                HStack(alignment: .top, spacing: 10) {
                    field("seat", "Seat", prompt: "32K", caps: .characters, code: true)
                    field("cabin", "Cabin", prompt: "Economy")
                }
                field("baggage", "Baggage", prompt: "For example 2 × 23 kg")
            }
        }
    }

    private var staySection: some View {
        Group {
            SettingsCard(icon: "bed.double.fill", title: "Stay", tint: .tvKindStay) {
                field("name", "Name", prompt: "Hotel or apartment name")
                field("address", "Address", prompt: "As written on the booking", optional: true, multiline: true,
                      hint: "Used to put the stay on the map.")
            }
            SettingsCard(icon: "calendar", title: "Dates", tint: .tvKindStay) {
                dateRow("Check-in", $start, zone: $startZone)
                dateRow("Check-out", $end, zone: Binding(get: { endZone.isEmpty ? startZone : endZone }, set: { endZone = $0 }))
            }
            SettingsCard(icon: "person.2", title: "Extras", pill: ("Optional", .tvSecondary, nil)) {
                HStack(alignment: .top, spacing: 10) {
                    field("host", "Host", prompt: "Host name")
                    field("guests", "Guests", prompt: "2", number: true).frame(maxWidth: 110)
                }
            }
        }
    }

    private var activitySection: some View {
        Group {
            SettingsCard(icon: "ticket.fill", title: "Activity", tint: .tvKindActivity) {
                field("name", "Name", prompt: "For example Cooking class")
                field("meetingPlace", "Meeting place", prompt: "Address or landmark", optional: true)
            }
            SettingsCard(icon: "calendar", title: "When", tint: .tvKindActivity) {
                dateRow("Meet at", $start, withTime: setMeetTime, zone: $startZone)
                FormToggle(title: "I know the meeting time", isOn: $setMeetTime.animation(.snappy))
            }
            SettingsCard(icon: "person.2", title: "Extras", pill: ("Optional", .tvSecondary, nil)) {
                field("redemption", "How to redeem", prompt: "For example Show the QR code")
                field("participants", "Participants", prompt: "2", number: true)
            }
        }
    }

    private var transportSection: some View {
        Group {
            SettingsCard(icon: "tram.fill", title: "Journey", tint: .tvKindTransit) {
                field("mode", "Kind", prompt: "For example Shinkansen")
                HStack(alignment: .top, spacing: 10) {
                    field("from", "From station", prompt: "Shinjuku")
                    field("to", "To station", prompt: "Kawaguchiko")
                }
            }
            SettingsCard(icon: "calendar", title: "When", tint: .tvKindTransit) {
                dateRow("Departs", $start, withTime: setTime, zone: $startZone)
                FormToggle(title: "I know the departure time", isOn: $setTime.animation(.snappy))
                if setTime {
                    SettingsDivider()
                    if setArrive {
                        dateRow("Arrives", $end, zone: Binding(get: { endZone.isEmpty ? startZone : endZone }, set: { endZone = $0 }))
                    }
                    FormToggle(title: "I know the arrival time", isOn: Binding(
                        get: { setArrive },
                        set: { on in
                            // The arrival starts two hours after the departure, never before it.
                            if on, end <= start { end = start.addingTimeInterval(2 * 3600) }
                            withAnimation(.snappy) { setArrive = on }
                        }))
                }
            }
            SettingsCard(icon: "ticket", title: "Train and seat", pill: ("Optional", .tvSecondary, nil)) {
                HStack(alignment: .top, spacing: 10) {
                    field("name", "Service", prompt: "Fuji Excursion")
                    field("trainNumber", "Train", prompt: "Fuji Excursion 7")
                }
                HStack(alignment: .top, spacing: 10) {
                    field("car", "Car", prompt: "3", caps: .characters, code: true)
                    field("seat", "Seat", prompt: "5A", caps: .characters, code: true)
                    field("platform", "Platform", prompt: "9", caps: .characters, code: true)
                }
                FormToggle(title: "Collect or exchange tickets first", isOn: $collectTickets)
                Text(collectTickets
                     ? "\(JourneyRules.ticketCollectionMinutes) more minutes are kept before the train for the ticket machine or office."
                     : "Turn on when the voucher has to be exchanged at a ticket machine or office before the gates.")
                    .tvSecondaryText().fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func airportFields(code: String, city: String, codePrompt: String, cityPrompt: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            field(code, "Airport code", prompt: codePrompt, caps: .characters, code: true).frame(maxWidth: 130)
            field(city, "City", prompt: cityPrompt, optional: true)
        }
    }

    /// A labelled text field in the input well. Return moves to the next field of the form.
    private func field(_ key: String, _ label: String, prompt: String, optional: Bool = false,
                       caps: TextInputAutocapitalization = .sentences, code: Bool = false, number: Bool = false,
                       multiline: Bool = false, hint: String? = nil) -> some View {
        FormField(label: label, hint: hint, optional: optional) {
            TextField("", text: binding(key), prompt: tvPrompt(prompt), axis: multiline ? .vertical : .horizontal)
                .font(code ? .system(.body, design: .monospaced) : .tvBody)
                .lineLimit(multiline ? 1...4 : 1...1)
                .textInputAutocapitalization(caps)
                .autocorrectionDisabled(code || number)
                .keyboardType(number ? .numberPad : .default)
                .focused($focus, equals: key)
                .submitLabel(nextKey(after: key) == nil ? .done : .next)
                .onSubmit { focus = nextKey(after: key) }
                .tvField(focused: focus == key)
                .accessibilityLabel(label)
        }
    }

    /// The order Return walks through the fields of the current type.
    private var order: [String] {
        switch kind {
        case .flight: return ["number", "airline", "fromIata", "fromCity", "toIata", "toCity", "seat", "cabin", "baggage", "reference"]
        case .stay: return ["name", "address", "host", "guests", "reference"]
        case .activity: return ["name", "meetingPlace", "redemption", "participants", "reference"]
        case .transport: return ["mode", "from", "to", "name", "trainNumber", "car", "seat", "platform", "reference"]
        }
    }

    private func nextKey(after key: String) -> String? {
        guard let index = order.firstIndex(of: key), index + 1 < order.count else { return nil }
        return order[index + 1]
    }

    /// A date (and time) with its own time zone chip beside it, as on the Confirm screen.
    private func dateRow(_ label: String, _ selection: Binding<Date>, withTime: Bool = true, zone: Binding<String>) -> some View {
        FormField(label: label, hint: withTime ? nil : "Time not set yet. It goes on that day without a time, and you can set it later from the map.") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    TripDateTimePicker(label: label, selection: selection, withTime: withTime)
                    ZoneChip(zone: zone, automaticLabel: "Auto zone").fixedSize()
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    TripDateTimePicker(label: label, selection: selection, withTime: withTime)
                    ZoneChip(zone: zone, automaticLabel: "Auto zone").fixedSize()
                }
            }
        }
    }

    // MARK: Build

    private func stamp(_ date: Date, withTime: Bool = true) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = CalendarDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1)?.description ?? ""
        return withTime ? DraftTime.format(date: CalendarDate(day) ?? CalendarDate(year: 2026, month: 1, day: 1)!, hour: c.hour ?? 0, minute: c.minute ?? 0) : day
    }

    private func add() {
        let kindKey = kind.key
        func field(_ key: String, _ value: String) -> (String, WrappedField)? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : (key, WrappedField(value: .string(trimmed), review: false))
        }
        func when(_ key: String, _ date: Date, zone: String, withTime: Bool = true) -> (String, WrappedField) {
            let z = zone.isEmpty ? nil : zone
            let value: FieldValue = withTime ? .dateTime(local: stamp(date).replacingOccurrences(of: " ", with: "T"), zone: z) : .date(stamp(date, withTime: false))
            return (key, WrappedField(value: value, review: false))
        }
        var pairs: [(String, WrappedField)?] = []
        for key in ["reference", "airline", "number", "fromIata", "fromCity", "toIata", "toCity", "seat", "cabin", "baggage",
                    "name", "address", "host", "guests", "meetingPlace", "redemption", "participants", "mode", "from", "to",
                    "trainNumber", "car", "platform"] {
            pairs.append(field(key, text[key] ?? ""))
        }
        pairs.append(field("status", status))
        switch kind {
        case .flight:
            pairs.append(when("scheduledDepart", start, zone: startZone))
            pairs.append(when("scheduledArrive", end, zone: endZone))
        case .stay:
            pairs.append(when("checkIn", start, zone: startZone))
            pairs.append(when("checkOut", end, zone: endZone.isEmpty ? startZone : endZone))
        case .activity:
            pairs.append(when("meetAt", start, zone: startZone, withTime: setMeetTime))
        case .transport:
            pairs.append(when("depart", start, zone: startZone, withTime: setTime))
            if setTime && setArrive {
                pairs.append(when("arrive", end, zone: endZone.isEmpty ? startZone : endZone))
            }
            if collectTickets {
                pairs.append(("ticketCollection", WrappedField(
                    value: .string("Collect or exchange the tickets at a ticket machine or office before the gates."), review: false)))
            }
        }
        var fields: [String: WrappedField] = [:]
        for case let (key, value)? in pairs { fields[key] = value }
        let draft = DraftFactory.makeDraft(
            from: ExtractedBooking(type: kindKey, matchId: nil, mergeKey: "", fields: fields), sourceDocId: nil, existing: [:])
        for index in draft.fields.indices { draft.fields[index].flagged = false }
        let startAutomatic = startZone.isEmpty
        let endAutomatic = kind == .flight && endZone.isEmpty
        // Guess an automatic zone from the trip's flights and the flights read in this import too.
        DraftFactory.resolveZones(session.drafts + [draft], existing: Array(session.existingBookings.values), homeZone: session.homeZone)
        draft.zoneAssumed = startAutomatic || endAutomatic
        let issues = BookingBuilder.problems(draft, existing: nil, homeZone: session.homeZone)
        if let first = issues.first {
            problem = first
            return
        }
        session.addManual(draft)
        dismiss()
    }
}
