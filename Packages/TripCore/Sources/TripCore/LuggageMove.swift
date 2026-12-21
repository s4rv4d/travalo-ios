import Foundation

// "Send bags ahead": when the next stay is in another city (or far away), suitcases can be
// forwarded by Yamato TA-Q-BIN (usually booked through Bounce) to arrive on check-out day.
// Pure logic: which moves to suggest, when to drop the bags, links, the host message and the
// optional reminder. No network, no addresses beyond a city name.

/// A suggestion to forward bags from one stay to the next.
public struct LuggageMove: Sendable, Hashable, Identifiable {
    public var fromBookingId: String
    public var toBookingId: String
    public var fromName: String
    public var toName: String
    /// City (or area) names, never a street address.
    public var fromCity: String
    public var toCity: String
    public var fromLat: Double?
    public var fromLon: Double?
    public var toLat: Double?
    public var toLon: Double?
    public var checkOutDay: CalendarDate
    public var nextCheckInDay: CalendarDate
    /// The day the bags are handed over: the day before check-out.
    public var dropOffDay: CalendarDate
    /// 18:00 on `dropOffDay`, in the from-stay's zone.
    public var dropOffBy: LocalTime
    /// The day the bags arrive at the next stay (check-out day).
    public var arrivalDay: CalendarDate
    /// Check-out and the next check-in fall on the same day: bags travel overnight, so carry a
    /// one-night bag.
    public var sameDayChangeover: Bool

    public init(
        fromBookingId: String, toBookingId: String, fromName: String, toName: String,
        fromCity: String, toCity: String, fromLat: Double? = nil, fromLon: Double? = nil,
        toLat: Double? = nil, toLon: Double? = nil, checkOutDay: CalendarDate, nextCheckInDay: CalendarDate,
        dropOffDay: CalendarDate, dropOffBy: LocalTime, arrivalDay: CalendarDate, sameDayChangeover: Bool
    ) {
        self.fromBookingId = fromBookingId; self.toBookingId = toBookingId
        self.fromName = fromName; self.toName = toName; self.fromCity = fromCity; self.toCity = toCity
        self.fromLat = fromLat; self.fromLon = fromLon; self.toLat = toLat; self.toLon = toLon
        self.checkOutDay = checkOutDay; self.nextCheckInDay = nextCheckInDay
        self.dropOffDay = dropOffDay; self.dropOffBy = dropOffBy
        self.arrivalDay = arrivalDay; self.sameDayChangeover = sameDayChangeover
    }

    public var id: String { fromBookingId + ">" + toBookingId }

    /// Bags arrive before the next check-in (the host must be able to hold them).
    public var arrivesBeforeCheckIn: Bool { arrivalDay < nextCheckInDay }

    /// Distance between the two stays in km, when both have coordinates.
    public var distanceKm: Double? {
        guard let fromLat, let fromLon, let toLat, let toLon else { return nil }
        return JourneyCoordinate(lat: fromLat, lon: fromLon).distance(to: JourneyCoordinate(lat: toLat, lon: toLon)) / 1000
    }
}

public enum LuggageMoves {
    /// Stays further apart than this get a suggestion even within one city name.
    public static let farKm = 20.0
    /// The largest gap between check-out and the next check-in still treated as one move.
    public static let maxGapDays = 3
    public static let dropOffHour = 18
    public static let reminderHour = 17

    public static let bounceFallbackURL = URL(string: "https://bounce.com/luggage-delivery/japan")!
    public static let yamatoGuideURL = URL(string: "https://www.global-yamato.com/en/hands-free-travel/")!

    /// Suggestions for every pair of consecutive (non-cancelled) stays in different cities or far apart.
    public static func moves(in trip: EffectiveTrip) -> [LuggageMove] {
        struct Stay { let booking: Booking; let details: StayDetails; let place: Place? }
        let stays: [Stay] = trip.bookings.values
            .filter { $0.status != .cancelled }
            .compactMap { booking -> Stay? in
                guard case .stay(let details) = booking.details else { return nil }
                return Stay(booking: booking, details: details, place: trip.stayPlace(forBooking: booking.id))
            }
            .sorted { ($0.details.checkIn.instant, $0.booking.id) < ($1.details.checkIn.instant, $1.booking.id) }

        func city(_ stay: Stay) -> String {
            if let day = trip.days.first(where: { $0.date == stay.details.checkIn.day }),
               let last = day.city.components(separatedBy: "/").last?.trimmingCharacters(in: .whitespaces),
               !last.isEmpty {
                // A travel day reads "Tokyo / Kyoto": the stay checked in that day is in the last one.
                return last
            }
            return areaName(address: stay.details.address) ?? stay.details.name
        }

        var result: [LuggageMove] = []
        for (a, b) in zip(stays, stays.dropFirst()) {
            let out = a.details.checkOut.day
            let gap = out.days(until: b.details.checkIn.day)
            guard gap >= 0, gap <= maxGapDays else { continue }
            let fromCity = city(a), toCity = city(b)
            var far = false
            if let p = a.place, let q = b.place, let la = p.lat, let lo = p.lon, let lb = q.lat, let lq = q.lon {
                far = JourneyCoordinate(lat: la, lon: lo).distance(to: JourneyCoordinate(lat: lb, lon: lq)) / 1000 > farKm
            }
            guard far || fromCity.lowercased() != toCity.lowercased() else { continue }
            let dropDay = out.adding(days: -1)
            guard let dropBy = LocalTime(day: dropDay, hour: dropOffHour, minute: 0, zone: a.details.checkOut.zone) else { continue }
            result.append(LuggageMove(
                fromBookingId: a.booking.id, toBookingId: b.booking.id,
                fromName: a.details.name, toName: b.details.name, fromCity: fromCity, toCity: toCity,
                fromLat: a.place?.lat, fromLon: a.place?.lon, toLat: b.place?.lat, toLon: b.place?.lon,
                checkOutDay: out, nextCheckInDay: b.details.checkIn.day, dropOffDay: dropDay, dropOffBy: dropBy,
                arrivalDay: out, sameDayChangeover: gap == 0))
        }
        return result
    }

