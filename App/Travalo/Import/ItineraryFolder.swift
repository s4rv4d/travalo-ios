import Foundation
import TripCore

/// Decides which extracted itinerary lines describe a booking itself (meet, depart, land, arrive
/// back, a stay's check-in or check-out) so they are kept as that booking's steps and not added
/// as separate plan items. Used by both the Confirm screen and the commit, so what is shown is
/// what is saved. (The untimed ride from the airport folds later, into the stay's "Go to"
/// journey: `Edits.foldItineraryLines`.)
@MainActor
enum ItineraryFolder {
    struct Candidate {
        var key: String
        var booking: Booking
    }

    /// Item id to the key of the booking it folds into. Only included, timed items on a day that
    /// falls within the booking's span (or at its meeting time, or a stay's own check-in or
    /// check-out) fold.
    static func assign(days: [DraftDay], candidates: [Candidate]) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for day in days {
            for item in day.items where item.include {
                guard let key = key(for: item, on: day.date, candidates: candidates) else { continue }
                result[item.id] = key
            }
        }
        return result
    }

    /// A stay's own check-in or check-out line wins over a flight or tour it happens during (a
    /// check-out booked for a morning spent in the air).
    static func key(for item: DraftDayItem, on date: CalendarDate, candidates: [Candidate]) -> String? {
        let matches = candidates.filter { time(for: item, on: date, in: $0.booking) != nil }
        return (matches.first { $0.booking.type == .stay } ?? matches.first)?.key
    }

    /// The moment a line stands for in the booking it folds into: its printed time read where it
    /// happens (a landing line in the arrival zone, not the departure zone). Nil when it does not fold.
    static func time(for item: DraftDayItem, on date: CalendarDate, in booking: Booking) -> LocalTime? {
        guard let parsed = DraftTime.parse("\(date) \(item.time)"), let h = parsed.hour, let m = parsed.minute else { return nil }
        return ItineraryFolding.time(day: date, hour: h, minute: m, title: item.title, kind: item.kind, in: booking)
    }

    /// The step a folded line becomes.
    static func step(for item: DraftDayItem, on date: CalendarDate, booking: Booking) -> BookingStep {
        BookingStep(time: time(for: item, on: date, in: booking), title: item.title, place: item.place.nonEmpty)
    }
}
