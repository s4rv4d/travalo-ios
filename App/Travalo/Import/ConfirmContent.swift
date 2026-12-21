import SwiftUI
import TripCore

/// The Confirm screen body: one card per extracted booking with editable rows, then itinerary days.
/// Nothing is saved until the host's commit button is pressed.
struct ConfirmContent: View {
    @Bindable var session: ImportSession

    var body: some View {
        let busy = session.docs.filter(\.isBeingRead)
        VStack(alignment: .leading, spacing: 16) {
            if !busy.isEmpty {
                Text("Reading").tvOverline()
                ForEach(busy) { doc in ReadingDraftSkeleton(title: doc.title) }
            }
            if session.drafts.isEmpty && session.dayDrafts.isEmpty && busy.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.largeTitle).foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
                    Text("Nothing to confirm yet").font(.tvHeadline)
                    Text("Go back to add a document or a booking by hand.")
                        .tvSecondaryText().multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .card()
            }

            ForEach(session.warnings, id: \.message) { warning in
                Label {
                    Text(warning.code == "no_text_to_verify"
                         ? "Nothing in this document could be cross-checked, so every value is marked \"check this\". Compare each one with the original before you continue."
                         : warning.message)
                        .font(.tvCaption)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.tvWarning)
                }
                .foregroundStyle(Color.tvText)
                .card(fill: .tvCard, border: .tvWarning.opacity(0.5))
            }

            if !session.drafts.isEmpty {
                Text("Bookings").tvOverline()
                let folded = session.foldedItems
                ForEach(session.drafts) { draft in
                    BookingDraftCard(
                        session: session, draft: draft,
                        parts: session.dayDrafts.flatMap { day in
                            day.items.filter { folded[$0.id] == draft.id }.map { (day.date, $0) }
                        })
                }
            }

            if !session.dayDrafts.isEmpty {
                Text("Itinerary days found").tvOverline()
                let folded = session.foldedItems
                ForEach($session.dayDrafts) { $day in
                    if !day.items.isEmpty && day.items.allSatisfy({ folded[$0.id] != nil }) {
                        EmptyView()
                    } else {
                        DayDraftCard(day: $day, hidden: Set(folded.keys))
                    }
                }
            }
        }
    }
}

struct BookingDraftCard: View {
    @Bindable var session: ImportSession
    @Bindable var draft: DraftBooking
    /// Itinerary lines that describe this booking, shown as its steps.
    var parts: [(date: CalendarDate, item: DraftDayItem)] = []
    /// Checking a booking already in the trip: no "Updates a booking you have" pill, and
    /// discarding is the same "Discard".
    var checkingTripBooking = false

    private var existing: Booking? { draft.existingId.flatMap { session.existingBookings[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                KindBadge(symbol: draft.kind.symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.title).font(.tvHeadline).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Text(draft.kind.label).tvSecondaryText()
                        if draft.existingId != nil && !checkingTripBooking { Pill(text: "Updates a booking you have", color: .tvAccentText, icon: "arrow.triangle.2.circlepath") }
                        if draft.isDuplicate { Pill(text: "Possible duplicate", color: .tvWarning, icon: "doc.on.doc") }
                    }
                }
                Spacer(minLength: 0)
                Button(draft.accepted ? "Discard" : "Restore") { draft.accepted.toggle() }
                    .buttonStyle(.tvSecondaryCompact)
                    .accessibilityLabel(draft.accepted ? "Discard \(draft.title)" : "Restore \(draft.title)")
            }

