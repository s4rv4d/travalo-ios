import CoreLocation
import Foundation
import MapKit
import TripCore

/// One result of a place search, kept as plain values so it can be stored and shown later.
struct PlaceMatch: Codable, Equatable, Sendable, Identifiable {
    var name: String
    var formattedAddress: String?
    var latitude: Double
    var longitude: Double
    /// The address named only an area (a ward and a city, say), so the pin is roughly right.
    var isApproximate: Bool
    /// What was searched for.
    var query: String
    /// The person chose this result themselves (the Confirm screen's search), so later lookups
    /// leave it alone.
    var pickedByPerson: Bool? = nil

    var id: String { "\(latitude),\(longitude)|\(name)" }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// Place lookups with Apple's `MKLocalSearch` (free, on Apple's servers, not ours).
///
/// An address is searched as a natural-language address; a venue (a meeting point, an airport) as
/// a point of interest. For a trip in Japan the search is held to Japan
/// (`regionPriority = .required`), so a place name that also exists elsewhere never matches abroad.
@MainActor
enum PlaceLookup {
    enum Kind { case address, venue }

    /// Japan, from Hokkaido to Okinawa.
    static let japan = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 35.0, longitude: 135.5),
        span: MKCoordinateSpan(latitudeDelta: 22, longitudeDelta: 26))

    static func isJapan(zone: String) -> Bool { zone == "Asia/Tokyo" }

    /// Up to `limit` results for a free-text query. `region` narrows a search (a city, the area
    /// around a station or an airport); results outside it are not returned. With no region, a
    /// search in Japan is held to Japan.
    static func search(_ query: String, kind: Kind?, inJapan: Bool, limit: Int = 1,
                       region: MKCoordinateRegion? = nil) async -> [PlaceMatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        switch kind {
        case .address?: request.resultTypes = .address
        case .venue?: request.resultTypes = .pointOfInterest
        case nil: request.resultTypes = [.address, .pointOfInterest]
        }
        if let region {
            request.region = region
            request.regionPriority = .required
        } else if inJapan {
            request.region = japan
            request.regionPriority = .required
        }
        return await withCheckedContinuation { continuation in
            MKLocalSearch(request: request).start { response, _ in
                let matches = (response?.mapItems ?? []).prefix(limit).map { item in
                    PlaceMatch(
                        name: item.name ?? text,
                        formattedAddress: (item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
                            ?? item.address?.fullAddress).map(withoutRepeats),
                        latitude: item.location.coordinate.latitude,
                        longitude: item.location.coordinate.longitude,
                        isApproximate: false, query: text)
                }
                continuation.resume(returning: Array(matches))
            }
        }
    }

    /// The best match for a place: its address first (also the Japanese one), else its name with
    /// the city. A vague address (no block or house number) gives an approximate match. In Japan
    /// the answer is checked (see `resolve`).
    static func lookUp(address: String?, addressJapanese: String? = nil, name: String, city: String?, inJapan: Bool,
                       nameIsSearchable: Bool = true) async -> PlaceMatch? {
        if inJapan {
            return await resolve(address: address, addressJapanese: addressJapanese, name: name, city: city,
                                 nameIsSearchable: nameIsSearchable).match
        }
        for candidate in [address, addressJapanese].compactMap({ $0?.nonEmpty }) {
            var found = await search(candidate, kind: .address, inJapan: inJapan).first
            if found == nil { found = await search(candidate, kind: nil, inJapan: inJapan).first }
            if var match = found {
                // Approximate when the address names only an area, or when what was found is
                // only an area (a postcode or a ward) because the street was not recognised.
                match.isApproximate = isVague(candidate) || isVague(match.formattedAddress ?? match.name)
                return match
            }
        }
        let fallback = [name, city?.nonEmpty].compactMap { $0 }.joined(separator: " ")
        if var match = await search(fallback, kind: .venue, inJapan: inJapan).first {
            // A stay found only by its name is a guess.
            match.isApproximate = !nameIsSearchable
            return match
        }
        return nil
    }

    /// The airport a flight lands at, found by its code or its city: its terminal's own pin when
    /// the terminal is known, else the airport's. Every answer must lie at that airport
    /// (`AirportPins`): terminal names repeat across airports, and "SIN airport terminal 3" held
    /// to Japan once answered Haneda Terminal 3. A listed airport is searched only around its
    /// pin; an unlisted one's terminal must lie near the airport's own answer.
    static func lookUpAirport(_ airport: Airport, inJapan: Bool, arrivalZone: String? = nil) async -> PlaceMatch? {
        let region = AirportPins.pin(for: airport).map {
            MKCoordinateRegion(center: $0.cl, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
        }
        func answers(_ query: String) async -> ([PlaceMatch], [AirportPins.Candidate]) {
            let found = await search(query, kind: .venue, inJapan: inJapan, limit: 5, region: region)
            return (found, found.map { .init(name: $0.name, coordinate: JourneyCoordinate(lat: $0.latitude, lon: $0.longitude)) })
        }
        // The airport itself.
        var airportMatch: PlaceMatch?
        for query in [airport.iata.isEmpty ? nil : "\(airport.iata) airport",
                      airport.city.isEmpty ? nil : "\(airport.city.capitalized) airport"].compactMap({ $0 }) {
            let (found, candidates) = await answers(query)
            if let index = AirportPins.airportPick(candidates, for: airport, arrivalZone: arrivalZone) {
                airportMatch = found[index]
                break
            }
        }
        // Its terminal ("NRT airport terminal 1"): the name must say that terminal, at that airport.
        if let terminal = airport.terminalNumber {
            let reference = airportMatch.map { JourneyCoordinate(lat: $0.latitude, lon: $0.longitude) }
            for query in [airport.iata.isEmpty ? nil : "\(airport.iata) airport terminal \(terminal)",
                          airport.city.isEmpty ? nil : "\(airport.city.capitalized) airport terminal \(terminal)"].compactMap({ $0 }) {
                let (found, candidates) = await answers(query)
                if let index = AirportPins.terminalPick(candidates, for: airport, reference: reference, arrivalZone: arrivalZone) {
                    return found[index]
                }
            }
        }
        return airportMatch
    }

    /// "22-20, Sembon Minami, 22-20, Sembon Minami, Osaka" → "22-20, Sembon Minami, Osaka".
    nonisolated static func withoutRepeats(_ address: String) -> String {
        var seen: Set<String> = []
        return address.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .joined(separator: ", ")
    }

    /// True when an address names no block or house: only a ward, a city, a country.
    /// Postal codes ("151-0071", "〒150-0001") do not count as a block number.
    static func isVague(_ address: String) -> Bool {
        let withoutPostcodes = address
            .replacingOccurrences(of: #"〒?\s*\d{3}-\d{4}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\b\d{5,6}\b"#, with: "", options: .regularExpression)
        return !withoutPostcodes.contains(where: \.isNumber)
    }

    /// "Shibuya, Tokyo" from a full address: the ward and city, without block numbers, postal
    /// code, prefecture word or country.
    static func area(fromAddress address: String) -> String? {
        let countries: Set<String> = ["japan", "日本"]
        var parts: [String] = []
        for raw in address.split(separator: ",") {
            var part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if countries.contains(part.lowercased()) { continue }
            part = part.replacingOccurrences(of: #"〒?\s*\d{3}-\d{4}"#, with: "", options: .regularExpression)
            part = part.replacingOccurrences(of: " Prefecture", with: "")
            part = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.isEmpty || part.contains(where: \.isNumber) { continue }
            if let last = parts.last, last.caseInsensitiveCompare(part) == .orderedSame { continue }
            parts.append(part)
        }
        guard !parts.isEmpty else { return nil }
        return parts.prefix(2).joined(separator: ", ")
    }
}
