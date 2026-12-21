import Foundation

// Reading a Transitous (MOTIS 2) `/api/v6/plan` response into journey legs. Pure: no network, no
// clock. The app builds the request and hands the response body to `TransitousPlan.routes`.
// See docs/TRANSITOUS.md for the response shape and the data-quality notes.

/// A journey found by a router: the route to show first and the others to switch to.
public struct TransitousRoutes: Sendable, Hashable {
    /// The chosen route.
    public var legs: [JourneyLeg]
    /// The other itineraries, fastest first.
    public var others: [[JourneyLeg]]

    public init(legs: [JourneyLeg], others: [[JourneyLeg]] = []) {
        self.legs = legs
        self.others = others
    }
}

public enum TransitousPlan {
    /// WALK legs shorter than this between two rides only join two names of one station.
    public static let stationWalkMeters = 60.0
    /// An itinerary this much slower than the fastest is not considered for "fewest transfers".
    public static let toleranceSeconds = 600.0

    // MARK: Response model (only what is used)

    struct Response: Decodable {
        var itineraries: [Itinerary]?
    }

    struct Itinerary: Decodable {
        var duration: Double?
        var startTime: String?
        var endTime: String?
        var transfers: Int?
        var legs: [Leg]?
    }

    struct Place: Decodable {
        var name: String?
        var stopId: String?
        var lat: Double?
        var lon: Double?
        var tz: String?
        var arrival: String?
        var scheduledArrival: String?
    }

    struct Geometry: Decodable {
        var points: String?
        var precision: Int?
    }

    struct Leg: Decodable {
        var mode: String?
        var from: Place?
        var to: Place?
        var duration: Double?
        var startTime: String?
        var endTime: String?
        var scheduledStartTime: String?
        var scheduledEndTime: String?
        var distance: Double?
        var routeColor: String?
        var routeTextColor: String?
        var routeShortName: String?
        var routeLongName: String?
        var displayName: String?
        var headsign: String?
        var agencyName: String?
        var intermediateStops: [Place]?
        var legGeometry: Geometry?
        var cancelled: Bool?
    }

    // MARK: Public entry point

    /// Reads a response body. Throws only when the body is not a plan at all; returns nil when it
    /// holds no usable itinerary. The chosen itinerary is the one with the fewest transfers among
    /// those within ten minutes of the fastest (ties: the quicker one); the rest follow fastest first.
    ///
    /// For an arrive-by plan (`arriveBy`, the request's `time` with `arriveBy=true`) Transitous
    /// answers every itinerary of a window that ends at that time, earliest arrival first. The
    /// chosen one then arrives by `arriveBy` (a minute's slack; any when none does) and leaves
    /// latest: the fewest transfers among those leaving within ten minutes of the latest
    /// departure (ties: the later departure, then the quicker). The rest follow latest departure first.
    public static func routes(
        from data: Data, itemId: String, origin: JourneyStop, destination: JourneyStop,
        defaultZone: String = "Asia/Tokyo", arriveBy: Date? = nil
    ) throws -> TransitousRoutes? {
        let response = try JSONDecoder().decode(Response.self, from: data)
        let usable: [(itinerary: Itinerary, seconds: Double)] = (response.itineraries ?? []).compactMap { itinerary in
            guard let legs = itinerary.legs, !legs.isEmpty, !legs.contains(where: { $0.cancelled == true && $0.mode?.uppercased() != "WALK" }) else { return nil }
            return (itinerary, seconds(of: itinerary))
        }
        guard !usable.isEmpty else { return nil }
        let byTime = usable.enumerated().sorted { ($0.element.seconds, $0.offset) < ($1.element.seconds, $1.offset) }
        let fastest = byTime[0].element.seconds
        var chosenIndex = byTime
            .filter { $0.element.seconds <= fastest + toleranceSeconds }
            .min { a, b in
                let ta = a.element.itinerary.transfers ?? Int.max, tb = b.element.itinerary.transfers ?? Int.max
                if ta != tb { return ta < tb }
                return (a.element.seconds, a.offset) < (b.element.seconds, b.offset)
            }!.offset
        var order = byTime.map(\.offset)
        if let arriveBy, let choice = arriveByChoice(usable.map(\.itinerary), seconds: usable.map(\.seconds), arriveBy: arriveBy) {
            chosenIndex = choice.chosen
            order = choice.order
        }
        func map(_ itinerary: Itinerary) -> [JourneyLeg] {
            legs(of: itinerary, itemId: itemId, origin: origin, destination: destination, defaultZone: defaultZone)
        }
        let chosen = map(usable[chosenIndex].itinerary)
        guard !chosen.isEmpty else { return nil }
        var others: [[JourneyLeg]] = []
        for offset in order where offset != chosenIndex {
            let mapped = map(usable[offset].itinerary)
            if !mapped.isEmpty, mapped != chosen, !others.contains(mapped) { others.append(mapped) }
        }
        return TransitousRoutes(legs: chosen, others: others)
    }