            if draft.accepted {
                if draft.checkCount > 0 {
                    Label("\(draft.checkCount) to check", systemImage: "exclamationmark.circle.fill")
                        .font(.tvCaption).foregroundStyle(Color.tvWarning)
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.tvWarning.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.tvWarning.opacity(0.4), lineWidth: 1) }
                }
                let primary = draft.fields.indices
                    .filter { draft.fields[$0].sortRank != 2 || !draft.fields[$0].text.isEmpty || draft.fields[$0].needsCheck }
                    .sorted { (draft.fields[$0].sortRank, $0) < (draft.fields[$1].sortRank, $1) }
                let empty = draft.fields.indices.filter { !primary.contains($0) }
                fieldRows(primary)
                if !empty.isEmpty {
                    DisclosureGroup("\(empty.count) more optional fields") {
                        fieldRows(empty).padding(.top, 10)
                    }
                    .font(.tvCaption).tint(Color.tvAccentText)
                }
                if draft.placeQuery != nil { DraftPlaceSection(draft: draft) }
                if draft.kind == .transport { DraftStationSection(session: session, draft: draft) }
                if !parts.isEmpty { partsSection }
                let issues = session.problems(for: draft)
                ForEach(issues, id: \.self) { issue in
                    Label(issue, systemImage: "xmark.octagon.fill").font(.tvCaption).foregroundStyle(Color.tvWarning)
                }
            } else {
                Text(checkingTripBooking ? "This booking will be removed from your trip when you save."
                     : (draft.isDuplicate && draft.duplicateOf != nil ? "Already in your trip, so it will not be added again."
                        : "This booking will not be added.")).tvSecondaryText()
            }
        }
        .card(fill: draft.accepted ? .tvCard : .tvPage, border: .tvBorder, dashed: !draft.accepted, padding: 16)
        .opacity(draft.accepted ? 1 : 0.7)
    }

    /// A labelled group of field rows; a row of two shares a line.
    private struct FieldGroup { let title: String; let rows: [[String]] }

    /// Which fields belong together, per kind. Two keys in a row sit side by side.
    private var layout: [FieldGroup] {
        switch draft.kind {
        case .flight:
            return [
                FieldGroup(title: "From", rows: [["fromIata", "fromCity"], ["fromTerminal"], ["scheduledDepart"]]),
                FieldGroup(title: "To", rows: [["toIata", "toCity"], ["toTerminal"], ["scheduledArrive"]]),
                FieldGroup(title: "Flight", rows: [["airline", "number"], ["seat", "cabin"], ["baggage"], ["reference", "status"]]),
            ]
        case .stay:
            return [
                FieldGroup(title: "Stay", rows: [["name"], ["listingTitle"], ["provider"], ["address"], ["addressJapanese"]]),
                FieldGroup(title: "Dates", rows: [["checkIn"], ["checkOut"]]),
                FieldGroup(title: "Booking", rows: [["host", "guests"], ["reference", "status"]]),
            ]
        case .activity:
            return [
                FieldGroup(title: "Activity", rows: [["name"], ["provider"]]),
                FieldGroup(title: "When", rows: [["meetAt"], ["endsAt"]]),
                FieldGroup(title: "Where", rows: [["meetingPlace"], ["address"]]),
                FieldGroup(title: "Booking", rows: [["redemption"], ["participants", "status"], ["reference"]]),
            ]
        case .transport:
            return [
                FieldGroup(title: "Journey", rows: [["mode", "name"], ["from", "to"]]),
                FieldGroup(title: "When", rows: [["depart"], ["arrive"]]),
                FieldGroup(title: "On board", rows: [["trainNumber"], ["car", "seat"], ["platform"]]),
                FieldGroup(title: "Booking", rows: [["ticketCollection"], ["reference", "status"]]),
            ]
        case .other:
            return [FieldGroup(title: "", rows: [["name"], ["provider"], ["reference"]])]
        }
    }

    /// The given fields laid out in the kind's groups: a thin divider and a small heading between
    /// groups, two related values on one line. Fields the layout does not know go last.
    @ViewBuilder
    private func fieldRows(_ indices: [Int]) -> some View {
        let byKey = Dictionary(uniqueKeysWithValues: indices.map { (draft.fields[$0].spec.key, $0) })
        let known = Set(layout.flatMap { $0.rows.flatMap { $0 } })
        let extra = indices.filter { !known.contains(draft.fields[$0].spec.key) }
        let groups: [(title: String, rows: [[Int]])] = layout.map { group in
            (group.title, group.rows.map { $0.compactMap { byKey[$0] } }.filter { !$0.isEmpty })
        }.filter { !$0.rows.isEmpty }
            + (extra.isEmpty ? [] : [(layout.count > 1 ? "More" : "", extra.map { [$0] })])
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(groups.enumerated()), id: \.offset) { offset, group in
                if offset > 0 { Divider().overlay(Color.tvBorder) }
                if !group.title.isEmpty {
                    HStack(spacing: 6) {
                        Text(group.title).font(.system(.footnote).weight(.semibold)).foregroundStyle(Color.tvText)
                        if group.rows.joined().contains(where: { draft.fields[$0].needsCheck }) {
                            Image(systemName: "exclamationmark.circle.fill").imageScale(.small).foregroundStyle(Color.tvWarning)
                                .accessibilityLabel("Has values to check")
                        }
                    }
                    .accessibilityAddTraits(.isHeader)
                }
                let titled = !group.title.isEmpty
                ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                    if row.count == 2, !row.contains(where: { draft.fields[$0].needsCheck }) {
                        HStack(alignment: .top, spacing: 10) { fieldRow(row[0], inGroup: titled); fieldRow(row[1], inGroup: titled) }
                    } else {
                        // A flagged value takes the full width, for its pill, "Looks right" and reason.
                        ForEach(row, id: \.self) { fieldRow($0, inGroup: titled) }
                    }
                }
            }
        }
    }

    private var partsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Part of this booking").tvOverline()
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(displayClock(part.item.time)).tvTimeStyle(.subheadline).frame(minWidth: 48, alignment: .leading)
                    Text(part.item.title).font(.tvBody)
                    Spacer(minLength: 0)
                }
            }
            Text("Kept as steps on the booking, not as separate plans.").tvSecondaryText()
        }
    }

    /// A field; a date and time carries its own time zone chip (departure and arrival each
    /// show and edit theirs).
    /// Labels shown under a group heading, without the words the heading already says
    /// ("From" › "Airport code", not "From (airport code)"). VoiceOver keeps the full label.
    private static let shortLabels: [String: String] = [
        "fromIata": "Airport code", "toIata": "Airport code",
        "fromCity": "City", "toCity": "City",
        "fromTerminal": "Terminal", "toTerminal": "Terminal",
        "reference": "Reference",
    ]

    private func fieldRow(_ index: Int, inGroup: Bool) -> some View {
        let key = draft.fields[index].spec.key
        return FieldRow(
            field: $draft.fields[index], shownLabel: inGroup ? Self.shortLabels[key] : nil, defaultDay: session.hintStart,
            zone: Binding(get: { draft.zone(forField: key) }, set: { draft.setZone($0, forField: key) }),
            onZonePick: { draft.zonePicked(forField: key) },
            mayLackTime: DraftFactory.startKey(draft.kind) == key && (draft.kind == .transport || draft.kind == .activity))
    }
}

