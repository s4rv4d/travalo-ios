import Foundation
import TripCore

/// Turns the server's extraction (or a manual form) into editable drafts, and guesses time zones
/// the document did not print.
@MainActor
enum DraftFactory {
    static func makeDrafts(
        from response: ExtractResponse, sourceDocId: String?, existing: [String: Booking]
    ) -> (bookings: [DraftBooking], days: [DraftDay]) {
        let bookings = response.bookings.map { makeDraft(from: $0, sourceDocId: sourceDocId, existing: existing) }
        var days: [DraftDay] = []
        for day in response.days {
            guard let dateText = day.date.value?.text, let date = CalendarDate(dateText) else { continue }
            let items = day.items.compactMap { item -> DraftDayItem? in
                guard let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
                return DraftDayItem(
                    title: title, time: item.time ?? "", kind: item.kind ?? "plan", place: item.place ?? "",
                    snippet: item.snippet, flagged: item.review, reason: item.reason)
            }
            let city = day.city.value?.text ?? ""
            if items.isEmpty && city.isEmpty { continue }
            days.append(DraftDay(
                date: date, city: city, citySnippet: day.city.snippet, flagged: day.date.review || (!city.isEmpty && day.city.review),
                sourceDocId: sourceDocId, items: items))
        }
        return (bookings, days)
    }

    static func makeDraft(from booking: ExtractedBooking, sourceDocId: String?, existing: [String: Booking]) -> DraftBooking {
        let kind = DraftKind(booking.type)
        var fields: [DraftField] = []
        var startZone = ""
        var endZone = ""
        var zoneMissingKeys: Set<String> = []
        let existingBooking = booking.matchId.flatMap { existing[$0] }

        for spec in FieldCatalog.specs(for: kind) {
            let wrapped = booking.fields[spec.key]
            var text = wrapped?.value?.text ?? ""
            var flagged = wrapped == nil || (wrapped?.review ?? true)
            var note: String?
            if spec.format == .dateTime, let wrapped, let value = wrapped.value {
                switch value {
                case .dateTime(_, let zone):
                    if let zone, !zone.isEmpty {
                        if isEndField(spec.key) { if endZone.isEmpty { endZone = zone } }
                        else if startZone.isEmpty { startZone = zone }
                    } else {
                        zoneMissingKeys.insert(spec.key)
                    }
                case .date(let date):
                    // A date alone needs no zone check: only a stay's assumed time is read in one.
                    if kind == .stay, spec.key == "checkIn" || spec.key == "checkOut" {
                        zoneMissingKeys.insert(spec.key)
                        let hour = spec.key == "checkIn" ? 15 : 11
                        text = "\(date) \(String(format: "%02d", hour)):00"
                        flagged = true
                        note = "The time is not printed in the document, so \(LocalTime.text12(hour: hour, minute: 0)) is assumed."
                    }
                default: break
                }
            }
            if spec.format == .status {
                let lowered = text.lowercased()
                text = BookingStatus(rawValue: lowered) != nil ? lowered : ""
                if text.isEmpty {
                    text = "confirmed"
                    flagged = kind == .flight
                    note = "The document does not print a status, so \"confirmed\" is assumed."
                }
            }
            var reason = wrapped?.reason
            if wrapped == nil || (wrapped?.value == nil && reason == nil) { reason = "missing" }
            fields.append(DraftField(spec: spec, text: text, snippet: wrapped?.snippet, flagged: flagged, note: note, reason: reason))
        }
        for index in fields.indices where zoneMissingKeys.contains(fields[index].spec.key) {
            fields[index].flaggedOnlyForZone = !fields[index].flagged
            fields[index].zoneGuessed = true
            fields[index].flagged = true
            if fields[index].reason == nil { fields[index].reason = "zone_unknown" }
        }
        if kind == .stay { shortenStayName(&fields) }
        if case .other = kind {
            // Unknown types: keep whatever the server sent under the generic fields only.
        }
        // Rank: flagged first, then filled, then empty optional.
        for index in fields.indices {
            let f = fields[index]
            fields[index].sortRank = f.needsCheck ? 0 : (f.text.isEmpty ? 2 : 1)
        }
        let draft = DraftBooking(
            kind: kind, matchId: booking.matchId, mergeKey: booking.mergeKey, sourceDocId: sourceDocId,
            fields: fields, startZone: startZone, endZone: endZone)
        draft.zoneAssumed = startZone.isEmpty || (kind == .flight && endZone.isEmpty)
        if let existingBooking {
            draft.existingId = existingBooking.id
            if draft.startZone.isEmpty { draft.startZone = zones(of: existingBooking).start ?? "" }
            if draft.endZone.isEmpty { draft.endZone = zones(of: existingBooking).end ?? "" }
        }
        return draft
    }

