import Foundation

// "Check this route": a pure check of a planned public-transport journey against what is known
// about it (Apple's transit time, the kind of day it is, where the places really are). It never
// changes a journey; it returns findings the app shows as a small amber badge and a panel in
// plain words. The rules are the ones in docs/TRANSITOUS.md ("Rules for the app's 'Check this
// route' flag"). Router data for Japan is imperfect, and so is geocoding: a warning means "have a
// look", not "this is wrong".

// MARK: - Findings

public enum RouteFindingSeverity: TolerantStringEnum {
    /// Shows the badge.
    case warning
    /// Only appears in the step's details.
    case info
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "warning": self = .warning
        case "info": self = .info
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .warning: return "warning"
        case .info: return "info"
        case .unknown(let value): return value
        }
    }

    public static var knownRawValues: Set<String> { ["warning", "info"] }
}

/// The codes of the findings, stable strings (stored with the journey).
public enum RouteFindingCode {
    public static let totalTime = "total_time_vs_apple"
    public static let noRoute = "no_route"
    public static let longWalk = "long_walk"
    public static let luggageWalk = "luggage_walk"
    public static let tightStationChange = "tight_station_change"
    public static let zeroMeterTransfer = "zero_meter_transfer"
    public static let fastTransferWalk = "fast_transfer_walk"
    public static let limitedExpressHop = "limited_express_hop"
    public static let limitedExpressSurcharge = "limited_express_surcharge"
    public static let intercityNoHighSpeed = "intercity_no_high_speed"
    public static let placeFarFromArea = "place_far_from_area"
    public static let placeOtherBranch = "place_other_branch"
    public static let placeFarFromStation = "place_far_from_station"

    /// The findings about where a place is pinned ("Check this pin").
    public static let pinCodes: Set<String> = [placeFarFromArea, placeOtherBranch, placeFarFromStation]
}

public struct RouteFinding: Codable, Sendable, Hashable, Identifiable {
    public var code: String
    public var severity: RouteFindingSeverity
    /// What is wrong, in a sentence or two of plain words.
    public var message: String
    /// What to do about it.
    public var fix: String
    /// The step (leg id) it is about; nil for the journey as a whole.
    public var legId: String?

    public var id: String { code + "|" + (legId ?? "") }
    public var isWarning: Bool { severity == .warning }

    public init(code: String, severity: RouteFindingSeverity, message: String, fix: String, legId: String? = nil) {
        self.code = code
        self.severity = severity
        self.message = message
        self.fix = fix
        self.legId = legId
    }

    private enum CodingKeys: String, CodingKey { case code, severity, message, fix, legId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        severity = (try? c.decodeIfPresent(RouteFindingSeverity.self, forKey: .severity)) ?? .info
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        fix = (try? c.decodeIfPresent(String.self, forKey: .fix)) ?? ""
        legId = try? c.decodeIfPresent(String.self, forKey: .legId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        try c.encode(severity, forKey: .severity)
        try c.encode(message, forKey: .message)
        try c.encode(fix, forKey: .fix)
        try c.encodeIfPresent(legId, forKey: .legId)
    }
}

/// What the check stored with a journey. Every key but `findings` may be missing.
public struct JourneyCheck: Codable, Sendable, Hashable {
    public var findings: [RouteFinding]
    /// Apple's transit time for the same trip, when it was known.
    public var appleMinutes: Int?
    /// The router found nothing at first and was asked again with longer walking limits.
    public var retriedNoRoute: Bool
    /// Ids of the findings the person marked "Looks right". JSON `dismissed`, written when not empty.
    public var dismissedIds: [String]

    public init(findings: [RouteFinding], appleMinutes: Int? = nil, retriedNoRoute: Bool = false, dismissedIds: [String] = []) {
        self.findings = findings
        self.appleMinutes = appleMinutes
        self.retriedNoRoute = retriedNoRoute
        self.dismissedIds = dismissedIds
    }

