import Foundation

// Pure helpers the app's importer uses, kept here so `swift test` covers them.

// MARK: - Stay names

/// Short display names for stays whose printed title is a sentence (Airbnb listing titles).
public enum StayNaming {
    /// A name longer than this, or with more words than `maxWords`, is treated as a listing title.
    public static let maxLength = 40
    public static let maxWords = 6
    public static let fallbackLength = 32

    public static func needsShortening(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > maxLength
            || trimmed.split(whereSeparator: \.isWhitespace).count > maxWords
    }

    /// `"<Provider> · <neighbourhood or city>"`, else the first 32 characters of the title.
    /// A name that is already short is returned unchanged.
    public static func displayName(title: String, provider: String, address: String) -> String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needsShortening(clean) else { return clean }
        if let place = neighbourhood(fromAddress: address) {
            return providerLabel(provider, title: clean) + " · " + place
        }
        return truncated(clean)
    }

    /// The ward or city of an address: "Shibuya City" gives "Shibuya", "Osaka" stays "Osaka".
    /// Japanese-style block numbers ("1-2-3 Shibuya, Tokyo") name the neighbourhood after them.
    public static func neighbourhood(fromAddress address: String) -> String? {
        let countries: Set<String> = ["japan", "india", "qatar", "usa", "united states", "uk", "united kingdom"]
        let rawParts = address.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var cleaned: [(text: String, hadBlock: Bool)] = []
        for part in rawParts {
            if countries.contains(part.lowercased()) { continue }
            var words = part.split(whereSeparator: \.isWhitespace).map(String.init)
            var hadBlock = false
            // Drop leading block numbers and any postal code or number-only word.
            while let first = words.first, first.contains(where: \.isNumber) || first == "〒" {
                words.removeFirst(); hadBlock = true
            }
            words.removeAll { $0.contains(where: \.isNumber) }
            let text = words.joined(separator: " ")
            if !text.isEmpty { cleaned.append((text, hadBlock)) }
        }
        let suffixes = [" city", " ward", "-ku", "-shi"]
        for part in cleaned {
            let lower = part.text.lowercased()
            for suffix in suffixes where lower.hasSuffix(suffix) && lower.count > suffix.count {
                return String(part.text.dropLast(suffix.count))
            }
        }
        if let first = cleaned.first, first.hadBlock, cleaned.count > 1 { return first.text }
        return cleaned.last?.text
    }

    private static func providerLabel(_ provider: String, title: String) -> String {
        let trimmed = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 24, trimmed.split(whereSeparator: \.isWhitespace).count <= 3,
              trimmed.caseInsensitiveCompare(title) != .orderedSame else { return "Stay" }
        return trimmed
    }

    public static func truncated(_ title: String) -> String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > fallbackLength else { return clean }
        return String(clean.prefix(fallbackLength)).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func checkInTitle(_ name: String) -> String { "Check in · " + name }
    public static func checkOutTitle(_ name: String) -> String { "Check out · " + name }
}

// MARK: - City time zones

/// Zones for flights printed with city names only. Best effort; nil when the city is not known.
public enum CityZones {
    public static func zone(forCity city: String) -> String? {
        var key = city.lowercased()
        if let cut = key.firstIndex(where: { $0 == "," || $0 == "(" || $0 == "/" }) { key = String(key[..<cut]) }
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" international airport", " airport", " city"] where key.hasSuffix(suffix) {
            key = String(key.dropLast(suffix.count))
        }
        return table[key]
    }

    private static let table: [String: String] = {
        var t: [String: String] = [:]
        func add(_ zone: String, _ cities: [String]) { for city in cities { t[city] = zone } }
        add("Asia/Tokyo", ["tokyo", "osaka", "kyoto", "nagoya", "sapporo", "fukuoka", "naha", "okinawa", "hiroshima", "kobe", "haneda", "narita", "kansai"])
        add("Asia/Kolkata", ["delhi", "new delhi", "mumbai", "bombay", "bengaluru", "bangalore", "chennai", "kolkata", "calcutta", "hyderabad", "kochi", "cochin", "ahmedabad"])
        add("Asia/Qatar", ["doha"])
        add("Asia/Dubai", ["dubai", "abu dhabi"])
        add("Asia/Singapore", ["singapore"])
        add("Asia/Bangkok", ["bangkok", "hanoi"])
        add("Asia/Seoul", ["seoul", "incheon"])
        add("Asia/Hong_Kong", ["hong kong"])
        add("Asia/Taipei", ["taipei"])
        add("Asia/Shanghai", ["beijing", "shanghai"])
        add("Asia/Kuala_Lumpur", ["kuala lumpur"])
        add("Asia/Jakarta", ["jakarta"])
        add("Asia/Manila", ["manila"])
        add("Asia/Ho_Chi_Minh", ["ho chi minh", "saigon"])
        add("Europe/Istanbul", ["istanbul"])
        add("Europe/London", ["london"])
        add("Europe/Paris", ["paris"])
        add("Europe/Berlin", ["frankfurt", "munich", "berlin"])
        add("Europe/Amsterdam", ["amsterdam"])
        add("Europe/Madrid", ["madrid", "barcelona"])
        add("Europe/Rome", ["rome"])
        add("Europe/Zurich", ["zurich"])
        add("Europe/Vienna", ["vienna"])
        add("Europe/Copenhagen", ["copenhagen"])
        add("America/New_York", ["new york", "boston", "washington"])
        add("America/Chicago", ["chicago", "dallas"])
        add("America/Denver", ["denver"])
        add("America/Los_Angeles", ["los angeles", "san francisco", "seattle"])
        add("America/Toronto", ["toronto"])
        add("America/Vancouver", ["vancouver"])
        add("Australia/Sydney", ["sydney"])
        add("Australia/Melbourne", ["melbourne"])
        add("Australia/Brisbane", ["brisbane"])
        add("Australia/Perth", ["perth"])
        add("Pacific/Auckland", ["auckland"])
        return t
    }()
}