    /// A long printed title (an Airbnb listing sentence) becomes the stay's `listingTitle`, and the
    /// name becomes "<Provider> · <neighbourhood>", which the person can edit.
    static func shortenStayName(_ fields: inout [DraftField]) {
        func index(_ key: String) -> Int? { fields.firstIndex { $0.spec.key == key } }
        func text(_ key: String) -> String { index(key).map { fields[$0].text } ?? "" }
        guard let nameIndex = index("name"), StayNaming.needsShortening(fields[nameIndex].text) else { return }
        let title = fields[nameIndex].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let short = StayNaming.displayName(title: title, provider: text("provider"), address: text("address"))
        if let listing = index("listingTitle") {
            fields[listing].text = title
            fields[listing].flagged = false
            fields[listing].reason = nil
        }
        fields[nameIndex].text = short
        fields[nameIndex].note = "Shortened from the printed title. Rename it if you like."
    }

    static func isEndField(_ key: String) -> Bool {
        ["scheduledArrive", "arrive", "checkOut", "endsAt"].contains(key)
    }

    static func zones(of booking: Booking) -> (start: String?, end: String?) {
        switch booking.details {
        case .flight(let f): return (f.scheduledDepart.zone, f.scheduledArrive.zone)
        case .stay(let s): return (s.checkIn.zone, s.checkOut.zone)
        case .activity(let a): return (a.meetAt?.zone, a.endsAt?.zone)
        case .transport(let t): return (t.depart?.zone, t.arrive?.zone)
        case .unknown: return (nil, nil)
        }
    }

    // MARK: Checking a booking already in the trip

    /// The values of a draft still to check, as the marker kept on its booking (nil when none).
    static func review(of draft: DraftBooking, documentId: String?) -> BookingReview? {
        let fields = draft.fields.filter(\.needsCheck).map {
            BookingReview.Field(key: $0.spec.key, label: $0.spec.label, reason: $0.reason, snippet: $0.snippet, note: $0.note)
        }
        return fields.isEmpty ? nil : BookingReview(fields: fields, documentId: documentId)
    }

