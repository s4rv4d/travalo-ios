import SwiftUI
import TripCore

extension ItemKind {
    var symbol: String {
        switch self {
        case .flight: return "airplane"
        case .stay: return "bed.double.fill"
        case .activity: return "ticket.fill"
        case .transport: return "tram.fill"
        case .plan: return "mappin.and.ellipse"
        case .note: return "note.text"
        case .unknown: return "square.dashed"
        }
    }

    var label: String {
        switch self {
        case .flight: return "Flight"
        case .stay: return "Stay"
        case .activity: return "Activity"
        case .transport: return "Transport"
        case .plan: return "Plan"
        case .note: return "Note"
        case .unknown(let raw): return raw.isEmpty ? "Other" : raw.capitalized
        }
    }

    /// Kinds the owner can pick when adding something.
    static let addable: [ItemKind] = [.plan, .activity, .transport, .note]
}

extension TransitMode {
    var symbol: String {
        switch self {
        case .walk: return "figure.walk"
        case .metro: return "tram.fill"
        case .rail: return "train.side.front.car"
        case .bus: return "bus.fill"
        case .mixed: return "arrow.triangle.swap"
        case .unknown: return "arrow.right"
        }
    }

    var label: String {
        switch self {
        case .walk: return "Walk"
        case .metro: return "Metro"
        case .rail: return "Train"
        case .bus: return "Bus"
        case .mixed: return "Mixed"
        case .unknown(let raw): return raw.isEmpty ? "Travel" : raw.capitalized
        }
    }
}

extension BookingStatus {
    var label: String {
        switch self {
        case .confirmed: return "Confirmed"
        case .waitlisted: return "Waitlisted"
        case .standby: return "Standby"
        case .cancelled: return "Cancelled"
        case .unknown: return "Status unknown"
        }
    }

    var color: Color {
        switch self {
        case .confirmed: return .tvGreen
        case .waitlisted, .standby: return .tvWarning
        case .cancelled: return .tvSecondary
        case .unknown: return .tvSecondary
        }
    }
}

extension BookingType {
    var symbol: String {
        switch self {
        case .flight: return "airplane"
        case .stay: return "bed.double.fill"
        case .activity: return "ticket.fill"
        case .transport: return "tram.fill"
        case .unknown: return "doc.text"
        }
    }
}

extension LocalTime {
    /// The time in its own zone, labelled when the phone's zone differs.
    var shown: String { displayTime(deviceZone: .current) }
    var shownDateTime: String { displayDateTime(deviceZone: .current) }

    /// For screens that state the day's zone once at the top (Now, Days): the plain time, with a
    /// short city suffix only when this time is in a zone that reads differently from the day's
    /// own zone, for example a flight landing in another country: `"11:55"` or `"23:45 Kolkata"`.
    func time(inDay dayZone: String) -> String {
        guard let day = TimeZone(identifier: dayZone),
              day.secondsFromGMT(for: instant) != timeZone.secondsFromGMT(for: instant) else { return timeText }
        return timeText + " " + zoneName
    }
}

/// A stored "HH:MM" wall time (as an imported itinerary carries it) for display: `"15:30"` becomes
/// `"3:30 PM"`. Anything else (free text, empty) comes back unchanged.
func displayClock(_ stored: String) -> String {
    let parts = stored.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
          (0...23).contains(hour), (0...59).contains(minute), parts[1].count == 2 else { return stored }
    return LocalTime.text12(hour: hour, minute: minute)
}

/// `"Times shown in Tokyo time"` when the phone's zone reads differently from `dayZone` at
/// `instant`; nil when they agree, so the screen stays quiet.
func timesShownNote(dayZone: String, at instant: Date, deviceZone: TimeZone = .current) -> String? {
    guard let day = TimeZone(identifier: dayZone),
          day.secondsFromGMT(for: instant) != deviceZone.secondsFromGMT(for: instant) else { return nil }
    return "Times shown in \(LocalTime.friendlyZoneName(dayZone, at: instant)) time"
}

/// The wall time of `instant` in `zone`, for the Now and Days screens (see `time(inDay:)`).
func clockText(_ instant: Date, zone: String, dayZone: String) -> String {
    guard let local = LocalTime(instant: instant, zone: zone) else {
        return LocalTime(instant: instant, zone: dayZone)?.timeText ?? ""
    }
    return local.time(inDay: dayZone)
}

func durationText(minutes: Int) -> String {
    let hours = minutes / 60
    let rest = minutes % 60
    switch (hours, rest) {
    case (0, _): return "\(rest) min"
    case (_, 0): return "\(hours) h"
    default: return "\(hours) h \(rest) min"
    }
}

/// Navigation values shared by the three tabs.
struct ItemRoute: Hashable { let id: String }
struct BookingRoute: Hashable { let id: String }

struct StatusPill: View {
    let status: BookingStatus
    var body: some View {
        Pill(
            text: status.label,
            color: status.color,
            icon: status == .confirmed ? "checkmark.circle.fill" : (status.isUncertain ? "exclamationmark.circle.fill" : nil))
    }
}

struct KindBadge: View {
    let symbol: String
    var tint: Color = .tvAccentText
    /// 34 in lists; 46 for the title block of a details screen.
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint == .tvAccentText ? Color.tvAccentSurface : tint.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension ItemKind {
    /// The quiet category tint of the kind's icon.
    var tint: Color {
        switch self {
        case .flight: return .tvKindFlight
        case .stay: return .tvKindStay
        case .activity: return .tvKindActivity
        case .transport: return .tvKindTransit
        case .plan, .note, .unknown: return .tvKindPlan
        }
    }
}
