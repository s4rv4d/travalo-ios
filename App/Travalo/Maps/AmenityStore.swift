import CoreLocation
import Foundation
import MapKit
import Observation
import TripCore

/// Public toilets and rubbish bins from OpenStreetMap for the trip's cities (docs/AMENITIES.md),
/// plus the layer's switch and chips. Shown at once from the stored
/// copy (`Application Support/Amenities/amenities.json`) or the snapshot bundled with the app
/// (`amenities.json`, when there is one); while the layer is on the copy is refreshed from the
/// Travalo server (`GET /v1/amenities`), and only when the server cannot be used and the copy is
/// missing, a week old or misses a trip city does the app ask public Overpass directly.
@MainActor
@Observable
final class AmenityStore {
    static let layerKey = "TravaloAmenityLayerOn"
    static let kindsKey = "TravaloAmenityKinds"
    static let serverSource = "travalo-server"
    static let bundledSource = "bundled"
    /// The server's copy changes about once a week; asking costs a `304` when nothing changed.
    static let serverCheckInterval: TimeInterval = 6 * 3600
    /// A failed server or Overpass attempt is not repeated sooner than this.
    static let retryInterval: TimeInterval = 3600

    /// The map layer is shown. Off by default; remembered.
    var isOn: Bool {
        didSet { defaults.set(isOn, forKey: Self.layerKey) }
    }

    /// Which chips are on (Toilets, Bins, Konbini). All on by default; remembered.
    var kinds: Set<AmenityKind> {
        didSet { defaults.set(kinds.map(\.rawValue).sorted(), forKey: Self.kindsKey) }
    }

    private(set) var cache: AmenityCache?
    private(set) var isFetching = false
    private(set) var lastFetchFailed = false
    private var lastServerFailure: Date?
    private var lastOverpassAttempt: (regions: [GeoBox], at: Date)?
    private let file: URL?
    private let defaults: UserDefaults
    @ObservationIgnored private let backend: @MainActor () -> BackendClient?