    public var warnings: [RouteFinding] { findings.filter(\.isWarning) }
    public var infos: [RouteFinding] { findings.filter { !$0.isWarning } }

    /// The warnings the person has not dismissed: these show the badge.
    public var activeWarnings: [RouteFinding] { warnings.filter { !dismissedIds.contains($0.id) } }
    public var showsBadge: Bool { !activeWarnings.isEmpty }

    /// Findings about one step (the badge on a step's row).
    public func activeWarnings(forLeg legId: String) -> [RouteFinding] { activeWarnings.filter { $0.legId == legId } }
    /// Findings about the journey as a whole.
    public var journeyWideWarnings: [RouteFinding] { activeWarnings.filter { $0.legId == nil } }

    public mutating func dismissAllWarnings() {
        for finding in warnings where !dismissedIds.contains(finding.id) { dismissedIds.append(finding.id) }
    }

    /// A fresh result keeps the dismissals that still apply: a finding the person called right
    /// stays hidden, a new one shows.
    public func carryingDismissals(into fresh: JourneyCheck) -> JourneyCheck {
        var result = fresh
        let ids = Set(fresh.findings.map(\.id))
        result.dismissedIds = dismissedIds.filter { ids.contains($0) }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case findings, appleMinutes, retriedNoRoute
        case dismissedIds = "dismissed"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        findings = c.decodeLossyArray(RouteFinding.self, forKey: .findings, decoder: decoder)
        appleMinutes = try? c.decodeIfPresent(Int.self, forKey: .appleMinutes)
        retriedNoRoute = (try? c.decodeIfPresent(Bool.self, forKey: .retriedNoRoute)) ?? false
        dismissedIds = (try? c.decodeIfPresent([String].self, forKey: .dismissedIds)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(findings, forKey: .findings)
        try c.encodeIfPresent(appleMinutes, forKey: .appleMinutes)
        if retriedNoRoute { try c.encode(true, forKey: .retriedNoRoute) }
        if !dismissedIds.isEmpty { try c.encode(dismissedIds, forKey: .dismissedIds) }
    }
}

// MARK: - Input

/// A place the journey starts or ends at, as geocoded, with where it should be.
public struct RoutePlaceCheck: Sendable, Hashable {
    /// "start" or "destination", as shown in the message.
    public var label: String
    /// The place's name as the trip knows it.
    public var name: String
    public var coordinate: JourneyCoordinate?
    /// What the geocoder was asked for, and what it returned (name), when known.
    public var query: String?
    public var matchedName: String?
    /// Where it should be: texts naming a ward or city ("Shibuya, Tokyo", "kyoto"), most exact first.
    public var expectedAreas: [String]
    /// The station the place's text names ("Shinjuku station - West exit"), where it is.
    public var station: NamedStation?
    /// The owner confirmed or moved the pin: nothing is said about where it is.
    public var isOwnerSet: Bool

    public init(label: String, name: String, coordinate: JourneyCoordinate?, query: String? = nil,
                matchedName: String? = nil, expectedAreas: [String] = [], station: NamedStation? = nil,
                isOwnerSet: Bool = false) {
        self.label = label
        self.name = name
        self.coordinate = coordinate
        self.query = query
        self.matchedName = matchedName
        self.expectedAreas = expectedAreas
        self.station = station
        self.isOwnerSet = isOwnerSet
    }
}

public struct RouteCheckInput: Sendable {
    public var origin: JourneyStop
    public var destination: JourneyStop
    public var legs: [JourneyLeg]
    /// Apple's public-transport time for the same origin, destination and time, when known.
    public var appleTransitMinutes: Int?
    /// A day with a stay check-out and a different next stay: the traveller carries luggage.
    public var isMovingDay: Bool
    /// The router found no route (the legs are then only a fallback plan).
    public var noRoute: Bool
    /// The planner already asked again with `maxPreTransitTime` and `maxPostTransitTime` at 1800 s.
    public var retriedNoRoute: Bool
    /// Walking distances by leg id from Apple's routes, when worked out (better than straight lines).
    public var walkMeters: [String: Double]
    public var places: [RoutePlaceCheck]

