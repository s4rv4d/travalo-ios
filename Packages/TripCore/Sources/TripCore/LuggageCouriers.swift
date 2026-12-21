import Foundation

// Courier counters near a stay, for "Send bags ahead": pure helpers for classifying search
// results by name, deduping them, sorting by distance and building a one-line Japanese address.
// The MapKit search itself lives in the app (`CourierFinder`).

public enum CourierKind: String, Sendable, Hashable {
    case yamato, sagawa, konbini

    public var isCourier: Bool { self != .konbini }
    public var label: String {
        switch self {
        case .yamato: "Yamato"
        case .sagawa: "Sagawa"
        case .konbini: "Konbini — can usually send TA-Q-BIN, ask at the counter"
        }
    }
}

/// One counter found near a stay.
public struct CourierCounter: Sendable, Hashable, Identifiable {
    public var name: String
    public var kind: CourierKind
    public var lat: Double
    public var lon: Double
    /// Metres from the stay.
    public var meters: Double
    public var phone: String?
    /// A single-line address to paste into a booking form, when known.
    public var address: String?

    public init(name: String, kind: CourierKind, lat: Double, lon: Double, meters: Double,
                phone: String? = nil, address: String? = nil) {
        self.name = name; self.kind = kind; self.lat = lat; self.lon = lon
        self.meters = meters; self.phone = phone; self.address = address
    }

    public var id: String { LuggageCouriers.dedupeKey(name: name, lat: lat, lon: lon) }

    /// "650 m" or "1.4 km".
    public var distanceText: String { LuggageCouriers.distanceText(meters) }
}

public enum LuggageCouriers {
    public static let baseRadius = 3000.0
    public static let wideRadius = 6000.0
    public static let maxCounters = 5
    public static let maxKonbini = 2

    /// Search queries for real courier counters, and for konbini.
    public static let courierQueries = ["ヤマト運輸", "Yamato Transport", "クロネコヤマト", "佐川急便"]
    public static let konbiniQueries = ["セブンイレブン", "ファミリーマート"]

    /// What a place is, judged by its name; nil when it is none of the couriers or konbini we list.
    public static func classify(name: String) -> CourierKind? {
        let n = name.lowercased()
        if n.contains("ヤマト") || n.contains("クロネコ") || n.contains("yamato") || n.contains("kuroneko") { return .yamato }
        if n.contains("佐川") || n.contains("sagawa") { return .sagawa }
        if n.contains("セブン") || n.contains("7-eleven") || n.contains("7 eleven") || n.contains("seven-eleven")
            || n.contains("seven eleven") || n.contains("ファミリーマート") || n.contains("ファミマ") || n.contains("familymart")
            || n.contains("family mart") { return .konbini }
        return nil
    }

    /// Same place across queries: lowercase name plus coordinates rounded to ~10 m.
    public static func dedupeKey(name: String, lat: Double, lon: Double) -> String {
        name.lowercased().trimmingCharacters(in: .whitespaces) + String(format: "|%.4f,%.4f", lat, lon)
    }

    /// Search radius in metres: 3 km, widened to 6 km when fewer than 2 counters were found.
    public static func radius(foundCount: Int) -> Double { foundCount < 2 ? wideRadius : baseRadius }

    public static func distanceText(_ meters: Double) -> String {
        meters < 1000 ? "\(max(10, Int((meters / 10).rounded()) * 10)) m" : String(format: "%.1f km", meters / 1000)
    }

    /// Dedupe, keep what is within `radius`, sort by distance and cap. Real couriers come first
    /// (up to `maxCounters`), then at most `maxKonbini` konbini fill the remaining slots, so a
    /// konbini is always listed after the real counters.
    public static func select(_ counters: [CourierCounter], includeKonbini: Bool, radius: Double = wideRadius) -> [CourierCounter] {
        var seen = Set<String>()
        let sorted = counters.filter { $0.meters <= radius && seen.insert($0.id).inserted }
            .sorted { ($0.meters, $0.name) < ($1.meters, $1.name) }
        // Apple Maps often lists one office twice, once by its English name and once by its
        // Japanese one. Same kind within `samePlaceMeters` is one office: keep the English name
        // for reading and the first known (usually Japanese) address for pasting.
        var unique: [CourierCounter] = []
        for counter in sorted {
            if let i = unique.firstIndex(where: { $0.kind == counter.kind && distance($0, counter) < samePlaceMeters }) {
                if isLatin(counter.name) && !isLatin(unique[i].name) { unique[i].name = counter.name }
                if unique[i].address == nil { unique[i].address = counter.address }
                if unique[i].phone == nil { unique[i].phone = counter.phone }
            } else {
                unique.append(counter)
            }
        }
        let couriers = Array(unique.filter { $0.kind.isCourier }.prefix(maxCounters))
        guard includeKonbini else { return couriers }
        return couriers + unique.filter { !$0.kind.isCourier }.prefix(maxKonbini)
    }

    /// Two results of one kind closer than this are the same office.
    public static let samePlaceMeters = 40.0

    private static func distance(_ a: CourierCounter, _ b: CourierCounter) -> Double {
        JourneyCoordinate(lat: a.lat, lon: a.lon).distance(to: JourneyCoordinate(lat: b.lat, lon: b.lon))
    }

    /// Mostly Latin letters, i.e. an English name.
    private static func isLatin(_ name: String) -> Bool {
        let letters = name.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        return Double(letters.filter { $0.isASCII }.count) / Double(letters.count) > 0.8
    }

    /// A single-line Japanese-style address: "〒150-0001 東京都渋谷区神宮前1-2-3".
    /// Falls back to `formatted` (e.g. the placemark's own formatted address) when there are no parts.
    public static func addressLine(postalCode: String?, region: String?, city: String?, ward: String?,
                                   street: String?, formatted: String?) -> String? {
        func clean(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty ?? true) ? nil : t
        }
        let body = [region, city, ward, street].compactMap(clean)
        // Avoid repeating a part that a neighbour already contains (e.g. city "東京都" == region).
        var parts: [String] = []
        for p in body where !parts.contains(where: { $0.contains(p) }) { parts.append(p) }
        if parts.isEmpty { return clean(formatted).map { $0.replacingOccurrences(of: "\n", with: " ") } }
        var line = parts.joined()
        if let zip = clean(postalCode) { line = "〒" + zip.replacingOccurrences(of: "〒", with: "") + " " + line }
        return line
    }

    /// What the user pastes as a delivery address: the office name, then its address.
    public static func copyText(_ counter: CourierCounter) -> String {
        [counter.name, counter.address].compactMap { $0 }.joined(separator: "\n")
    }
}
