import Foundation

/// What the Live Activity shows for the journey leg under way: the leg, how far along it is, when
/// it ends and what comes after. Built on the phone from the trip; no server, no push. Holds no
/// private data (no notes, references or door codes).
public struct LiveLegContent: Codable, Sendable, Hashable {
    /// One leg of the journey, for the bar of segments.
    public struct Segment: Codable, Sendable, Hashable {
        public var kind: String
        public var status: String
        /// A ride's line colour as hex.
        public var color: String?

        public init(kind: String, status: String, color: String? = nil) {
            self.kind = kind
            self.status = status
            self.color = color
        }
    }

    public var itemId: String
    public var legId: String
    public var dayId: String?
    /// "walk", "ride" or "other".
    public var kind: String
    public var symbol: String
    /// "Skyliner to Nippori", "Walk to Ueno Station".
    public var title: String
    /// The second line: "from Narita T1 · for Ueno · 3 stops left".
    public var detail: String?
    public var line: String?
    public var lineColor: String?
    public var direction: String?
    public var toName: String?
    /// Stops still to ride, the person's own included (1: get off at the next stop). Nil when unknown.
    public var stopsLeft: Int?
    /// A ride's departure, when it is still ahead.
    public var departs: Date?
    /// When the leg ends: a ride's arrival, a walk's end from its length.
    public var arrives: Date?
    /// Where the whole journey ends and when.
    public var destination: String
    public var journeyArrives: Date?
    public var legIndex: Int
    public var legCount: Int
    public var segments: [Segment]
    /// The step after this leg ("Walk to Ueno Station", or the place the journey leads to).
    public var nextTitle: String?

    public init(
        itemId: String, legId: String, dayId: String? = nil, kind: String, symbol: String, title: String,
        detail: String? = nil, line: String? = nil, lineColor: String? = nil, direction: String? = nil,
        toName: String? = nil, stopsLeft: Int? = nil, departs: Date? = nil, arrives: Date? = nil,
        destination: String, journeyArrives: Date? = nil, legIndex: Int, legCount: Int, segments: [Segment],
        nextTitle: String? = nil
    ) {
        self.itemId = itemId
        self.legId = legId
        self.dayId = dayId
        self.kind = kind
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.line = line
        self.lineColor = lineColor
        self.direction = direction
        self.toName = toName
        self.stopsLeft = stopsLeft
        self.departs = departs
        self.arrives = arrives
        self.destination = destination
        self.journeyArrives = journeyArrives
        self.legIndex = legIndex
        self.legCount = legCount
        self.segments = segments
        self.nextTitle = nextTitle
    }

    /// The content for the trip's active leg at `now`, or nil when no leg is under way.
    /// `startedAt` is when the person started the leg (a walk without times ends that long
    /// after); `fix` the latest position, for stops left on a ride.
    public static func make(
        trip: EffectiveTrip, now: Date, startedAt: Date? = nil, fix: LocationFix? = nil
    ) -> LiveLegContent? {
        guard let active = trip.activeLeg else { return nil }
        let legs = active.journey.legs
        let leg = active.leg
        let index = active.index
        let day = trip.day(containing: active.itemId)
        let entry = day.flatMap { day in schedule(day, in: trip).entries.first { $0.item.id == active.itemId } }
        let times = WidgetSnapshot.legTimes(legs, journeyStart: entry?.leaveBy)

        // When the leg ends: its own times, else its length from when it was started.
        var arrives = leg.arrives?.instant ?? times[index].end
        if leg.kind != .ride || leg.arrives == nil, let startedAt, let minutes = JourneyRules.minutes(of: leg) {
            arrives = startedAt.addingTimeInterval(TimeInterval(minutes * 60))
        }
        var stopsLeft: Int?
        if leg.kind == .ride {
            if let progress = RideTracking.progress(of: leg, fix: fix, now: now) {
                stopsLeft = progress.stopsToGo
            } else if let departs = leg.departs?.instant, now < departs {
                stopsLeft = leg.stops
            }
        }
        var detail: [String] = []
        if leg.kind == .ride {
            if let from = leg.from?.name, !from.isEmpty, leg.departs.map({ $0.instant > now }) ?? true { detail.append("from \(from)") }
            if let direction = leg.direction?.trimmingCharacters(in: .whitespaces), !direction.isEmpty {
                let lower = direction.lowercased()
                detail.append(lower.hasPrefix("for ") || lower.hasPrefix("toward") ? direction : "toward \(direction)")
            }
            if let stopsLeft { detail.append(stopsLeft == 1 ? "get off next stop" : "\(stopsLeft) stops left") }
        } else if leg.kind == .walk, let minutes = JourneyRules.minutes(of: leg) {
            detail.append("\(minutes) min walk")
        }

        let destination: String = {
            if let item = trip.items[active.itemId] {
                if case .stay(let stay)? = trip.booking(for: item)?.details { return stay.name }
                return trip.destinationPlace(of: item)?.name ?? item.title
            }
            return active.journey.destination.name
        }()
        let nextTitle: String? = index + 1 < legs.count ? WidgetSnapshot.legTitle(legs[index + 1]) : destination
        // The journey ends when its last leg does (from the same per-leg times, else this leg's end).
        let journeyArrives = JourneyRules.timing(of: legs, now: now)?.arrival ?? times.last?.end ?? arrives

        return LiveLegContent(
            itemId: active.itemId, legId: leg.id, dayId: day?.id, kind: leg.kind.rawValue,
            symbol: WidgetSnapshot.legSymbol(leg.kind), title: WidgetSnapshot.legTitle(leg),
            detail: detail.isEmpty ? nil : detail.joined(separator: " · "),
            line: leg.line, lineColor: leg.lineColor, direction: leg.direction, toName: leg.to?.name,
            stopsLeft: stopsLeft, departs: leg.departs.map(\.instant).flatMap { $0 > now ? $0 : nil },
            arrives: arrives, destination: destination, journeyArrives: journeyArrives,
            legIndex: index, legCount: legs.count,
            segments: legs.map { Segment(kind: $0.kind.rawValue, status: $0.status.rawValue, color: $0.kind == .ride ? $0.lineColor : nil) },
            nextTitle: nextTitle)
    }
}