/// "On the map": the place Apple's search found for a stay's address or an activity's meeting
/// place, with a small map, and "Wrong place? Search again" to fix it.
private struct DraftPlaceSection: View {
    @Bindable var draft: DraftBooking
    @State private var searching = false
    @State private var showSearch = false

    private var inJapan: Bool { PlaceLookup.isJapan(zone: draft.startZone) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(draft.kind == .stay ? "Where it is" : "Meeting place on the map").tvOverline()
            if let match = draft.placeMatch {
                MapSnippet(coordinate: match.coordinate, title: match.name, isApproximate: match.isApproximate, height: 120)
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.name).font(.tvBody)
                    if let address = match.formattedAddress { Text(address).tvSecondaryText() }
                }
                if match.isApproximate {
                    ApproximatePill()
                    Text("The address names only the area, so the pin is roughly right. Search again with the full address if you have it.")
                        .tvSecondaryText()
                }
            } else if searching {
                HStack(spacing: 8) { ProgressView(); Text("Finding it on the map…").tvSecondaryText() }
            } else if draft.placeLookupQuery != nil {
                Label("Not found on the map. Search for it, or carry on and it will be looked up again later.",
                      systemImage: "mappin.slash")
                    .font(.tvCaption).foregroundStyle(Color.tvSecondary)
            }
            Button(draft.placeMatch == nil ? "Search for the place" : "Wrong place? Search again") { showSearch = true }
                .font(.tvCaption).foregroundStyle(Color.tvAccentText)
        }
        .task(id: draft.placeQueryKey) { await lookUp() }
        .sheet(isPresented: $showSearch) {
            PlaceSearchSheet(initialQuery: searchText, inJapan: inJapan) { match in
                var picked = match
                picked.pickedByPerson = true
                draft.placeMatch = picked
                draft.placePickedByPerson = true
            }
        }
    }

    private var searchText: String {
        guard let query = draft.placeQuery else { return "" }
        return query.address ?? query.name
    }

    private func lookUp() async {
        let key = draft.placeQueryKey
        guard !draft.placePickedByPerson, let query = draft.placeQuery, draft.placeLookupQuery != key else { return }
        // Wait for typing to settle.
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        searching = true
        let match = await PlaceLookup.lookUp(
            address: query.address, addressJapanese: query.addressJapanese, name: query.name, city: nil,
            inJapan: inJapan, nameIsSearchable: query.searchableName)
        searching = false
        guard !Task.isCancelled, !draft.placePickedByPerson else { return }
        draft.placeMatch = match
        draft.placeLookupQuery = key
    }
}