    public init(
        origin: JourneyStop, destination: JourneyStop, legs: [JourneyLeg], appleTransitMinutes: Int? = nil,
        isMovingDay: Bool = false, noRoute: Bool = false, retriedNoRoute: Bool = false,
        walkMeters: [String: Double] = [:], places: [RoutePlaceCheck] = []
    ) {
        self.origin = origin
        self.destination = destination
        self.legs = legs
        self.appleTransitMinutes = appleTransitMinutes
        self.isMovingDay = isMovingDay
        self.noRoute = noRoute
        self.retriedNoRoute = retriedNoRoute
        self.walkMeters = walkMeters
        self.places = places
    }
}

// MARK: - Rules

public enum RouteCheck {
    /// A walk longer than this many minutes is flagged.
    public static let longWalkMinutes = 15
    /// On a moving day (luggage), a walk longer than this many metres is flagged.
    public static let movingDayWalkMeters = 1000.0
    /// Totals differing from Apple's by more than this share, or this many minutes, are flagged.
    public static let totalShare = 0.20
    public static let totalMinutes = 15
    /// A share difference smaller than this many minutes is noise on a short trip.
    public static let totalNoiseMinutes = 5
    /// A change of this many minutes or fewer is tight.
    public static let tightChangeMinutes = 3
    /// A transfer walk faster than this (metres per second) is not believable.
    public static let maxWalkSpeed = 1.6
    /// A limited express over this many minutes (or more than this many stops) is not a hop.
    public static let shortHopMinutes = 15
    public static let shortHopStops = 2
    /// An intercity trip longer than this (straight line, kilometres) is expected to use high-speed rail.
    public static let intercityKm = 300.0
    /// A place farther than this from its ward is misplaced (a city adds its own radius).
    public static let placeToleranceMeters = 2000.0
    /// A place whose text names a station and that is pinned farther than this from it is
    /// misplaced. A big station (Shinjuku, Tokyo) spreads its exits wider, so it gets more.
    public static let stationToleranceMeters = 600.0
    public static let bigStationToleranceMeters = 800.0

    public static func stationLimit(for name: String) -> Double {
        TransitNames.isBigStation(name) ? bigStationToleranceMeters : stationToleranceMeters
    }

    public static func check(_ input: RouteCheckInput) -> JourneyCheck {
        var findings: [RouteFinding] = []
        findings += noRouteFindings(input)
        findings += walkFindings(input)
        findings += changeFindings(input)
        findings += expressFindings(input)
        findings += totalTimeFindings(input)
        findings += intercityFindings(input)
        findings += placeFindings(input)
        // Warnings first, in the order of the journey.
        let order = Dictionary(uniqueKeysWithValues: input.legs.enumerated().map { ($1.id, $0) })
        let sorted = findings.enumerated().sorted { a, b in
            let wa = a.element.isWarning ? 0 : 1, wb = b.element.isWarning ? 0 : 1
            if wa != wb { return wa < wb }
            let la = a.element.legId.flatMap { order[$0] } ?? -1, lb = b.element.legId.flatMap { order[$0] } ?? -1
            if la != lb { return la < lb }
            return a.offset < b.offset
        }.map(\.element)
        return JourneyCheck(findings: sorted, appleMinutes: input.appleTransitMinutes, retriedNoRoute: input.retriedNoRoute)
    }

    // MARK: No route

    static func noRouteFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        guard input.noRoute else { return [] }
        let message = input.retriedNoRoute
            ? "No public transport route was found, even after allowing 30 minutes of walking at each end."
            : "No public transport route was found."
        return [RouteFinding(
            code: RouteFindingCode.noRoute, severity: .warning, message: message,
            fix: "Check a bus or a taxi in Apple Maps, or add the steps yourself.")]
    }