    /// The arrive-by choice (see `routes`): the chosen itinerary's index and every index, latest
    /// departure first. Nil when an itinerary has no readable start time.
    static func arriveByChoice(
        _ itineraries: [Itinerary], seconds: [Double], arriveBy: Date
    ) -> (chosen: Int, order: [Int])? {
        let starts = itineraries.map { instant($0.startTime) }
        guard !starts.contains(where: { $0 == nil }) else { return nil }
        let indices = Array(itineraries.indices)
        let ends = indices.map { instant(itineraries[$0].endTime) ?? starts[$0]!.addingTimeInterval(seconds[$0]) }
        let inTime = indices.filter { ends[$0].timeIntervalSince(arriveBy) <= 60 }
        let pool = inTime.isEmpty ? indices : inTime
        let latest = pool.map { starts[$0]! }.max()!
        let chosen = pool
            .filter { latest.timeIntervalSince(starts[$0]!) <= toleranceSeconds }
            .min { a, b in
                let ta = itineraries[a].transfers ?? Int.max, tb = itineraries[b].transfers ?? Int.max
                if ta != tb { return ta < tb }
                if starts[a]! != starts[b]! { return starts[a]! > starts[b]! }
                return (seconds[a], a) < (seconds[b], b)
            }!
        let order = indices.sorted { a, b in
            if starts[a]! != starts[b]! { return starts[a]! > starts[b]! }
            return (seconds[a], a) < (seconds[b], b)
        }
        return (chosen, order)
    }

    // MARK: Itinerary to legs

    static func seconds(of itinerary: Itinerary) -> Double {
        if let duration = itinerary.duration { return duration }
        if let start = instant(itinerary.startTime), let end = instant(itinerary.endTime) { return end.timeIntervalSince(start) }
        return .greatestFiniteMagnitude
    }

    static func legs(
        of itinerary: Itinerary, itemId: String, origin: JourneyStop, destination: JourneyStop, defaultZone: String
    ) -> [JourneyLeg] {
        let raw = itinerary.legs ?? []
        var result: [JourneyLeg] = []
        var pendingChange: String?
        // For the route check: where the last ride ended and the walking since, as the router wrote it.
        var lastRideEnd: String?
        var walked: (meters: Double, seconds: Double)?
        for (index, leg) in raw.enumerated() {
            let isTransit = leg.mode?.uppercased() != "WALK"
            if !isTransit {
                let previousIsRide = index > 0 && raw[index - 1].mode?.uppercased() != "WALK"
                let nextIsRide = index + 1 < raw.count && raw[index + 1].mode?.uppercased() != "WALK"
                if lastRideEnd != nil {
                    let before = walked ?? (0, 0)
                    walked = (before.meters + walkMeters(leg), before.seconds + (leg.duration ?? 0))
                }
                if previousIsRide, nextIsRide, walkMeters(leg) < stationWalkMeters {
                    pendingChange = cleanStationName(leg.from?.name ?? raw[index - 1].to?.name ?? "")
                    continue
                }
            }
            let id = "\(itemId)#\(result.count + 1)"
            if isTransit {
                var ride = rideLeg(leg, id: id, defaultZone: defaultZone)
                if let change = pendingChange, !change.isEmpty { ride.notes = "Change at \(change)" }
                if let end = lastRideEnd {
                    ride.transfer = TransferHint(
                        arrivalName: end, departureName: rawName(leg.from?.name),
                        walkMeters: walked?.meters, walkSeconds: walked?.seconds)
                }
                pendingChange = nil
                lastRideEnd = rawName(leg.to?.name)
                walked = nil
                result.append(ride)
            } else {
                var walk = walkLeg(leg, id: id)
                if index == 0 { walk.from = origin }
                if index == raw.count - 1 { walk.to = destination }
                result.append(walk)
            }
        }
        return result
    }

    /// A station name as the router wrote it (width normalised, white space tidied, case kept).
    static func rawName(_ name: String?) -> String { clean(TransitNames.normalizeWidth(name ?? "")) }

    private static func walkMeters(_ leg: Leg) -> Double {
        if let distance = leg.distance { return distance }
        if let a = leg.from, let b = leg.to, let alat = a.lat, let alon = a.lon, let blat = b.lat, let blon = b.lon {
            return greatCircleMeters(fromLat: alat, fromLon: alon, toLat: blat, toLon: blon)
        }
        return (leg.duration ?? 0) * 1.2
    }

