import CryptoKit
import Foundation
import TripCore

// Public-transport journeys from Transitous (https://transitous.org, MOTIS 2). The rules of use
// are in docs/TRANSITOUS.md: a User-Agent with the app name, version and a contact, no polling,
// light use. Everything that does not touch the network (reading a response, choosing the
// itinerary, naming) lives in TripCore (`TransitousPlan`).

enum TransitousError: Error {
    /// No contact is configured, so Transitous is not called at all.
    case noContact
    case noCoordinates
    case badStatus(Int)
    /// Nothing could be asked or read (also: the debug cache-only mode had no stored answer).
    case noRoute
    /// Transitous answered twice, the second time with longer walking limits, and found no route.
    case noRouteAfterRetry
}

/// The contact for the User-Agent, from `TravaloTransitousContact` (build setting
/// `TRAVALO_TRANSITOUS_CONTACT`). Empty when unset. Never logged or shown.
enum TransitousContact {
    static var value: String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "TravaloTransitousContact") as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("$(") ? "" : trimmed
    }

    static var isConfigured: Bool { !value.isEmpty }
}

/// Plan responses kept on disk for 12 hours, keyed by from, to and the hour of the request.
struct TransitousCache: Sendable {
    static let lifetime: TimeInterval = 12 * 3600
    let directory: URL
    /// How long an answer is used again. The route home asks again within the same hour, from
    /// nearly the same spot, after a train has left, so it keeps answers only briefly.
    var maxAge: TimeInterval = TransitousCache.lifetime

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("transitous", isDirectory: true), maxAge: TimeInterval = TransitousCache.lifetime) {
        self.directory = directory
        self.maxAge = maxAge
    }

    /// `from>to@2026112103` with coordinates rounded to about a metre (callers pass 4-decimal ones) and the hour in UTC.
    static func key(from: JourneyCoordinate, to: JourneyCoordinate, at time: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: time)
        return String(format: "%.5f,%.5f>%.5f,%.5f@%04d%02d%02d%02d", from.lat, from.lon, to.lat, to.lon,
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0)
    }

    private func file(_ key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        return directory.appendingPathComponent(hash + ".json")
    }

    func read(_ key: String, now: Date = Date()) -> Data? {
        let url = file(key)
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
              let saved = values.contentModificationDate, now.timeIntervalSince(saved) < maxAge else { return nil }
        return try? Data(contentsOf: url)
    }

    func write(_ data: Data, for key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
    }
}

/// Plans a journey with Transitous: one `GET /api/v6/plan` per call (none when the answer is
/// cached or no contact is set), 15 seconds at most; a second one when the first found no route.
struct TransitousPlanner: JourneyPlanner {
    static let endpoint = "https://api.transitous.org/api/v6/plan"
    static let timeout: TimeInterval = 15
    /// Counts the requests this install has sent (for the usage policy: 720 a day is the limit).
    static let requestCountKey = "TravaloTransitousRequestCount"

    var contact: String = TransitousContact.value
    var cache = TransitousCache()
    var now: @Sendable () -> Date = { Date() }

    var userAgent: String {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        return "Travalo/\(version) (\(contact))"
    }

    @MainActor
    func plan(_ request: JourneyRequest) async throws -> PlannedJourney {
        guard !contact.isEmpty else { throw TransitousError.noContact }
        guard let rawFrom = request.from.coordinate, let rawTo = request.to.coordinate else {
            throw TransitousError.noCoordinates
        }
        // Coarser coordinates leave the phone: 4 decimals is about 11 m, plenty for routing.
        func coarse(_ c: JourneyCoordinate) -> JourneyCoordinate {
            JourneyCoordinate(lat: (c.lat * 10_000).rounded() / 10_000, lon: (c.lon * 10_000).rounded() / 10_000)
        }
        let from = coarse(rawFrom), to = coarse(rawTo)
        // The step's own time when it has one and it is still ahead (arrive by it for a fixed
        // time, else leave after it), else leave now.
        let current = now()
        var time = current
        var arriveBy = false
        if let planned = request.time, planned.date > current {
            time = planned.date
            arriveBy = planned.arrivalTarget != nil
        }
        // Arrive-by answers are kept apart from depart-after ones for the same hour.
        let key = TransitousCache.key(from: from, to: to, at: time) + (arriveBy ? "<arrive" : "")

        func routes(longWalks: Bool) async throws -> TransitousRoutes? {
            let cacheKey = longWalks ? key + "+walk1800" : key
            let data: Data
            if let cached = cache.read(cacheKey, now: current) {
                data = cached
            } else {
                data = try await fetch(TransitousPlan.requestQuery(from: from, to: to, at: time, longWalks: longWalks,
                                                                   arriveBy: arriveBy))
                cache.write(data, for: cacheKey)
            }
            return try TransitousPlan.routes(from: data, itemId: request.itemId, origin: request.from,
                                             destination: request.to, defaultZone: "Asia/Tokyo",
                                             arriveBy: arriveBy ? time : nil)
        }
        if let found = try await routes(longWalks: false) {
            return PlannedJourney(legs: found.legs, otherRoutes: found.others, usedTransit: true)
        }
        // No route: one more try with 30 minutes of walking allowed at each end (docs/TRANSITOUS.md).
        guard let again = try await routes(longWalks: true) else { throw TransitousError.noRouteAfterRetry }
        return PlannedJourney(legs: again.legs, otherRoutes: again.others, usedTransit: true, retriedNoRoute: true)
    }

    private func fetch(_ query: String) async throws -> Data {
        #if DEBUG
        // Test hook: `-TravaloTransitousCacheOnly YES` never sends a request (cached answers only).
        if UserDefaults.standard.bool(forKey: "TravaloTransitousCacheOnly") { throw TransitousError.noRoute }
        #endif
        // The query is written by hand: the comma in `lat,lon` must stay as it is.
        guard let url = URL(string: Self.endpoint + "?" + query) else { throw TransitousError.noRoute }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: Self.requestCountKey) + 1, forKey: Self.requestCountKey)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw TransitousError.badStatus(status) }
        return data
    }
}
