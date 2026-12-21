import SwiftUI
import TripCore

extension Text {
    /// A 12-hour time with the clock in `big` numerals and a smaller AM/PM beside it:
    /// "8:50" and "PM". `text` is a `timeText` such as "8:50 PM"; text with no AM/PM (a dash,
    /// "Next") is shown whole in `big`.
    static func clock(_ text: String, big: Font, small: Font) -> Text {
        let parts = LocalTime.splitMeridiem(text)
        guard let meridiem = parts.meridiem else { return Text(text).font(big) }
        return Text(parts.clock).font(big) + Text(" ").font(small) + Text(meridiem).font(small)
    }
}