    // MARK: Walks

    static func walkMinutes(_ leg: JourneyLeg, _ input: RouteCheckInput) -> Int? {
        if let meters = input.walkMeters[leg.id] { return JourneyRules.walkMinutes(meters: meters) }
        return JourneyRules.minutes(of: leg)
    }

    static func walkMeters(_ leg: JourneyLeg, _ input: RouteCheckInput) -> Double? {
        if let meters = input.walkMeters[leg.id] { return meters }
        if let minutes = leg.minutes, leg.source == .router { return Double(minutes) * JourneyRules.walkMetersPerMinute }
        return leg.straightMeters.map { $0 * 1.25 }
    }

    static func walkFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        let walks = input.legs.filter { $0.kind == .walk }
        let hasRide = input.legs.contains { $0.kind == .ride }
        var result: [RouteFinding] = []
        for leg in walks {
            let minutes = walkMinutes(leg, input), meters = walkMeters(leg, input)
            let destination = leg.to?.name.nonBlank ?? "the next stop"
            let tooLong = (minutes ?? 0) > longWalkMinutes
            let tooFarWithLuggage = input.isMovingDay && (meters ?? 0) > movingDayWalkMeters
            if tooLong || tooFarWithLuggage {
                let distance = meters.map { " (" + distanceText($0) + ")" } ?? ""
                let time = minutes.map { "about \($0) minutes" } ?? "a long way"
                var message = "The walk to \(destination) is \(time)\(distance)"
                message += tooFarWithLuggage && !tooLong ? ", which is far with luggage." : (input.isMovingDay ? ", and you have luggage today." : ".")
                // A walk that is the whole journey is a choice, not a mistake: no badge.
                result.append(RouteFinding(
                    code: RouteFindingCode.longWalk, severity: hasRide ? .warning : .info, message: message,
                    fix: "A bus or a taxi may be easier. Compare in Apple Maps.", legId: leg.id))
            } else if input.isMovingDay, let meters, meters >= 600 {
                result.append(RouteFinding(
                    code: RouteFindingCode.luggageWalk, severity: .info,
                    message: "The walk to \(destination) is \(distanceText(meters)). You will have luggage today.",
                    fix: "A short taxi ride may be worth it.", legId: leg.id))
            }
        }
        return result
    }

    // MARK: Changes

    /// One change between two rides, from the legs between them and the second ride's hint.
    struct Change {
        var from: JourneyLeg
        var to: JourneyLeg
        var arrivalName: String
        var departureName: String
        var walkMeters: Double?
        var walkSeconds: Double?
        var walkLegId: String?
        var layoverMinutes: Int?
    }

    static func changes(_ input: RouteCheckInput) -> [Change] {
        var result: [Change] = []
        var previous: (index: Int, leg: JourneyLeg)?
        for (index, leg) in input.legs.enumerated() where leg.kind == .ride {
            if let previous {
                let between = input.legs[(previous.index + 1)..<index].filter { $0.kind == .walk }
                var change = Change(
                    from: previous.leg, to: leg,
                    arrivalName: leg.transfer?.arrivalName ?? previous.leg.to?.name ?? "",
                    departureName: leg.transfer?.departureName ?? leg.from?.name ?? "")
                if let hint = leg.transfer {
                    change.walkMeters = hint.walkMeters
                    change.walkSeconds = hint.walkSeconds
                } else if between.count == 1, let walk = between.first {
                    change.walkLegId = walk.id
                    // The straight line is a lower bound: it can only under-report the speed.
                    change.walkMeters = input.walkMeters[walk.id] ?? walk.straightMeters ?? walkMeters(walk, input)
                    change.walkSeconds = walkMinutes(walk, input).map { Double($0 * 60) }
                    // Only a router's own figures say how long the walk took.
                    if walk.source != .router, input.walkMeters[walk.id] == nil { change.walkSeconds = nil }
                }
                if let arrives = previous.leg.arrives, let departs = leg.departs {
                    change.layoverMinutes = Int((departs.instant.timeIntervalSince(arrives.instant) / 60).rounded())
                }
                result.append(change)
            }
            previous = (index, leg)
        }
        return result
    }

