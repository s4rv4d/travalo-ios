import Foundation
import Observation
import TripCore

// MARK: - Kinds and field catalogue

enum DraftKind: Hashable, Sendable {
    case flight, stay, activity, transport
    case other(String)

    init(_ raw: String) {
        switch raw {
        case "flight": self = .flight
        case "stay": self = .stay
        case "activity": self = .activity
        case "transport": self = .transport
        default: self = .other(raw)
        }
    }

    var label: String {
        switch self {
        case .flight: return "Flight"
        case .stay: return "Stay"
        case .activity: return "Activity"
        case .transport: return "Transport"
        case .other(let raw): return raw.isEmpty ? "Booking" : raw.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .flight: return "airplane"
        case .stay: return "bed.double.fill"
        case .activity: return "ticket.fill"
        case .transport: return "tram.fill"
        case .other: return "doc.text"
        }
    }
}

enum FieldFormat: Sendable {
    case text, code, dateTime, integer, status
}

struct FieldSpec: Sendable {
    let key: String
    let label: String
    let format: FieldFormat
    var required = false
}

/// Field names are the server's (server/src/extract/prompt.ts). `ticketNumber` is deliberately not kept.
enum FieldCatalog {
    static func specs(for kind: DraftKind) -> [FieldSpec] {
        switch kind {
        case .flight:
            return [
                FieldSpec(key: "airline", label: "Airline", format: .text),
                FieldSpec(key: "number", label: "Flight number", format: .code, required: true),
                FieldSpec(key: "fromIata", label: "From (airport code)", format: .code),
                FieldSpec(key: "fromCity", label: "From city", format: .text),
                FieldSpec(key: "fromTerminal", label: "From terminal", format: .text),
                FieldSpec(key: "toIata", label: "To (airport code)", format: .code),
                FieldSpec(key: "toCity", label: "To city", format: .text),
                FieldSpec(key: "toTerminal", label: "To terminal", format: .text),
                FieldSpec(key: "scheduledDepart", label: "Departs", format: .dateTime, required: true),
                FieldSpec(key: "scheduledArrive", label: "Arrives", format: .dateTime, required: true),
                FieldSpec(key: "seat", label: "Seat", format: .code),
                FieldSpec(key: "cabin", label: "Cabin", format: .text),
                FieldSpec(key: "baggage", label: "Baggage", format: .text),
                FieldSpec(key: "status", label: "Status", format: .status),
                FieldSpec(key: "reference", label: "Booking reference", format: .code),
            ]
        case .stay:
            return [
                FieldSpec(key: "name", label: "Name", format: .text, required: true),
                FieldSpec(key: "listingTitle", label: "Title as printed", format: .text),
                FieldSpec(key: "provider", label: "Booked through", format: .text),
                FieldSpec(key: "address", label: "Address", format: .text),
                FieldSpec(key: "addressJapanese", label: "Address in Japanese", format: .text),
                FieldSpec(key: "checkIn", label: "Check-in", format: .dateTime, required: true),
                FieldSpec(key: "checkOut", label: "Check-out", format: .dateTime, required: true),
                FieldSpec(key: "host", label: "Host", format: .text),
                FieldSpec(key: "guests", label: "Guests", format: .integer),
                FieldSpec(key: "status", label: "Status", format: .status),
                FieldSpec(key: "reference", label: "Booking reference", format: .code),
            ]
        case .activity:
            return [
                FieldSpec(key: "name", label: "Name", format: .text, required: true),
                FieldSpec(key: "provider", label: "Booked through", format: .text),
                FieldSpec(key: "meetAt", label: "Meet at", format: .dateTime, required: true),
                FieldSpec(key: "meetingPlace", label: "Meeting place", format: .text),
                FieldSpec(key: "address", label: "Address", format: .text),
                FieldSpec(key: "endsAt", label: "Ends", format: .dateTime),
                FieldSpec(key: "redemption", label: "How to redeem", format: .text),
                FieldSpec(key: "participants", label: "Participants", format: .integer),
                FieldSpec(key: "status", label: "Status", format: .status),
                FieldSpec(key: "reference", label: "Booking reference", format: .code),
            ]
        case .transport:
            return [
                FieldSpec(key: "mode", label: "Kind (train, bus...)", format: .text),
                FieldSpec(key: "name", label: "Service", format: .text),
                FieldSpec(key: "from", label: "From", format: .text, required: true),
                FieldSpec(key: "to", label: "To", format: .text, required: true),
                FieldSpec(key: "depart", label: "Departs", format: .dateTime, required: true),
                FieldSpec(key: "arrive", label: "Arrives", format: .dateTime),
                FieldSpec(key: "trainNumber", label: "Train", format: .code),
                FieldSpec(key: "car", label: "Car", format: .code),
                FieldSpec(key: "seat", label: "Seat", format: .code),
                FieldSpec(key: "platform", label: "Platform", format: .code),
                FieldSpec(key: "ticketCollection", label: "Collect tickets", format: .text),
                FieldSpec(key: "status", label: "Status", format: .status),
                FieldSpec(key: "reference", label: "Booking reference", format: .code),
            ]
        case .other:
            return [
                FieldSpec(key: "name", label: "Name", format: .text),
                FieldSpec(key: "provider", label: "Provider", format: .text),
                FieldSpec(key: "reference", label: "Booking reference", format: .code),
            ]
        }
    }
}

