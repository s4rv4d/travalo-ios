import SwiftUI
import TripCore

/// Wall-clock values (`YYYY-MM-DD` or `YYYY-MM-DD HH:MM`) as `Date`s in a fixed UTC calendar, so a picker
/// shows exactly the digits that are stored whatever the phone's own time zone is.
enum WallClock {
    static let zone = TimeZone(secondsFromGMT: 0)!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }()

    static func date(from text: String) -> Date? {
        guard let parsed = DraftTime.parse(text) else { return nil }
        return date(day: parsed.date, hour: parsed.hour ?? 0, minute: parsed.minute ?? 0)
    }

    static func date(day: CalendarDate, hour: Int, minute: Int) -> Date? {
        calendar.date(from: DateComponents(
            timeZone: zone, year: day.year, month: day.month, day: day.day, hour: hour, minute: minute))
    }

    static func text(from date: Date, withTime: Bool) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = CalendarDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1) ?? CalendarDate(year: 2026, month: 1, day: 1)!
        return withTime ? DraftTime.format(date: day, hour: c.hour ?? 0, minute: c.minute ?? 0) : day.description
    }
}

/// Native date (and time) picker over the draft's text value. An empty value shows an "Add" button
/// that reveals the picker.
struct WallClockPicker: View {
    let label: String
    @Binding var text: String
    var required = false
    var flagged = false
    /// Where a newly added value starts: this day (or today), at the given time.
    var defaultDay: CalendarDate?
    var defaultTime: (hour: Int, minute: Int) = (9, 0)
    /// The zone this date and time are read in, shown as a chip after them that opens the zone
    /// list. Nil hides the chip.
    var zone: Binding<String>?
    /// The zone was guessed (the document printed none): the chip is drawn as a warning.
    var zoneFlagged = false
    /// Called after a zone is picked from the chip.
    var onZonePick: () -> Void = {}

    private var parsed: ParsedDateTime? { DraftTime.parse(text) }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Group {
            if let parsed {
                // Date, time and zone on one line when they fit (the zone shortened to its
                // abbreviation if need be), else the zone under them.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        dateAndTime(parsed)
                        zoneChip(parsed)
                        Spacer(minLength: 0)
                        trailingButtons(parsed)
                    }
                    HStack(spacing: 4) {
                        dateAndTime(parsed)
                        zoneChip(parsed, compact: true)
                        trailingButtons(parsed)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            dateAndTime(parsed)
                            Spacer(minLength: 0)
                            trailingButtons(parsed)
                        }
                        zoneChip(parsed)
                    }
                }
            } else if isEmpty {
                Button { addValue() } label: {
                    Label("Add", systemImage: "plus.circle.fill").font(.tvBody)
                }
                .foregroundStyle(Color.tvAccentText)
                .accessibilityLabel("Add \(label)")
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Something that is not a date: keep it editable so it can be corrected.
                HStack {
                    TextField("2026-11-21 11:55", text: $text).font(.tvBody).autocorrectionDisabled()
                    Button("Pick a date") { addValue() }.font(.tvCaption).foregroundStyle(Color.tvAccentText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvField(flagged: flagged, vertical: parsed == nil ? 11 : 5, horizontal: parsed == nil ? 12 : 8)
    }

    private func dateAndTime(_ parsed: ParsedDateTime) -> some View {
        TripDateTimePicker(label: label, selection: dateBinding(withTime: parsed.hour != nil), withTime: parsed.hour != nil)
            .environment(\.calendar, WallClock.calendar)
            .environment(\.timeZone, WallClock.zone)
    }

    @ViewBuilder
    private func zoneChip(_ parsed: ParsedDateTime, compact: Bool = false) -> some View {
        if let zone {
            ZoneChip(zone: zone, flagged: zoneFlagged, date: instant(parsed, zone: zone.wrappedValue), onPick: onZonePick, compact: compact)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func trailingButtons(_ parsed: ParsedDateTime) -> some View {
        if parsed.hour == nil {
            Button("Add time") { setTime(parsed) }
                .font(.tvCaption).foregroundStyle(Color.tvAccentText)
                .fixedSize()
        }
        if !required {
            Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                .foregroundStyle(Color.tvSecondary)
                .accessibilityLabel("Remove \(label)")
        }
    }

    /// The moment the value names in `zone`, for the zone's abbreviation on that date.
    private func instant(_ parsed: ParsedDateTime, zone: String) -> Date {
        LocalTime(day: parsed.date, hour: parsed.hour ?? 12, minute: parsed.minute ?? 0, zone: zone)?.instant ?? Date()
    }

    private func dateBinding(withTime: Bool) -> Binding<Date> {
        Binding(
            get: { WallClock.date(from: text) ?? Date() },
            set: { text = WallClock.text(from: $0, withTime: withTime) })
    }

    private func setTime(_ parsed: ParsedDateTime) {
        text = DraftTime.format(date: parsed.date, hour: defaultTime.hour, minute: defaultTime.minute)
    }

    private func addValue() {
        let day = defaultDay ?? Self.today
        text = DraftTime.format(date: day, hour: defaultTime.hour, minute: defaultTime.minute)
    }

    private static var today: CalendarDate {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return CalendarDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1) ?? CalendarDate(year: 2026, month: 1, day: 1)!
    }
}
