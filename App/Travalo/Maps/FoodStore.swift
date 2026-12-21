import CoreLocation
import MapKit
import Observation
import TripCore

/// One place Apple Maps found. Held in memory only; nothing about it is saved.
struct FoodPlace: Identifiable {
    let id: String
    let name: String
    let coordinate: CLLocationCoordinate2D
    /// "Ramen" for a ramen search, else Apple's own category ("Restaurant", "Café", "Bakery").
    let category: String?
    let item: MKMapItem

    init(item: MKMapItem, cuisine: String?) {
        let coordinate = item.location.coordinate
        self.item = item
        self.coordinate = coordinate
        name = item.name ?? "Restaurant"
        category = cuisine ?? Self.categoryText(item.pointOfInterestCategory)
        id = "\(item.name ?? "")|\(Int((coordinate.latitude * 20_000).rounded()))|\(Int((coordinate.longitude * 20_000).rounded()))"
    }

    var address: String? {
        let text = item.address?.shortAddress ?? item.address?.fullAddress
        return text?.isEmpty == false ? text : nil
    }
    var phone: String? { item.phoneNumber.flatMap { $0.isEmpty ? nil : $0 } }
    var website: URL? { item.url }

    static func categoryText(_ category: MKPointOfInterestCategory?) -> String? {
        switch category {
        case .some(.restaurant): "Restaurant"
        case .some(.cafe): "Café"
        case .some(.bakery): "Bakery"
        case .some(.foodMarket): "Food market"
        default: nil
        }
    }
}

/// The "Food" layer: restaurants, cafés and bakeries around a point, from Apple MapKit's
/// on-device search. Only the layer switch and the chosen chip are remembered; places are kept in
/// memory for the session (a small cache per area). Coordinates are never logged.
@MainActor
@Observable
final class FoodStore {
    static let layerKey = "foodLayerOn"
    static let filterKey = "foodFilter"
    private static let foodCategories: [MKPointOfInterestCategory] = [.restaurant, .cafe, .bakery]

    @ObservationIgnored private let defaults: UserDefaults

    var isOn: Bool {
        didSet { defaults.set(isOn, forKey: Self.layerKey) }
    }
    var filter: FoodFilter {
        didSet { defaults.set(filter.rawValue, forKey: Self.filterKey) }
    }

    private(set) var places: [FoodPlace] = []
    private(set) var isSearching = false
    /// A short note when nothing could be shown (no results, no signal). Never an alert.
    private(set) var message: String?
    private(set) var lastCentre: CLLocationCoordinate2D?
    private(set) var lastRadius = 0.0
    @ObservationIgnored private var cache: [String: [FoodPlace]] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isOn = defaults.bool(forKey: Self.layerKey)
        filter = defaults.string(forKey: Self.filterKey).flatMap(FoodFilter.init) ?? .all
    }

    func place(id: String) -> FoodPlace? { places.first { $0.id == id } }

    func search(around centre: CLLocationCoordinate2D, radius: Double) async {
        let key = Self.cacheKey(centre, radius, filter)
        let chosen = filter
        lastCentre = centre
        lastRadius = radius
        message = nil
        if let hit = cache[key] {
            places = hit
            if hit.isEmpty { message = "No places found here. Try another chip." }
            return
        }
        isSearching = true
        defer { isSearching = false }
        do {
            let found = try await Self.run(chosen, centre: centre, radius: radius)
            // The chip or area changed while this was running: the newer search wins.
            guard chosen == filter, lastCentre?.latitude == centre.latitude, lastCentre?.longitude == centre.longitude else { return }
            cache[key] = found
            places = found
            if found.isEmpty { message = "No places found here. Try another chip." }
        } catch is CancellationError {
            return
        } catch {
            guard chosen == filter else { return }
            places = []
            message = Self.isEmpty(error) ? "No places found here. Try another chip."
                                          : "Can't search right now. Check your connection."
        }
    }

    private static func isEmpty(_ error: Error) -> Bool {
        (error as? MKError)?.code == .placemarkNotFound
    }

    private static func cacheKey(_ c: CLLocationCoordinate2D, _ radius: Double, _ filter: FoodFilter) -> String {
        "\(Int((c.latitude * 400).rounded()))|\(Int((c.longitude * 400).rounded()))|\(Int(radius / 250))|\(filter.rawValue)"
    }

    private static func run(_ filter: FoodFilter, centre: CLLocationCoordinate2D, radius: Double) async throws -> [FoodPlace] {
        let poiFilter = MKPointOfInterestFilter(including: foodCategories)
        func query(_ text: String) async throws -> [MKMapItem] {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.region = MKCoordinateRegion(center: centre, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
            request.resultTypes = .pointOfInterest
            request.pointOfInterestFilter = poiFilter
            return try await MKLocalSearch(request: request).start().mapItems
        }
        var items: [MKMapItem]
        if let text = filter.query {
            items = try await query(text)
        } else {
            // The points-of-interest request returns only the closest few dozen, which in a dense
            // station area all sit within about 100 m. A "restaurant" search in the region spreads
            // across it, so those results come first and the nearest places fill the rest.
            let request = MKLocalPointsOfInterestRequest(center: centre, radius: radius)
            request.pointOfInterestFilter = poiFilter
            let nearest = try? await MKLocalSearch(request: request).start().mapItems
            let spread = try? await query("restaurant")
            if nearest == nil && spread == nil { throw MKError(.serverFailure) }
            items = (spread ?? []) + (nearest ?? [])
        }
        let origin = CLLocation(latitude: centre.latitude, longitude: centre.longitude)
        var seen: Set<String> = []
        return items
            .filter { $0.name != nil && origin.distance(from: $0.location) <= radius }
            .map { FoodPlace(item: $0, cuisine: filter.cuisineLabel) }
            .filter { seen.insert($0.id).inserted }
            .prefix(FoodRules.maxResults)
            .map { $0 }
    }
}