    private static func stop(_ place: Place?, isStation: Bool) -> JourneyStop? {
        guard let place else { return nil }
        let name = cleanStationName(place.name ?? "")
        return JourneyStop(name: name, lat: place.lat, lon: place.lon, isStation: isStation)
    }

    private static func walkLeg(_ leg: Leg, id: String) -> JourneyLeg {
        func isEnd(_ place: Place?) -> Bool { place?.stopId == nil }
        var minutes: Int?
        if let duration = leg.duration { minutes = max(1, Int((duration / 60).rounded())) }
        return JourneyLeg(
            id: id, kind: .walk, source: .router,
            from: stop(leg.from, isStation: !isEnd(leg.from)), to: stop(leg.to, isStation: !isEnd(leg.to)),
            minutes: minutes, polyline: leg.legGeometry?.points, polylinePrecision: leg.legGeometry.flatMap { $0.points == nil ? nil : ($0.precision ?? 6) })
    }

    private static func rideLeg(_ leg: Leg, id: String, defaultZone: String) -> JourneyLeg {
        let fromZone = leg.from?.tz ?? defaultZone
        let toZone = leg.to?.tz ?? fromZone
        let start = instant(leg.scheduledStartTime ?? leg.startTime)
        let end = instant(leg.scheduledEndTime ?? leg.endTime)
        var minutes: Int?
        if let start, let end { minutes = max(0, Int((end.timeIntervalSince(start) / 60).rounded())) }
        else if let duration = leg.duration { minutes = max(0, Int((duration / 60).rounded())) }
        return JourneyLeg(
            id: id, kind: .ride, source: .router,
            from: stop(leg.from, isStation: true), to: stop(leg.to, isStation: true),
            line: lineName(short: leg.routeShortName, display: leg.displayName, long: leg.routeLongName, agency: leg.agencyName)
                ?? fallbackLineName(mode: leg.mode),
            lineColor: hexColor(leg.routeColor),
            direction: leg.headsign.flatMap(tidyHeadsign),
            stops: leg.intermediateStops?.count, minutes: minutes,
            departs: start.flatMap { LocalTime(instant: $0, zone: fromZone) },
            arrives: end.flatMap { LocalTime(instant: $0, zone: toZone) },
            polyline: leg.legGeometry?.points, polylinePrecision: leg.legGeometry.flatMap { $0.points == nil ? nil : ($0.precision ?? 6) },
            lineTextColor: hexColor(leg.routeTextColor), operatorName: leg.agencyName?.nonBlank.map(operatorName),
            intermediateStops: (leg.intermediateStops ?? []).compactMap { place in
                guard var stop = stop(place, isStation: true), !stop.name.isEmpty else { return nil }
                stop.arrives = instant(place.scheduledArrival ?? place.arrival)
                    .flatMap { LocalTime(instant: $0, zone: place.tz ?? fromZone) }
                return stop
            })
    }

    // MARK: Naming

    /// "Keisei Skyliner" over a feed id such as `1687091`: the short name unless it is all digits
    /// or longer than 12 characters, then the display name, the long name (each unless it is only
    /// digits), then the operator's name in English; the short name again only when nothing else
    /// is left. Full-width characters are made ordinary and Japanese operator names English.
    public static func lineName(short: String?, display: String?, long: String?, agency: String?) -> String? {
        let short = short.map(clean)?.nonBlank
        let isNumber: (String) -> Bool = { $0.allSatisfy(\.isNumber) }
        // A line code of one or two characters ("G", "KO") says little when the feed also has the
        // line's name ("Tokyo Metro Ginza Line"): the name is shown.
        if let short, short.count <= 2, !isNumber(short), let long = long.map(clean)?.nonBlank, long.count >= 6, !isNumber(long) {
            return operatorName(long)
        }
        if let short, !isNumber(short), short.count <= 12 { return short }
        if let display = display.map(clean)?.nonBlank, !isNumber(display) { return operatorName(display) }
        if let long = long.map(clean)?.nonBlank, !isNumber(long) { return operatorName(long) }
        if let agency = agency.map(clean)?.nonBlank { return operatorName(agency) }
        return short
    }

    /// An operator or line name for display: width normalised, tidied, Japanese operators in English.
    public static func operatorName(_ name: String) -> String {
        TransitNames.englishOperator(clean(TransitNames.normalizeWidth(name)))
    }

    /// For a ride with no usable name at all. Mode `OTHER` is how a router writes a monorail, a
    /// cable car or a ferry; the mode is never used to say which line it is.
    static func fallbackLineName(mode: String?) -> String? {
        mode?.uppercased() == "OTHER" ? "Monorail" : nil
    }