// MARK: - Drafts

struct DraftField: Identifiable {
    let spec: FieldSpec
    var text: String
    var snippet: String?
    /// The server flagged the value (or it was missing), or the app assumed it.
    var flagged: Bool
    /// The person edited it or marked it as checked.
    var checked = false
    var note: String?
    var sortRank = 0
    /// Server `reason` code for why the value is flagged, when known.
    var reason: String?
    /// A date-time whose zone the document did not print: the zone shown with it is a guess.
    var zoneGuessed = false
    /// The guessed zone is the only reason the value is flagged, so picking a zone settles it.
    var flaggedOnlyForZone = false

    var id: String { spec.key }

    /// The zone chip next to this date-time should ask for a look.
    var zoneNeedsCheck: Bool { zoneGuessed && !checked }

    /// A start time (departure, meeting) given as a date only: the plan goes on that day with
    /// "Time not set" until the time is known. Not a problem, just a note.
    var isDateWithoutTime: Bool {
        guard spec.format == .dateTime, let parsed = DraftTime.parse(text) else { return false }
        return parsed.hour == nil
    }

    /// A short human explanation for a flagged value, or nil when there is nothing to add.
    var reasonText: String? {
        guard needsCheck else { return nil }
        if let reason { return ReviewReasonText.text(for: reason) }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return ReviewReasonText.text(for: "missing") }
        return note == nil ? ReviewReasonText.text(for: nil) : nil
    }

    /// Shown as "check this".
    var needsCheck: Bool {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return spec.required }
        return flagged && !checked
    }
}

@MainActor
@Observable
final class DraftBooking: Identifiable {
    let id = UUID()
    let kind: DraftKind
    var matchId: String?
    var mergeKey: String
    var sourceDocId: String?
    var fields: [DraftField]
    var accepted = true
    var isDuplicate = false
    /// The booking in the trip this draft repeats, when it is one (see `DuplicateBookings`).
    var duplicateOf: String?
    /// Zone the start-side times are read in (departure, check-in, meeting, departure).
    var startZone: String
    /// Zone of arrival times (flights and transport).
    var endZone: String
    var zoneAssumed = true
    /// Existing booking this draft updates (the server's `matchId`, when it still exists).
    var existingId: String?
    /// Where a stay or an activity's meeting place is on the map (Apple's place search), shown on
    /// the Confirm screen and stored on the place when the booking is added.
    var placeMatch: PlaceMatch?
    /// The query `placeMatch` (or "nothing found") belongs to.
    var placeLookupQuery: String?
    /// The person chose the place with "Search again": automatic lookups leave it alone.
    var placePickedByPerson = false
    /// A ride's stations on the map, by field (`from`, `to`), as found or picked on the Confirm
    /// screen; stored on the station places when the booking is added.
    var stationMatches: [String: PlaceMatch] = [:]
    /// The station name each entry of `stationMatches` (or "nothing found") belongs to.
    var stationLookupNames: [String: String] = [:]
    /// Stations the person picked from the station list: automatic lookups leave them alone.
    var stationsPickedByPerson: Set<String> = []

    init(kind: DraftKind, matchId: String?, mergeKey: String, sourceDocId: String?, fields: [DraftField], startZone: String, endZone: String) {
        self.kind = kind
        self.matchId = matchId
        self.mergeKey = mergeKey
        self.sourceDocId = sourceDocId
        self.fields = fields
        self.startZone = startZone
        self.endZone = endZone
    }