    init(file: URL? = (try? TripFiles.standard())?.root.appendingPathComponent("Amenities/amenities.json"),
         bundled: URL? = Bundle.main.url(forResource: "amenities", withExtension: "json"),
         defaults: UserDefaults = .standard,
         backend: @escaping @MainActor () -> BackendClient? = { AmenityStore.defaultBackend() }) {
        self.file = file
        self.defaults = defaults
        self.backend = backend
        isOn = defaults.bool(forKey: Self.layerKey)
        if let saved = defaults.stringArray(forKey: Self.kindsKey) {
            kinds = Set(saved.compactMap(AmenityKind.init(rawValue:)))
        } else {
            kinds = Set(AmenityKind.allCases)
        }
        var stored: AmenityCache?
        if let file, let data = try? Data(contentsOf: file) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            stored = try? decoder.decode(AmenityCache.self, from: data)
        }
        let snapshot = bundled.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? AmenityServerCopy.read($0, source: Self.bundledSource) }
        // The newer of the two; an app update can bring a snapshot newer than the stored copy.
        if let snapshot, stored.map({ snapshot.fetchedAt > $0.fetchedAt }) ?? true {
            cache = snapshot.merged(over: stored)
        } else {
            cache = stored
        }
    }

    /// Every toilet and bin held, whatever the chips say.
    var amenities: [Amenity] { cache?.spots ?? [] }

    /// What the chips show: toilets and/or bins.
    var shown: [Amenity] { Amenities.filter(amenities, kinds: kinds) }

    func amenity(id: String) -> Amenity? { cache?.spots.first { $0.id == id } }

    func toggle(_ kind: AmenityKind) {
        if kinds.contains(kind) { kinds.remove(kind) } else { kinds.insert(kind) }
    }

    /// The configured server with the signed-in session, or nil (no server, or signed out).
    static func defaultBackend() -> BackendClient? {
        guard let config = ServerSettings().config, let session = Account.storedSessionToken() else { return nil }
        return BackendClient(config: config, session: session)
    }

    /// The regions this trip wants: its places grouped by city, in Japan.
    static func regions(for trip: EffectiveTrip) -> [GeoBox] {
        MapRegions.regions(around: MapRegions.points(in: trip))
    }

    /// While the layer is on: asks the Travalo server when its copy was last checked over six hours
    /// ago; when the server cannot be used and the copy is missing, a week old or misses a trip
    /// city, asks Overpass directly. A failed attempt is not repeated for an hour.
    func refreshIfNeeded(for trip: EffectiveTrip, now: Date = Date()) async {
        guard isOn, !isFetching else { return }
        #if DEBUG
        // Test hooks: `-TravaloOverpassOffline YES` never sends a request; the amenity screenshots use demo data.
        if UserDefaults.standard.bool(forKey: "TravaloOverpassOffline") || DebugScreenshot.current?.isAmenity == true { return }
        #endif
        isFetching = true
        defer { isFetching = false }

        if let client = backend() {
            if let cache, cache.source == Self.serverSource, let checked = cache.checkedAt,
               now.timeIntervalSince(checked) < Self.serverCheckInterval {
                return
            }
            if lastServerFailure.map({ now.timeIntervalSince($0) >= Self.retryInterval }) ?? true {
                if await refreshFromServer(client, now: now) { return }
                lastServerFailure = now
            }
        }

        let wanted = Self.regions(for: trip)
        guard !wanted.isEmpty else { return }
        if let cache, !cache.needsRefresh(for: wanted, now: now) { return }
        if let last = lastOverpassAttempt, last.regions == wanted, now.timeIntervalSince(last.at) < Self.retryInterval {
            return
        }
        lastOverpassAttempt = (wanted, now)
        do {
            let (result, host) = try await OverpassClient().fetch(AmenityRegions.overpassQuery(wanted, timeoutSeconds: 90)) {
                try? OverpassAmenities.read($0)
            }
            keep(AmenityCache(fetchedAt: now, regions: wanted, spots: result.amenities, source: host).merged(over: cache))
            lastFetchFailed = false
        } catch {
            lastFetchFailed = true
        }
    }

    /// True when the server answered with a copy (or "unchanged" for the one held).
    private func refreshFromServer(_ client: BackendClient, now: Date) async -> Bool {
        let held = cache?.source == Self.serverSource ? cache?.etag : nil
        do {
            let (body, etag) = try await client.amenities(etag: held)
            if let body {
                let fresh = try AmenityServerCopy.read(body, source: Self.serverSource, checkedAt: now, etag: etag)
                keep(fresh.merged(over: cache))
            } else if var current = cache {
                current.checkedAt = now
                keep(current)
            }
            lastFetchFailed = false
            return true
        } catch {
            return false
        }
    }

    private func keep(_ fresh: AmenityCache) {
        cache = fresh
        save(fresh)
    }

    private func save(_ cache: AmenityCache) {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(cache).write(to: file, options: .atomic)
    }

    #if DEBUG
    /// Screenshot hook: a hand-made set around Shibuya, in memory only (never saved).
    func loadDemo(_ amenities: [Amenity], at date: Date = Date()) {
        cache = AmenityCache(fetchedAt: date, regions: [], spots: amenities, source: "demo")
    }
    #endif
}

// MARK: - Konbini

/// One konbini Apple Maps found. Held in memory only.
/// (`@unchecked Sendable`: the `MKMapItem` is never mutated after Apple Maps returns it.)
struct KonbiniPlace: Identifiable, MapSpot, @unchecked Sendable {
    let id: String
    let name: String
    let chain: Konbini.Chain
    let lat: Double
    let lon: Double
    let item: MKMapItem?

    init(id: String, name: String, chain: Konbini.Chain, lat: Double, lon: Double, item: MKMapItem? = nil) {
        self.id = id
        self.name = name
        self.chain = chain
        self.lat = lat
        self.lon = lon
        self.item = item
    }