// MARK: - Itinerary lines that belong to a booking

/// One line of an extracted itinerary day, already read into a time.
public struct ItineraryEntry: Sendable, Hashable {
    public var title: String
    /// Nil when the document printed no time.
    public var time: LocalTime?
    public var place: String?
    public var kind: String

    public init(title: String, time: LocalTime?, place: String? = nil, kind: String = "plan") {
        self.title = title
        self.time = time
        self.place = place
        self.kind = kind
    }
}

public enum ItineraryFolding {
    /// True when an itinerary line at `time` describes the booking itself: it equals the
    /// booking's start, or lies within its span (start to end, inclusive). A stay's span is days
    /// long and holds ordinary plans, so a stay only takes its own check-in and check-out lines
    /// (`isStayLine`, which needs the line's words too).
    public static func belongs(_ time: LocalTime, to booking: Booking) -> Bool {
        guard let span = span(of: booking) else { return false }
        let instant = time.instant
        if instant == span.start.instant { return true }
        guard let end = span.end else { return false }
        return instant >= span.start.instant && instant <= end.instant
    }

    private static func span(of booking: Booking) -> (start: LocalTime, end: LocalTime?)? {
        switch booking.details {
        case .activity(let a):
            guard let meet = a.meetAt else { return nil }
            return (meet, a.endsAt)
        case .flight(let f): return (f.scheduledDepart, f.scheduledArrive)
        case .transport(let t):
            guard let depart = t.depart else { return nil }
            return (depart, t.arrive)
        case .stay, .unknown: return nil
        }
    }

    /// A stay's own line ("Check in, <stay>" at 15:00): at exactly its check-in or check-out
    /// moment, and saying so (kind `stay`, or "check in" / "check out" in the title). A title
    /// that names one of the two must match that one. A stay is a place, not an appointment, so
    /// such a line is information on the booking, not a timed step of the day.
    public static func isStayLine(_ time: LocalTime, title: String, kind: String, of booking: Booking) -> Bool {
        guard case .stay(let stay) = booking.details else { return false }
        let words = title.lowercased().replacingOccurrences(of: "-", with: " ")
        let saysIn = words.contains("check in") || words.contains("checkin")
        let saysOut = words.contains("check out") || words.contains("checkout")
        guard kind == "stay" || saysIn || saysOut else { return false }
        let instant = time.instant
        let atIn = instant == stay.checkIn.instant, atOut = instant == stay.checkOut.instant
        if saysIn && !saysOut { return atIn }
        if saysOut && !saysIn { return atOut }
        return atIn || atOut
    }

    /// True when a line (its time, title and kind) folds into the booking: it `belongs` to a
    /// flight, activity or transport, or it is a stay's own check-in or check-out line.
    public static func folds(_ time: LocalTime, title: String, kind: String, into booking: Booking) -> Bool {
        belongs(time, to: booking) || isStayLine(time, title: title, kind: kind, of: booking)
    }

    /// The moment a line printed as `hour:minute` on `day` stands for in `booking`, when it folds
    /// into it; nil otherwise. The printed time is local to where it happens, so it is read in
    /// each zone the booking's times use, those of times on the same day first: a landing line
    /// ("Arrive Narita 11:55") in the arrival zone, a take-off line in the departure zone.
    public static func time(
        day: CalendarDate, hour: Int, minute: Int, title: String, kind: String, in booking: Booking
    ) -> LocalTime? {
        let anchors = booking.anchors.map(\.time)
        var zones: [String] = []
        for time in anchors.filter({ $0.day == day }) + anchors where !zones.contains(time.zone) {
            zones.append(time.zone)
        }
        for zone in zones {
            guard let time = LocalTime(day: day, hour: hour, minute: minute, zone: zone) else { continue }
            if folds(time, title: title, kind: kind, into: booking) { return time }
        }
        return nil
    }