private struct FieldRow: View {
    @Binding var field: DraftField
    /// A shorter label for display inside a group; nil shows the field's own label.
    var shownLabel: String? = nil
    var defaultDay: CalendarDate?
    /// The zone a date-time is read in, shown as a chip beside it.
    var zone: Binding<String>?
    var onZonePick: () -> Void = {}
    /// A start time that may be left out (a train booked later): a date alone gets a note,
    /// not a problem.
    var mayLackTime = false

    private var defaultTime: (hour: Int, minute: Int) {
        switch field.spec.key {
        case "checkIn": return (15, 0)
        case "checkOut": return (11, 0)
        default: return (9, 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(shownLabel ?? field.spec.label).tvOverline().fixedSize()
                        .accessibilityLabel(field.spec.label)
                    checkPill
                    Spacer(minLength: 0)
                    looksRight
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(shownLabel ?? field.spec.label).tvOverline().fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(field.spec.label)
                    HStack(spacing: 8) { checkPill; Spacer(minLength: 0); looksRight }
                }
            }
            if field.spec.format == .dateTime {
                WallClockPicker(
                    label: field.spec.label, text: $field.text, required: field.spec.required,
                    flagged: field.needsCheck, defaultDay: defaultDay, defaultTime: defaultTime,
                    zone: zone, zoneFlagged: field.zoneNeedsCheck, onZonePick: onZonePick)
                    .onChange(of: field.text) { _, _ in field.checked = true }
                if mayLackTime && field.isDateWithoutTime {
                    Label("Time not set yet. It goes on that day without a time, and you can set it later from the map.",
                          systemImage: "clock.badge.questionmark")
                        .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                TextField("", text: $field.text, prompt: tvPrompt(placeholder))
                    .font(.tvBody)
                    .textInputAutocapitalization(field.spec.format == .text ? .sentences : .never)
                    .autocorrectionDisabled(field.spec.format != .text)
                    .keyboardType(field.spec.format == .integer ? .numberPad : .default)
                    .submitLabel(.done)
                    .tvField(flagged: field.needsCheck)
                    .onChange(of: field.text) { _, _ in field.checked = true }
                    .accessibilityLabel(field.spec.label)
            }
            if let reason = field.reasonText, reason != ReviewReasonText.text(for: nil) {
                Text(reason).font(.tvCaption).foregroundStyle(Color.tvWarning).fixedSize(horizontal: false, vertical: true)
            }
            if let snippet = field.snippet?.nonEmpty {
                Text("In the document: \u{201C}\(snippet)\u{201D}")
                    .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = field.note {
                Text(note).font(.tvCaption).foregroundStyle(Color.tvWarning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var checkPill: some View {
        if field.needsCheck {
            Pill(text: field.text.trimmingCharacters(in: .whitespaces).isEmpty ? "Needed" : "Check this",
                 color: .tvWarning, icon: "exclamationmark.circle.fill")
        }
    }

    @ViewBuilder
    private var looksRight: some View {
        if field.needsCheck && !field.text.trimmingCharacters(in: .whitespaces).isEmpty {
            Button("Looks right") { field.checked = true }
                .font(.tvCaption).foregroundStyle(Color.tvAccentText)
        }
    }

    private var placeholder: String {
        switch field.spec.format {
        case .dateTime: return "Date and time"
        case .integer: return "Number"
        case .status: return "confirmed"
        default: return field.spec.required ? "Required" : "Optional"
        }
    }
}

private struct DayDraftCard: View {
    @Binding var day: DraftDay
    /// Lines shown under a booking instead.
    var hidden: Set<UUID> = []

    private var allIncluded: Bool { day.items.allSatisfy(\.include) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.date.displayText).font(.tvHeadline)
                    if !day.city.isEmpty { Text(day.city).tvSecondaryText() }
                }
                Spacer()
                Toggle("Include \(day.date.displayText)", isOn: Binding(
                    get: { allIncluded },
                    set: { on in for i in day.items.indices { day.items[i].include = on } }))
                    .labelsHidden()
            }
            ForEach($day.items) { $item in
                if !hidden.contains(item.id) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if !item.time.isEmpty { Text(displayClock(item.time)).tvTimeStyle(.subheadline) }
                            Text(item.title).font(.tvBody)
                            if item.flagged { Pill(text: "Check this", color: .tvWarning) }
                        }
                        if item.flagged {
                            Text(ReviewReasonText.text(for: item.reason)).font(.tvCaption).foregroundStyle(Color.tvWarning)
                        }
                        if !item.place.isEmpty { Text(item.place).tvSecondaryText() }
                        if let snippet = item.snippet?.nonEmpty {
                            Text("In the document: \u{201C}\(snippet)\u{201D}").font(.tvCaption).foregroundStyle(Color.tvSecondary).italic()
                        }
                    }
                    Spacer(minLength: 0)
                    Toggle("Include \(item.title)", isOn: $item.include).labelsHidden()
                }
                }
            }
        }
        .card()
    }
}

extension ImportSession.SourceDoc {
    /// Still being opened, waiting its turn, or being read.
    var isBeingRead: Bool {
        switch state {
        case .preparing, .waiting, .reading: return true
        case .read, .attention: return false
        }
    }
}

/// A booking card's shape, shimmering, while its document is read.
private struct ReadingDraftSkeleton: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PulsingDot(size: 5)
                Text(title).font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(1)
            }
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.tvRaised).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonBar(width: 180, height: 14)
                    SkeletonBar(width: 90, height: 10)
                }
                Spacer(minLength: 0)
            }
            ForEach(0..<3, id: \.self) { index in
                HStack {
                    SkeletonBar(width: 70, height: 10)
                    Spacer()
                    SkeletonBar(width: index == 1 ? 90 : 130, height: 10)
                }
            }
        }
        .card()
        .skeleton()
    }
}