    /// A draft showing a booking that is in the trip, with the values its "needs a check" marker
    /// names flagged again, so the same review card can be used to check it. `existingId` is the
    /// booking, so saving updates it.
    static func draft(from booking: Booking, in trip: EffectiveTrip) -> DraftBooking {
        let kind = DraftKind(booking.type.rawValue)
        let linked = trip.items.values.filter { $0.bookingId == booking.id }.sorted { $0.id < $1.id }
        let itemDay = linked.first.flatMap { trip.day(containing: $0.id) }
        func stamp(_ time: LocalTime?) -> String { time.map { $0.local.replacingOccurrences(of: "T", with: " ") } ?? "" }
        func place(_ id: String?) -> Place? { id.flatMap { trip.places[$0] } }
        var values: [String: String] = ["status": booking.status == .unknown ? "" : booking.status.rawValue,
                                        "reference": booking.reference ?? ""]
        var start: String?
        var end: String?
        switch booking.details {
        case .flight(let f):
            values.merge(["airline": booking.provider, "number": f.number,
                          "fromIata": f.from.iata, "fromCity": f.from.city, "fromTerminal": f.from.terminal ?? "",
                          "toIata": f.to.iata, "toCity": f.to.city, "toTerminal": f.to.terminal ?? "",
                          "scheduledDepart": stamp(f.scheduledDepart), "scheduledArrive": stamp(f.scheduledArrive),
                          "seat": f.seat ?? "", "cabin": f.cabin ?? "", "baggage": f.baggage ?? ""]) { $1 }
            start = f.scheduledDepart.zone; end = f.scheduledArrive.zone
        case .stay(let s):
            values.merge(["name": s.name, "listingTitle": s.listingTitle ?? "", "provider": booking.provider,
                          "address": s.address, "addressJapanese": s.addressJapanese ?? "",
                          "checkIn": stamp(s.checkIn), "checkOut": stamp(s.checkOut), "host": s.host ?? "",
                          "guests": s.guests.map(String.init) ?? ""]) { $1 }
            start = s.checkIn.zone; end = s.checkOut.zone
        case .activity(let a):
            let meeting = place(a.meetingPlaceId)
            values.merge(["name": linked.first?.title ?? booking.provider, "provider": booking.provider,
                          "meetAt": a.meetAt.map(stamp) ?? itemDay?.date.description ?? "",
                          "meetingPlace": meeting?.name ?? "", "address": meeting?.address ?? "",
                          "endsAt": stamp(a.endsAt), "redemption": a.redemption ?? "",
                          "participants": a.participants.map(String.init) ?? ""]) { $1 }
            start = a.meetAt?.zone ?? meeting?.zone ?? itemDay?.zone; end = a.endsAt?.zone ?? start
        case .transport(let t):
            values.merge(["mode": t.mode == .mixed ? "" : t.mode.label, "name": booking.provider,
                          "from": place(t.fromPlaceId)?.name ?? "", "to": place(t.toPlaceId)?.name ?? "",
                          "depart": t.depart.map(stamp) ?? itemDay?.date.description ?? "",
                          "arrive": stamp(t.arrive), "seat": t.seat ?? "",
                          "trainNumber": t.trainNumber ?? "", "car": t.car ?? "", "platform": t.platform ?? "",
                          "ticketCollection": t.ticketNote ?? (t.collectTickets ? "Collect the tickets at the station" : "")]) { $1 }
            start = t.depart?.zone ?? place(t.fromPlaceId)?.zone ?? itemDay?.zone
            end = t.arrive?.zone ?? place(t.toPlaceId)?.zone ?? start
        case .unknown:
            values["name"] = booking.provider
            values["provider"] = booking.provider
        }
        let fields = FieldCatalog.specs(for: kind).map { spec -> DraftField in
            let flag = booking.review?.field(spec.key)
            var field = DraftField(spec: spec, text: values[spec.key] ?? "", snippet: flag?.snippet, flagged: flag != nil,
                                   note: flag?.note, reason: flag?.reason)
            field.zoneGuessed = flag?.reason == "zone_unknown"
            field.flaggedOnlyForZone = field.zoneGuessed
            field.sortRank = field.needsCheck ? 0 : (field.text.isEmpty ? 2 : 1)
            return field
        }
        let draft = DraftBooking(
            kind: kind, matchId: booking.id, mergeKey: "", sourceDocId: nil, fields: fields,
            startZone: start ?? trip.days.first?.zone ?? TimeZone.current.identifier,
            endZone: end ?? start ?? trip.days.first?.zone ?? TimeZone.current.identifier)
        draft.existingId = booking.id
        draft.zoneAssumed = false
        return draft
    }

    // MARK: Zones

    /// Fills `startZone` / `endZone` where the document printed none: airport table for flights,
    /// otherwise the zone of the latest flight arrival before the date, otherwise the home zone.
    static func resolveZones(_ drafts: [DraftBooking], existing: [Booking], homeZone: String) {
        var anchors: [(CalendarDate, String)] = []
        for booking in existing {
            if case .flight(let f) = booking.details { anchors.append((f.scheduledArrive.day, f.scheduledArrive.zone)) }
        }
        for draft in drafts where draft.kind == .flight {
            let zone = !draft.endZone.isEmpty ? draft.endZone : (AirportZones.zone(iata: draft.text("toIata"), city: draft.text("toCity")) ?? "")
            if !zone.isEmpty, let p = DraftTime.parse(draft.text("scheduledArrive")) { anchors.append((p.date, zone)) }
        }
        for draft in drafts {
            if draft.startZone.isEmpty {
                if draft.kind == .flight {
                    draft.startZone = AirportZones.zone(iata: draft.text("fromIata"), city: draft.text("fromCity")) ?? homeZone
                } else {
                    let key = DraftFactory.startKey(draft.kind)
                    if let p = DraftTime.parse(draft.text(key)) {
                        let before = anchors.filter { $0.0 <= p.date }.max { $0.0 < $1.0 }
                        draft.startZone = before?.1 ?? homeZone
                    } else {
                        draft.startZone = homeZone
                    }
                }
            }
            if draft.endZone.isEmpty {
                draft.endZone = draft.kind == .flight ? (AirportZones.zone(iata: draft.text("toIata"), city: draft.text("toCity")) ?? homeZone) : draft.startZone
            }
        }
    }