    /// Trims and collapses runs of white space.
    static func clean(_ text: String) -> String {
        TransitNames.normalizeWidth(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Acronyms kept in capitals when an all-capitals name is converted to title case.
    static let acronyms: Set<String> = ["JR", "TX", "NHK", "IC", "LRT", "BRT", "JA", "UCLA", "ANA", "JAL", "TV", "ID"]

    /// A station name for display: trimmed, white space collapsed, full-width characters made
    /// ordinary, and an all-capitals ("SHIN-OSAKA") or all-lowercase ("shin-osaka") name converted
    /// to title case ("Shin-Osaka"), keeping acronyms such as JR.
    public static func cleanStationName(_ name: String) -> String {
        let text = clean(name)
        guard text.contains(where: \.isLetter) else { return text }
        let allCaps = text == text.uppercased() && text != text.lowercased()
        let allLower = text == text.lowercased() && text != text.uppercased()
        return allCaps || allLower ? titleCase(text) : text
    }

    static func titleCase(_ text: String) -> String {
        var result = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            if acronyms.contains(word.uppercased()) { result += word.uppercased() }
            else { result += word.prefix(1).uppercased() + word.dropFirst().lowercased() }
            word = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber { word.append(ch) } else { flush(); result.append(ch) }
        }
        flush()
        return result
    }

    /// A stored headsign as shown on screen: a bracketed service type reads "(Express)", not
    /// "[Express]". Display only; the stored text keeps its brackets.
    public static func displayHeadsign(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    /// A headsign for display. An all-capitals one becomes title case; a bracketed service type
    /// is kept ("Shinjuku [Limited Express]"): spaces inside the brackets are removed and one
    /// space separates it from the name.
    public static func tidyHeadsign(_ text: String) -> String? {
        var text = clean(text)
        guard !text.isEmpty else { return nil }
        // Japanese feeds write the service type first, in round brackets: "(Local) Shibuya" is
        // "Shibuya [Local]".
        if text.hasPrefix("("), let close = text.firstIndex(of: ")") {
            let kind = text[text.index(after: text.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            let rest = text[text.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if !kind.isEmpty, !rest.isEmpty { text = rest + " [" + kind + "]" }
        }
        // Split into the name parts and the bracketed service types.
        var parts: [(text: String, bracketed: Bool)] = []
        var buffer = ""
        var inside = false
        for ch in text {
            if ch == "[", !inside {
                parts.append((buffer, false)); buffer = ""; inside = true
            } else if ch == "]", inside {
                parts.append((buffer, true)); buffer = ""; inside = false
            } else {
                buffer.append(ch)
            }
        }
        if inside { parts.append(("[" + buffer, false)) } else { parts.append((buffer, false)) }
        let outside = parts.filter { !$0.bracketed }.map(\.text).joined()
        let shout = outside.contains(where: \.isLetter) && outside == outside.uppercased() && outside != outside.lowercased()
        let pieces: [String] = parts.compactMap { part in
            let value = part.text.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { return nil }
            return part.bracketed ? "[" + clean(value) + "]" : (shout ? titleCase(value) : value)
        }
        return clean(pieces.joined(separator: " ")).nonBlank
    }

    /// `"FF0000"` or `"#ff0000"` to `"#FF0000"`; nil for anything else.
    static func hexColor(_ text: String?) -> String? {
        guard var text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, text.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + text.uppercased()
    }

    // MARK: Times

    static func instant(_ text: String?) -> Date? {
        guard let text else { return nil }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    // MARK: Request

    /// The query string, written by hand: the comma in `lat,lon` must not be percent-encoded
    /// (Transitous answers 404 to `%2C`). `time` is UTC with `Z`.
    ///
    /// `longWalks` is the one retry when nothing was found: walking limits at each end of 1800 s
    /// instead of 1200 s. `arriveBy` makes `time` the latest arrival (`arriveBy=true`): Transitous
    /// then answers the itineraries arriving in the 15 minutes up to it (checked live 17 Nov 2026).
    public static func requestQuery(
        from: JourneyCoordinate, to: JourneyCoordinate, at time: Date, longWalks: Bool = false, arriveBy: Bool = false
    ) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let stamp = formatter.string(from: time)
        func coordinate(_ c: JourneyCoordinate) -> String { String(format: "%.6f,%.6f", c.lat, c.lon) }
        return "fromPlace=\(coordinate(from))&toPlace=\(coordinate(to))&time=\(stamp)"
            + (arriveBy ? "&arriveBy=true" : "")
            + "&numItineraries=3&language=en&maxPreTransitTime=\(longWalks ? 1800 : 1200)&maxPostTransitTime=\(longWalks ? 1800 : 1200)"
    }
}