    /// Splits entries into those folded into a booking (as steps, in clock order) and the rest.
    /// Untimed entries are never folded. `bookings` are tried in order; the first match wins.
    public static func fold(
        _ entries: [ItineraryEntry], into bookings: [Booking]
    ) -> (steps: [String: [BookingStep]], rest: [ItineraryEntry]) {
        var steps: [String: [BookingStep]] = [:]
        var rest: [ItineraryEntry] = []
        for entry in entries {
            guard let time = entry.time,
                  let booking = bookings.first(where: { folds(time, title: entry.title, kind: entry.kind, into: $0) }) else {
                rest.append(entry); continue
            }
            steps[booking.id, default: []].append(BookingStep(time: time, title: entry.title, place: entry.place))
        }
        for id in steps.keys { steps[id]?.sort { ($0.time?.instant ?? .distantPast) < ($1.time?.instant ?? .distantPast) } }
        return (steps, rest)
    }
}

extension Booking {
    /// A copy with `new` steps added after the existing ones (same time and title are not repeated), in clock order.
    public func addingSteps(_ new: [BookingStep]) -> Booking {
        var copy = self
        for step in new where !copy.steps.contains(where: { $0.id == step.id }) { copy.steps.append(step) }
        copy.steps.sort { ($0.time?.instant ?? .distantPast) < ($1.time?.instant ?? .distantPast) }
        return copy
    }
}

// MARK: - Edits for imported bookings

extension Edits {
    /// Adds itinerary steps to an owner booking. Pack bookings cannot carry steps.
    public mutating func addSteps(_ steps: [BookingStep], toBooking bookingId: String) throws(EditError) {
        guard let index = addedBookings.firstIndex(where: { $0.id == bookingId }) else {
            throw .bookingNotFound(bookingId)
        }
        addedBookings[index] = addedBookings[index].addingSteps(steps)
    }

    /// Renames an owner stay. Its "Go to" and "Leave" steps follow. The printed title is
    /// kept as `listingTitle` the first time the name is changed.
    public mutating func renameStay(_ name: String, ofBooking bookingId: String) throws(EditError) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = addedBookings.firstIndex(where: { $0.id == bookingId }),
              case .stay(var stay) = addedBookings[index].details else { throw .bookingNotFound(bookingId) }
        guard !cleaned.isEmpty, cleaned != stay.name else { return }
        if stay.listingTitle == nil { stay.listingTitle = stay.name }
        stay.name = cleaned
        addedBookings[index].details = .stay(stay)
        retitleStayItems(bookingId: bookingId, name: cleaned)
    }

    private mutating func retitleStayItems(bookingId: String, name: String) {
        for index in addedItems.indices where addedItems[index].item.bookingId == bookingId {
            let item = addedItems[index].item
            if let role = item.stayRole, !role.isUnknown {
                addedItems[index].item.title = StaySteps.title(for: role, name: name)
            } else if item.title.hasPrefix("Check in") {
                addedItems[index].item.title = StayNaming.checkInTitle(name)
            } else if item.title.hasPrefix("Check out") {
                addedItems[index].item.title = StayNaming.checkOutTitle(name)
            }
        }
    }

    /// One-time clean-up of trips imported by an older build. Returns true when something changed.
    ///
    /// - A stay whose name is a long printed title gets a short name (the title moves to `listingTitle`).
    /// - Imported itinerary lines (flexible, with a preferred start, no booking) that lie within an
    ///   activity, flight or transport booking become that booking's steps.
    /// Safe to run on every launch: a second run changes nothing.
    @discardableResult
    public mutating func migrateImported(base: Pack) -> Bool {
        var changed = false
        for index in addedBookings.indices {
            let booking = addedBookings[index]
            guard case .stay(var stay) = booking.details, stay.listingTitle == nil,
                  StayNaming.needsShortening(stay.name) else { continue }
            let short = StayNaming.displayName(title: stay.name, provider: booking.provider, address: stay.address)
            stay.listingTitle = stay.name
            stay.name = short
            addedBookings[index].details = .stay(stay)
            retitleStayItems(bookingId: booking.id, name: short)
            changed = true
        }
        for added in addedItems {
            let item = added.item
            guard item.id.hasPrefix("owner-"), item.bookingId == nil,
                  case .flexible(_, let preferred?) = item.timing,
                  let target = addedBookings.first(where: { ItineraryFolding.belongs(preferred, to: $0) }) else { continue }
            try? addSteps([BookingStep(time: preferred, title: item.title, place: placeName(of: item, base: base))], toBooking: target.id)
            try? deleteItem(item.id, base: base)
            changed = true
        }
        return changed
    }

    private func placeName(of item: PlanItem, base: Pack) -> String? {
        item.placeId.flatMap { id in base.places.first { $0.id == id }?.name }
    }
}