    static func startKey(_ kind: DraftKind) -> String {
        switch kind {
        case .flight: return "scheduledDepart"
        case .stay: return "checkIn"
        case .activity: return "meetAt"
        case .transport: return "depart"
        case .other: return ""
        }
    }
}

/// A small, best-effort table; anything else falls back to the trip's home zone (and is marked).
enum AirportZones {
    /// By airport code, else by city name (flights printed with cities only).
    static func zone(iata: String, city: String) -> String? {
        zone(for: iata) ?? CityZones.zone(forCity: city)
    }

    static func zone(for iata: String) -> String? {
        table[iata.trimmingCharacters(in: .whitespaces).uppercased()]
    }

    private static let table: [String: String] = [
        "HND": "Asia/Tokyo", "NRT": "Asia/Tokyo", "KIX": "Asia/Tokyo", "ITM": "Asia/Tokyo", "NGO": "Asia/Tokyo",
        "CTS": "Asia/Tokyo", "FUK": "Asia/Tokyo", "OKA": "Asia/Tokyo", "UKB": "Asia/Tokyo", "HIJ": "Asia/Tokyo",
        "DEL": "Asia/Kolkata", "BOM": "Asia/Kolkata", "BLR": "Asia/Kolkata", "MAA": "Asia/Kolkata",
        "CCU": "Asia/Kolkata", "HYD": "Asia/Kolkata", "COK": "Asia/Kolkata", "AMD": "Asia/Kolkata",
        "SIN": "Asia/Singapore", "BKK": "Asia/Bangkok", "DMK": "Asia/Bangkok", "HKG": "Asia/Hong_Kong",
        "ICN": "Asia/Seoul", "GMP": "Asia/Seoul", "TPE": "Asia/Taipei", "PEK": "Asia/Shanghai", "PVG": "Asia/Shanghai",
        "KUL": "Asia/Kuala_Lumpur", "CGK": "Asia/Jakarta", "MNL": "Asia/Manila", "SGN": "Asia/Ho_Chi_Minh",
        "HAN": "Asia/Bangkok", "DXB": "Asia/Dubai", "AUH": "Asia/Dubai", "DOH": "Asia/Qatar", "IST": "Europe/Istanbul",
        "LHR": "Europe/London", "LGW": "Europe/London", "CDG": "Europe/Paris", "FRA": "Europe/Berlin",
        "MUC": "Europe/Berlin", "AMS": "Europe/Amsterdam", "MAD": "Europe/Madrid", "BCN": "Europe/Madrid",
        "FCO": "Europe/Rome", "ZRH": "Europe/Zurich", "VIE": "Europe/Vienna", "CPH": "Europe/Copenhagen",
        "JFK": "America/New_York", "EWR": "America/New_York", "BOS": "America/New_York", "IAD": "America/New_York",
        "ORD": "America/Chicago", "DFW": "America/Chicago", "DEN": "America/Denver",
        "LAX": "America/Los_Angeles", "SFO": "America/Los_Angeles", "SEA": "America/Los_Angeles",
        "YYZ": "America/Toronto", "YVR": "America/Vancouver", "SYD": "Australia/Sydney", "MEL": "Australia/Melbourne",
        "BNE": "Australia/Brisbane", "PER": "Australia/Perth", "AKL": "Pacific/Auckland",
    ]
}