    init?(item: MKMapItem) {
        guard let name = item.name, let chain = Konbini.chain(forName: name) else { return nil }
        let c = item.location.coordinate
        self.init(id: "konbini|\(chain.rawValue)|\(Int((c.latitude * 20_000).rounded()))|\(Int((c.longitude * 20_000).rounded()))",
                  name: name, chain: chain, lat: c.latitude, lon: c.longitude, item: item)
    }

    var title: String { chain.displayName }
    var address: String? {
        guard let text = item?.address?.shortAddress ?? item?.address?.fullAddress, !text.isEmpty else { return nil }
        return text
    }
    var phone: String? { item?.phoneNumber.flatMap { $0.isEmpty ? nil : $0 } }
}

/// Konbini (7-Eleven, FamilyMart, Lawson) around a point, from Apple MapKit's on-device search in
/// English and Japanese. Searched only while the layer and its Konbini chip are on; cached in
/// memory per area. Nothing is saved and coordinates are never logged.
@MainActor
@Observable
final class KonbiniStore {
    private(set) var places: [KonbiniPlace] = []
    private(set) var isSearching = false
    private(set) var lastFailed = false
    @ObservationIgnored private var cache: [String: [KonbiniPlace]] = [:]
    @ObservationIgnored private var lastKey: String?

    func place(id: String) -> KonbiniPlace? { places.first { $0.id == id } }

    func clear() {
        places = []
        lastKey = nil
        lastFailed = false
    }

    #if DEBUG
    func loadDemo(_ demo: [KonbiniPlace]) { places = demo }
    #endif

    /// A cache cell is about 350 m wide, so small moves of the map reuse the answer.
    static func cacheKey(_ c: CLLocationCoordinate2D, radius: Double) -> String {
        "\(Int((c.latitude * 300).rounded()))|\(Int((c.longitude * 300).rounded()))|\(Int(radius / 250))"
    }

    func search(around centre: CLLocationCoordinate2D, radius: Double) async {
        let key = Self.cacheKey(centre, radius: radius)
        if key == lastKey { return }
        lastKey = key
        if let hit = cache[key] {
            places = merged(places, with: hit)
            return
        }
        isSearching = true
        defer { isSearching = false }
        let found = await Self.run(centre: centre, radius: radius)
        if Task.isCancelled { lastKey = nil; return }
        guard let found else {
            lastFailed = true
            lastKey = nil
            return
        }
        lastFailed = false
        cache[key] = found
        places = merged(places, with: found)
    }

    /// Places already known stay (the map keeps showing konbini from areas just left); new ones are added.
    private func merged(_ old: [KonbiniPlace], with new: [KonbiniPlace]) -> [KonbiniPlace] {
        var seen = Set(new.map(\.id))
        var result = new
        for place in old where seen.insert(place.id).inserted { result.append(place) }
        // Memory stays small on a long walk: the newest area's places come first.
        return Array(result.prefix(300))
    }

    /// Nil when every search failed (no signal); an empty list when there are simply none.
    private static func run(centre: CLLocationCoordinate2D, radius: Double) async -> [KonbiniPlace]? {
        let region = MKCoordinateRegion(center: centre, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        let origin = CLLocation(latitude: centre.latitude, longitude: centre.longitude)
        var items: [MKMapItem] = []
        var anyAnswered = false
        // One search at a time: six small requests, English and Japanese names.
        for term in Konbini.searchTerms {
            if Task.isCancelled { return nil }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = term
            request.region = region
            request.resultTypes = .pointOfInterest
            do {
                items += try await MKLocalSearch(request: request).start().mapItems
                anyAnswered = true
            } catch let error as MKError where error.code == .placemarkNotFound {
                anyAnswered = true
            } catch {
                continue
            }
        }
        guard anyAnswered else { return nil }
        var seen: Set<String> = []
        return items
            .filter { origin.distance(from: $0.location) <= radius * 1.3 }
            .compactMap(KonbiniPlace.init(item:))
            .filter { seen.insert($0.id).inserted }
    }
}