// MARK: - Duplicates

/// Whether a booking read from a document is one the trip already holds, so adding the same
/// document twice never makes a second copy. The flight-number rule matches the server's merge.
public enum DuplicateBookings {
    /// A flight number in one canonical form: upper case, no spaces or hyphens, and no leading
    /// zeros in the number. "ea 0108", "EA-108" and "EA108" all give "EA108"; "6E 0123" gives
    /// "6E123". A printed separator splits the airline code from the number; otherwise the
    /// trailing digits are the number.
    public static func normalizedFlightNumber(_ text: String) -> String {
        let separators = CharacterSet(charactersIn: " -\u{2010}\u{2011}\u{2013}\t")
        let parts = text.uppercased().components(separatedBy: separators).filter { !$0.isEmpty }
        var designator: String
        var number: String
        if parts.count >= 2, parts.dropFirst().joined().allSatisfy(\.isNumber) {
            designator = parts[0]
            number = parts.dropFirst().joined()
        } else {
            let joined = parts.joined()
            number = String(joined.reversed().prefix { $0.isNumber }.reversed())
            designator = String(joined.dropLast(number.count))
        }
        let trimmed = number.drop { $0 == "0" }
        if !number.isEmpty { number = trimmed.isEmpty ? "0" : String(trimmed) }
        return designator + number
    }

    /// A booking reference compared without case, spaces or hyphens.
    static func normalizedReference(_ text: String?) -> String? {
        guard let text else { return nil }
        let cleaned = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The existing booking `candidate` repeats, if any:
    /// - a flight with the same normalised flight number departing on the same local date (one
    ///   reference often covers both flights of a return trip, so it is not used for flights);
    /// - a stay with the same reference, or the same name and check-in date;
    /// - an activity with the same reference whose start dates agree (or are unset);
    /// - a transport with the same reference, leaving at the same moment (or on the same day when
    ///   either has no time) between the same stations (when both name them): one Klook or JR
    ///   reference often covers the outward and the return train, and each is its own booking.
    ///   Stations compare by place id, else by `placeName` (station names read alike, see
    ///   `TrainStations.key`);
    /// - an activity from the same provider meeting at the same moment.
    public static func existing(
        matching candidate: Booking, in bookings: [Booking], placeName: (String) -> String? = { _ in nil }
    ) -> Booking? {
        let reference = normalizedReference(candidate.reference)
        func sameReference(_ other: Booking) -> Bool {
            reference != nil && normalizedReference(other.reference) == reference
        }
        func sameDay(_ a: LocalTime?, _ b: LocalTime?) -> Bool {
            guard let a, let b else { return true }
            return a.day == b.day
        }
        /// The same departure: the same moment when both have a time, else the same day.
        func sameDeparture(_ a: LocalTime?, _ b: LocalTime?) -> Bool {
            guard let a, let b else { return true }
            return a.instant == b.instant
        }
        func sameStation(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b, a != b else { return true }
            guard let nameA = placeName(a), let nameB = placeName(b) else { return false }
            return TrainStations.key(nameA) == TrainStations.key(nameB)
        }
        for other in bookings.sorted(by: { $0.id < $1.id }) where other.id != candidate.id && other.type == candidate.type {
            switch (candidate.details, other.details) {
            case (.flight(let a), .flight(let b)):
                if normalizedFlightNumber(a.number) == normalizedFlightNumber(b.number),
                   a.scheduledDepart.day == b.scheduledDepart.day { return other }
            case (.stay(let a), .stay(let b)):
                if sameReference(other) { return other }
                if a.name.lowercased() == b.name.lowercased(), a.checkIn.day == b.checkIn.day { return other }
            case (.activity(let a), .activity(let b)):
                if sameReference(other), sameDay(a.meetAt, b.meetAt) { return other }
                if let meetA = a.meetAt, let meetB = b.meetAt, meetA.instant == meetB.instant,
                   !candidate.provider.isEmpty, candidate.provider.lowercased() == other.provider.lowercased() { return other }
            case (.transport(let a), .transport(let b)):
                if sameReference(other), sameDay(a.depart, b.depart), sameDeparture(a.depart, b.depart),
                   sameStation(a.fromPlaceId, b.fromPlaceId), sameStation(a.toPlaceId, b.toPlaceId) { return other }
            default:
                continue
            }
        }
        return nil
    }
}