    static func changeFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        var result: [RouteFinding] = []
        for change in changes(input) {
            let name = TransitousPlan.cleanStationName(change.departureName.nonBlank ?? change.arrivalName)
            let legId = change.to.id
            // Two spellings of one big station and little time to change.
            let spelledDifferently = change.arrivalName != change.departureName
                && TransitNames.stationKey(change.arrivalName) == TransitNames.stationKey(change.departureName)
            if spelledDifferently, TransitNames.isBigStation(change.departureName),
               let layover = change.layoverMinutes, layover <= tightChangeMinutes {
                result.append(RouteFinding(
                    code: RouteFindingCode.tightStationChange, severity: .warning,
                    message: "Only \(max(layover, 0)) min to change at \(name). The two trains use different spellings of the "
                        + "station, so they may be on different levels or far apart.",
                    fix: "Allow more time, or look at the later connection in Apple Maps.", legId: legId))
            }
            if let meters = change.walkMeters, meters == 0, change.arrivalName != "" {
                result.append(RouteFinding(
                    code: RouteFindingCode.zeroMeterTransfer, severity: .warning,
                    message: "The change at \(name) is listed as 0 m of walking, which is rarely true.",
                    fix: "Check the change in Apple Maps and allow time to walk between platforms.", legId: legId))
            }
            if let meters = change.walkMeters, let seconds = change.walkSeconds, meters > 0, seconds > 0,
               meters / seconds > maxWalkSpeed {
                let speed = String(format: "%.1f", meters / seconds)
                result.append(RouteFinding(
                    code: RouteFindingCode.fastTransferWalk, severity: .warning,
                    message: "The change at \(name) needs a walk of \(distanceText(meters)) in \(max(1, Int((seconds / 60).rounded()))) min, "
                        + "about \(speed) m/s: faster than people walk.",
                    fix: "Allow more time, or look at the later connection in Apple Maps.", legId: legId))
            }
        }
        return result
    }

    // MARK: Limited express

    static let limitedExpressWords = ["limited express", "ltd. exp", "ltd exp", "limited-express", "特急", "ltd.express"]

    static func isLimitedExpress(_ leg: JourneyLeg) -> Bool {
        let text = [leg.line, leg.direction, leg.notes].compactMap { $0 }.joined(separator: " ").lowercased()
        return limitedExpressWords.contains { text.contains($0) }
    }

    static func expressFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        var result: [RouteFinding] = []
        for leg in input.legs where leg.kind == .ride && isLimitedExpress(leg) {
            let minutes = JourneyRules.minutes(of: leg)
            let short = (minutes.map { $0 <= shortHopMinutes } ?? false) || (leg.stops.map { $0 <= shortHopStops } ?? false)
            let from = leg.from?.name.nonBlank ?? "the station", to = leg.to?.name.nonBlank ?? "your stop"
            if short {
                let time = minutes.map { " (\($0) min)" } ?? ""
                result.append(RouteFinding(
                    code: RouteFindingCode.limitedExpressHop, severity: .warning,
                    message: "The ride from \(from) to \(to)\(time) is a limited express. It is a short hop, and a limited express "
                        + "usually needs a surcharge ticket.",
                    fix: "Look for an ordinary train on the same stretch in Apple Maps.", legId: leg.id))
            } else {
                result.append(RouteFinding(
                    code: RouteFindingCode.limitedExpressSurcharge, severity: .info,
                    message: "The ride to \(to) is a limited express, which usually needs a surcharge or seat ticket.",
                    fix: "Buy the ticket at the station or in the operator's app.", legId: leg.id))
            }
        }
        return result
    }

    // MARK: Total time

    /// Minutes the whole journey takes, from its timed rides and walks (counted back from the
    /// first timed ride), or the legs' own times added up.
    public static func totalMinutes(of legs: [JourneyLeg], walkMeters: [String: Double] = [:]) -> Int? {
        func minutes(_ leg: JourneyLeg) -> Int? {
            if leg.kind == .walk, let meters = walkMeters[leg.id] { return JourneyRules.walkMinutes(meters: meters) }
            return JourneyRules.minutes(of: leg)
        }
        guard !legs.isEmpty else { return nil }
        if let timing = JourneyRules.timing(of: legs, now: nil, minutes: { $0.kind == .walk ? minutes($0) : nil }) {
            return timing.minutes
        }
        let known = legs.compactMap(minutes)
        return known.count == legs.count ? known.reduce(0, +) : nil
    }

    static func totalTimeFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        guard !input.noRoute, let apple = input.appleTransitMinutes, apple > 0,
              input.legs.contains(where: { $0.kind == .ride && $0.source == .router && $0.departs != nil }),
              let ours = totalMinutes(of: input.legs, walkMeters: input.walkMeters) else { return [] }
        let difference = abs(ours - apple)
        let share = Double(difference) / Double(apple)
        guard difference > totalMinutes || (share > totalShare && difference >= totalNoiseMinutes) else { return [] }
        let direction = ours > apple ? "longer" : "shorter"
        return [RouteFinding(
            code: RouteFindingCode.totalTime, severity: .warning,
            message: "This route takes about \(durationWords(ours)), \(difference) min \(direction) than the \(durationWords(apple)) "
                + "Apple Maps gives for the same trip.",
            fix: "Compare the two in Apple Maps and pick the one that looks right.")]
    }

    // MARK: Intercity

    static let highSpeedWords = [
        "shinkansen", "新幹線", "nozomi", "hikari", "kodama", "mizuho", "sakura", "hayabusa", "hayate", "komachi", "kagayaki",
        "tsurugi", "hakutaka", "asama", "yamabiko", "nasuno", "toki", "tanigawa", "tsubame", "high-speed", "bullet",
    ]

    static func isHighSpeed(_ leg: JourneyLeg) -> Bool {
        let text = [leg.line, leg.direction, leg.operatorName, leg.notes].compactMap { $0 }.joined(separator: " ").lowercased()
        return highSpeedWords.contains { text.contains($0) }
    }

    static func intercityFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        guard !input.noRoute, let meters = input.origin.distance(to: input.destination), meters > intercityKm * 1000,
              input.legs.contains(where: { $0.kind == .ride }),
              !input.legs.contains(where: { $0.kind == .ride && isHighSpeed($0) }) else { return [] }
        return [RouteFinding(
            code: RouteFindingCode.intercityNoHighSpeed, severity: .warning,
            message: "The trip is about \(Int((meters / 1000).rounded())) km in a straight line but uses no high-speed train, "
                + "so it may be slow or have missing connections.",
            fix: "Check for a Shinkansen in Apple Maps.")]
    }

    // MARK: Places

    static let branchWords = ["campus", "branch", "annex", "キャンパス", "支店", "分校", "別館", "分館", "支社", "営業所"]

    /// What stands just before `word` in `text`: the previous word, or up to four characters for
    /// text without spaces.
    static func qualifier(before word: String, in text: String) -> String {
        guard let range = text.range(of: word) else { return "" }
        let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        if let last = before.split(separator: " ").last, before.contains(" ") || before.unicodeScalars.allSatisfy(\.isASCII) {
            return String(last)
        }
        return String(before.suffix(4))
    }

    /// The branch or campus the geocoder matched, when it is not the one asked for. Nil when fine.
    static func otherBranch(query: String?, matched: String?) -> String? {
        guard let matched = matched?.lowercased(), !matched.isEmpty else { return nil }
        let asked = (query ?? "").lowercased()
        for word in branchWords where matched.contains(word) {
            let found = qualifier(before: word, in: matched)
            if !asked.contains(word) { return matched }
            let wanted = qualifier(before: word, in: asked)
            if !wanted.isEmpty, !found.isEmpty, wanted != found { return matched }
        }
        return nil
    }

    static func placeFindings(_ input: RouteCheckInput) -> [RouteFinding] {
        input.places.flatMap(pinFindings)
    }

    /// True when the pin raises nothing to check.
    public static func pinLooksRight(_ place: RoutePlaceCheck) -> Bool {
        !pinFindings(place).contains(where: \.isWarning)
    }

    /// What is wrong with one place's pin ("Check this pin"). Empty when it looks right, and
    /// always for a pin the owner set.
    public static func pinFindings(_ place: RoutePlaceCheck) -> [RouteFinding] {
        guard !place.isOwnerSet else { return [] }
        var result: [RouteFinding] = []
        let label = place.name.nonBlank ?? place.label
        if let coordinate = place.coordinate, let station = place.station {
            let meters = coordinate.distance(to: station.coordinate)
            if meters > stationLimit(for: station.name) {
                let named = station.name.lowercased().contains("station") || station.name.hasSuffix("駅")
                    ? station.name : station.name + " Station"
                result.append(RouteFinding(
                    code: RouteFindingCode.placeFarFromStation, severity: .warning,
                    message: "Check this pin. The \(place.label) \"\(label)\" is at \(named), but the pin is about "
                        + "\(distanceText(meters)) from the station.",
                    fix: "Move the pin to the right exit, or search for the exit or the landmark next to it."))
            }
        }
        if let branch = otherBranch(query: place.query, matched: place.matchedName) {
            result.append(RouteFinding(
                code: RouteFindingCode.placeOtherBranch, severity: .warning,
                message: "The \(place.label) \"\(label)\" was matched to \"\(TransitousPlan.cleanStationName(branch).capitalized)\", "
                    + "which may be another campus or branch.",
                fix: "Check the pin on the map and search again with the full address."))
        }
        if let coordinate = place.coordinate, let area = TransitNames.area(in: place.expectedAreas) {
            let meters = coordinate.distance(to: area.center)
            let limit = area.radiusMeters + (area.isWard ? 0 : placeToleranceMeters)
            if meters > limit, meters > placeToleranceMeters {
                let areaName = (area.names.first ?? "").capitalized
                result.append(RouteFinding(
                    code: RouteFindingCode.placeFarFromArea, severity: .warning,
                    message: "The \(place.label) \"\(label)\" is pinned about \(distanceText(meters)) from \(areaName), "
                        + "where it should be. The pin may be in the wrong spot.",
                    fix: "Check the pin and search again with the address written as number-number, town, ward."))
            }
        }
        return result
    }

    // MARK: Words

    static func distanceText(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000) : "\(Int((meters / 10).rounded()) * 10) m"
    }

    static func durationWords(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : (minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min")
    }
}

// MARK: - Trip context

extension EffectiveTrip {
    /// A day with a stay check-out and a different next stay: the traveller carries luggage
    /// between the two places. (A check-out with no stay to go to, or a check-in with no
    /// check-out, is not a moving day.)
    public func isMovingDay(_ day: Day) -> Bool {
        let steps = items(on: day).compactMap { item in stayRole(of: item).map { ($0, item.bookingId) } }
        let leaving = Set(steps.filter { $0.0 == .leave }.compactMap(\.1))
        guard !leaving.isEmpty else { return false }
        return steps.contains { $0.0 == .goTo && $0.1 != nil && !leaving.contains($0.1!) }
    }
}