    func text(_ key: String) -> String {
        fields.first { $0.spec.key == key }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func setText(_ key: String, _ value: String) {
        if let index = fields.firstIndex(where: { $0.spec.key == key }) { fields[index].text = value }
    }

    /// The zone a date-time field is read in: arrival and end times use `endZone`, the rest
    /// `startZone` (the same split the booking is built with).
    func zone(forField key: String) -> String {
        DraftFactory.isEndField(key) ? endZone : startZone
    }

    /// Sets the zone of a date-time field. For anything but a flight, an end zone that matched
    /// the start zone follows it (a stay's check-out is normally where its check-in is).
    func setZone(_ zone: String, forField key: String) {
        if DraftFactory.isEndField(key) {
            endZone = zone
        } else {
            if kind != .flight && endZone == startZone { endZone = zone }
            startZone = zone
        }
    }

    /// The person picked a zone from a field's chip: its guess is settled.
    func zonePicked(forField key: String) {
        guard let index = fields.firstIndex(where: { $0.spec.key == key }) else { return }
        if fields[index].flaggedOnlyForZone { fields[index].checked = true }
        fields[index].zoneGuessed = false
    }

    /// One end of a flight as shown: the airport code, or the city when only that is known.
    func end(_ side: String) -> String {
        text(side + "Iata").nonEmpty ?? text(side + "City")
    }

    var title: String {
        switch kind {
        case .flight:
            let route = [end("from"), end("to")].filter { !$0.isEmpty }.joined(separator: " to ")
            return [text("number"), route].filter { !$0.isEmpty }.joined(separator: " · ").nonEmpty ?? "Flight"
        case .stay, .activity:
            return text("name").nonEmpty ?? kind.label
        case .transport:
            let route = [text("from"), text("to")].filter { !$0.isEmpty }.joined(separator: " to ")
            return route.nonEmpty ?? text("name").nonEmpty ?? "Transport"
        case .other(let raw):
            return text("name").nonEmpty ?? text("provider").nonEmpty ?? raw.capitalized
        }
    }

    var checkCount: Int { fields.filter(\.needsCheck).count }

    /// What to look up on the map: a stay's address, an activity's meeting place and address.
    /// Nil for other kinds, and when there is nothing to search for.
    var placeQuery: (address: String?, addressJapanese: String?, name: String, searchableName: Bool)? {
        switch kind {
        case .stay:
            guard let name = text("name").nonEmpty else { return nil }
            return (text("address").nonEmpty, text("addressJapanese").nonEmpty, name, false)
        case .activity:
            guard let name = text("meetingPlace").nonEmpty ?? (text("address").nonEmpty == nil ? nil : text("name").nonEmpty) else {
                return nil
            }
            return (text("address").nonEmpty, nil, name, true)
        default:
            return nil
        }
    }

    var placeQueryKey: String {
        guard let query = placeQuery else { return "" }
        return [query.address ?? "", query.addressJapanese ?? "", query.name, startZone].joined(separator: "|")
    }
}

extension String {
    var nonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

struct DraftDayItem: Identifiable {
    let id = UUID()
    var title: String
    var time: String
    var kind: String
    var place: String
    var snippet: String?
    var flagged: Bool
    var include = true
    var reason: String?
}

struct DraftDay: Identifiable {
    let id = UUID()
    var date: CalendarDate
    var city: String
    var citySnippet: String?
    var flagged: Bool
    var sourceDocId: String?
    var items: [DraftDayItem]
}

// MARK: - Date-time text

struct ParsedDateTime {
    var date: CalendarDate
    var hour: Int?
    var minute: Int?
}

enum DraftTime {
    /// Reads `YYYY-MM-DD`, `YYYY-MM-DD HH:MM` or `YYYY-MM-DDTHH:MM`.
    static func parse(_ text: String) -> ParsedDateTime? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "T", with: " ")
        let parts = cleaned.split(separator: " ", omittingEmptySubsequences: true)
        guard let first = parts.first, let date = CalendarDate(String(first)) else { return nil }
        if parts.count == 1 { return ParsedDateTime(date: date, hour: nil, minute: nil) }
        guard parts.count == 2 else { return nil }
        let clock = parts[1].split(separator: ":")
        guard clock.count == 2, let h = Int(clock[0]), let m = Int(clock[1]), (0...23).contains(h), (0...59).contains(m) else {
            return nil
        }
        return ParsedDateTime(date: date, hour: h, minute: m)
    }

    static func format(date: CalendarDate, hour: Int, minute: Int) -> String {
        String(format: "%@ %02d:%02d", date.description, hour, minute)
    }
}

// MARK: - Review reasons

enum ReviewReasonText {
    static func text(for code: String?) -> String {
        switch code {
        case "missing": return "Not found in the document"
        case "snippet_not_found": return "Couldn\u{2019}t confirm this in the document"
        case "value_not_in_snippet": return "Doesn\u{2019}t match the text it came from"
        case "date_inconsistent": return "Dates don\u{2019}t add up"
        case "year_inferred": return "Year guessed from your trip"
        case "zone_unknown": return "Time zone guessed"
        case "no_text": return "Document couldn\u{2019}t be cross-checked"
        case "withheld": return "Hidden for privacy"
        default: return "Check this"
        }
    }
}
