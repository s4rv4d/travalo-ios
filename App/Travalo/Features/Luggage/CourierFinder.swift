import CoreLocation
import MapKit
import TripCore

/// Finds courier counters near the two stays of a luggage move: drop-off counters (Yamato, Sagawa
/// and a couple of konbini) near the stay being left, and Yamato/Sagawa offices to pick up from
/// near the next stay. MapKit text search, merged, deduped and sorted by `LuggageCouriers`.
@MainActor
@Observable
final class CourierFinder {
    enum Phase: Equatable { case idle, loading, loaded, failed }

    struct Section {
        var phase: Phase = .idle
        var counters: [CourierCounter] = []
    }

    private(set) var dropOff = Section()
    private(set) var pickUp = Section()

    func load(for move: LuggageMove) async {
        #if DEBUG
        if DebugScreenshot.current == .luggageSheet {
            dropOff = Section(phase: .loaded, counters: Self.demoCounters(near: move.fromLat, move.fromLon, drop: true))
            pickUp = Section(phase: .loaded, counters: Self.demoCounters(near: move.toLat, move.toLon, drop: false))
            return
        }
        #endif
        async let drop = search(lat: move.fromLat, lon: move.fromLon, includeKonbini: true)
        async let pick = search(lat: move.toLat, lon: move.toLon, includeKonbini: false)
        let (d, p) = await (drop, pick)
        dropOff = d
        pickUp = p
    }

    private func search(lat: Double?, lon: Double?, includeKonbini: Bool) async -> Section {
        guard let lat, let lon else { return Section() }
        var section = Section(phase: .loading)
        let center = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let queries = LuggageCouriers.courierQueries + (includeKonbini ? LuggageCouriers.konbiniQueries : [])
        var found: [CourierCounter] = []
        var anySucceeded = false
        var radius = LuggageCouriers.baseRadius
        for pass in 0..<2 {
            let (results, ok) = await Self.gather(queries, center: center, radius: radius)
            anySucceeded = anySucceeded || ok
            found = LuggageCouriers.select(found + results, includeKonbini: includeKonbini, radius: radius)
            let widened = LuggageCouriers.radius(foundCount: found.filter { $0.kind.isCourier }.count)
            if pass == 1 || widened == radius { break }
            radius = widened
        }
        section.counters = found
        section.phase = found.isEmpty && !anySucceeded ? .failed : .loaded
        return section
    }

    nonisolated private static func gather(_ queries: [String], center: CLLocationCoordinate2D, radius: Double) async -> ([CourierCounter], Bool) {
        await withTaskGroup(of: [CourierCounter]?.self) { group in
            for query in queries { group.addTask { await run(query, center: center, radius: radius) } }
            var all: [CourierCounter] = []
            var ok = false
            for await part in group { if let part { ok = true; all += part } }
            return (all, ok)
        }
    }

    /// One MapKit query; nil when the request failed.
    nonisolated private static func run(_ query: String, center: CLLocationCoordinate2D, radius: Double) async -> [CourierCounter]? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        return response.mapItems.compactMap { item in
            guard let name = item.name, let kind = LuggageCouriers.classify(name: name) else { return nil }
            let here = item.location
            return CourierCounter(
                name: name, kind: kind, lat: here.coordinate.latitude, lon: here.coordinate.longitude,
                meters: here.distance(from: origin), phone: item.phoneNumber, address: address(of: item))
        }
    }

    nonisolated private static func address(of item: MKMapItem) -> String? {
        let p = item.placemark
        let formatted = item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
            ?? item.address?.fullAddress
        return LuggageCouriers.addressLine(
            postalCode: p.postalCode, region: p.administrativeArea, city: p.locality, ward: p.subLocality,
            street: [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(), formatted: formatted)
    }

    /// Invented counters for the offline screenshot: made-up names, no real phone numbers.
    private static func demoCounters(near lat: Double?, _ lon: Double?, drop: Bool) -> [CourierCounter] {
        let la = lat ?? 35.659, lo = lon ?? 139.700
        func make(_ name: String, _ kind: CourierKind, _ meters: Double, _ dLat: Double, _ dLon: Double) -> CourierCounter {
            CourierCounter(name: name, kind: kind, lat: la + dLat, lon: lo + dLon, meters: meters,
                           phone: kind.isCourier ? "03-0000-0000" : nil,
                           address: kind.isCourier ? "〒100-0000 東京都サンプル区見本1-2-3" : nil)
        }
        var list = [
            make("Yamato Transport Sample Centre", .yamato, 650, 0.004, 0.003),
            make("Sagawa Express Example Depot", .sagawa, 1100, -0.006, 0.005),
            make("Yamato Transport Demo Branch", .yamato, 1800, 0.008, -0.007),
        ]
        if drop { list.append(make("Sample Mart Konbini", .konbini, 280, -0.002, -0.002)) }
        return list
    }
}
