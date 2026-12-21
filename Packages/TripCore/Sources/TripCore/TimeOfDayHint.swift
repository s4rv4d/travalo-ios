import Foundation

/// A time of day that the words of a plan's title (or note) point to: "Evening Namba /
/// Dotonbori" belongs in the evening, "Lunch at ..." around noon. An untimed flexible plan with
/// such a hint is not scheduled before that time (see `schedule`). Pure and derived on the fly,
/// so trips stored before this existed get it too and nothing is written.
public struct TimeOfDayHint: Sendable, Hashable {
    public enum Period: String, Sendable, Hashable { case morning, lunch, afternoon, evening, night }

    public var period: Period
    /// Preferred start, in minutes after local midnight.
    public var minutesFromMidnight: Int

    public var hour: Int { minutesFromMidnight / 60 }
    public var minute: Int { minutesFromMidnight % 60 }

    private static let eveningWords: Set<String> = [
        "evening", "sunset", "dinner", "nightlife", "izakaya", "bar", "bars", "illumination", "illuminations",
    ]
    private static let morningWords: Set<String> = ["breakfast", "morning", "sunrise"]

    /// The hint for a title and an optional note. The title is read first; the note only when
    /// the title says nothing. Whole words only, case-insensitive ("Nightingale" and "Barbecue"
    /// give nothing). Within a text the first hinting word wins ("Lunch then dinner" is lunch);
    /// "early" counts only when no other word hints.
    public static func hint(title: String, notes: String? = nil) -> TimeOfDayHint? {
        if let found = scan(title) { return found }
        if let notes, let found = scan(notes) { return found }
        return nil
    }

    /// The hint for an item that is an untimed, flexible, free-standing plan; nil for anything
    /// else (timed, booked, stay steps, rides, flights, plans whose time is not set).
    public static func hint(for item: PlanItem) -> TimeOfDayHint? {
        guard item.bookingId == nil, item.stayRole == nil, !item.awaitsTime,
              item.kind != .transport, item.kind != .flight,
              case .flexible(_, nil) = item.timing else { return nil }
        return hint(title: item.title, notes: item.notes)
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    private static func scan(_ text: String) -> TimeOfDayHint? {
        let tokens = words(text)
        for (index, word) in tokens.enumerated() {
            if eveningWords.contains(word) { return TimeOfDayHint(period: .evening, minutesFromMidnight: 18 * 60) }
            if word == "night" {
                let isView = index + 1 < tokens.count && tokens[index + 1] == "view"
                return isView
                    ? TimeOfDayHint(period: .evening, minutesFromMidnight: 18 * 60)
                    : TimeOfDayHint(period: .night, minutesFromMidnight: 19 * 60 + 30)
            }
            if word == "lunch" { return TimeOfDayHint(period: .lunch, minutesFromMidnight: 12 * 60) }
            if morningWords.contains(word) { return TimeOfDayHint(period: .morning, minutesFromMidnight: 8 * 60 + 30) }
            if word == "afternoon" { return TimeOfDayHint(period: .afternoon, minutesFromMidnight: 14 * 60) }
        }
        if tokens.contains("early") { return TimeOfDayHint(period: .morning, minutesFromMidnight: 8 * 60) }
        return nil
    }
}