    /// The move that leaves from this stay booking.
    public static func move(leaving bookingId: String, in trip: EffectiveTrip) -> LuggageMove? {
        moves(in: trip).first { $0.fromBookingId == bookingId }
    }

    /// A city-level name from an address: the last comma part without digits or "Japan".
    public static func areaName(address: String) -> String? {
        let parts = address.split(separator: ",").map { part -> String in
            part.split(separator: " ").filter { word in !word.contains(where: \.isNumber) && word != "〒" }.joined(separator: " ")
        }.filter { !$0.isEmpty && $0.lowercased() != "japan" }
        return parts.last
    }

    // MARK: Links

    private static func rounded(_ value: Double) -> String { String(format: "%.3f", (value * 1000).rounded() / 1000) }

    /// Bounce's delivery page for this route: city names and coordinates rounded to 3 decimals
    /// (about 100 m), never a street address. Falls back to the Japan delivery page without coordinates.
    public static func bounceURL(for move: LuggageMove) -> URL {
        guard let fl = move.fromLat, let fo = move.fromLon, let tl = move.toLat, let to = move.toLon else {
            return bounceFallbackURL
        }
        var c = URLComponents(string: "https://bounce.com/s/delivery")!
        c.queryItems = [
            URLQueryItem(name: "origin", value: move.fromCity),
            URLQueryItem(name: "originLat", value: rounded(fl)),
            URLQueryItem(name: "originLng", value: rounded(fo)),
            URLQueryItem(name: "destination", value: move.toCity),
            URLQueryItem(name: "destinationLat", value: rounded(tl)),
            URLQueryItem(name: "destinationLng", value: rounded(to)),
        ]
        return c.url ?? bounceFallbackURL
    }

    public static func yamatoURL() -> URL { yamatoGuideURL }

    // MARK: Text

    /// "6:00 PM on Sun 23 Nov".
    public static func dropOffText(_ move: LuggageMove) -> String {
        "\(move.dropOffBy.timeText) on \(move.dropOffDay.displayText)"
    }

    /// The plain summary shown at the top of the sheet.
    public static func summary(_ move: LuggageMove) -> String {
        var text = "Drop bags by \(dropOffText(move)) → arrives at \(move.toName) on \(move.arrivalDay.displayText)."
        text += " Pack a bag for one night."
        if move.arrivesBeforeCheckIn { text += " Check-in is \(move.nextCheckInDay.displayText), so the host must hold them." }
        return text
    }

    public static let hostWarning =
        "Ask your host first — Airbnbs often can't receive parcels. If not, send to the nearest Yamato office and pick it up there."

    public static let priceHint =
        "Approx. ¥2,100–4,900 per bag with Bounce, about ¥3,200 per suitcase at a Yamato counter. Prices are approximate."

    /// A short polite English and Japanese message asking the host to accept a TA-Q-BIN delivery.
    public static func hostMessage(_ move: LuggageMove) -> String {
        let en = "Hello! Would it be possible for you to accept a suitcase sent by Yamato TA-Q-BIN? "
            + "It would arrive on \(move.arrivalDay.displayText), before our stay from \(move.nextCheckInDay.displayText). "
            + "If not, no problem, we will collect it from the nearest Yamato office. Thank you!"
        let jp = "お世話になります。\(japaneseDate(move.nextCheckInDay))から宿泊予定の者です。"
            + "ヤマト運輸の宅急便でスーツケースを送りたいのですが、\(japaneseDate(move.arrivalDay))にお届けしてもよろしいでしょうか。"
            + "難しい場合は、営業所で受け取りますのでご安心ください。よろしくお願いいたします。"
        return en + "\n\n" + jp
    }

    /// "11月24日".
    public static func japaneseDate(_ date: CalendarDate) -> String { "\(date.month)月\(date.day)日" }

    // MARK: Reminder

    /// The optional reminder for a move, at 17:00 the day before check-out, or nil once it has passed.
    public static func reminder(for move: LuggageMove, now: Date) -> PlannedNotification? {
        guard let at = LocalTime(day: move.dropOffDay, hour: reminderHour, minute: 0, zone: move.dropOffBy.zone) else { return nil }
        guard at.instant > now else { return nil }
        return PlannedNotification(
            id: "luggage.\(move.id)", kind: .luggageDrop, fireAt: at.instant,
            title: "Drop bags at Yamato by 6 PM",
            body: "Bags for \(move.toName) arrive \(move.arrivalDay.displayText). Pack one night's things.",
            bookingId: move.fromBookingId)
    }

    /// Reminders for the moves whose ids are in `enabled`.
    public static func reminders(for trip: EffectiveTrip, enabled: Set<String>, now: Date) -> [PlannedNotification] {
        guard !enabled.isEmpty else { return [] }
        return moves(in: trip).filter { enabled.contains($0.id) }.compactMap { reminder(for: $0, now: now) }
    }
}
