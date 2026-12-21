import CoreFoundation
import Foundation
@testable import TripCore

// MARK: - Repo files

enum RepoFiles {
    /// <repo>/Packages/TripCore/Tests/TripCoreTests/Support.swift: drop five path components.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let fixture = root.appendingPathComponent("packs/fixtures/demo-pack.v1.json")
    static let schema = root.appendingPathComponent("packs/schema/trip-pack.v1.schema.json")
}

func loadFixtureData() throws -> Data {
    try Data(contentsOf: RepoFiles.fixture)
}

func loadFixture() throws -> Pack {
    try decodePack(from: loadFixtureData()).pack
}

// MARK: - Builders

func t(_ local: String, _ zone: String = "Asia/Tokyo") -> LocalTime {
    LocalTime(local: local, zone: zone)!
}

func date(_ text: String) -> CalendarDate {
    CalendarDate(text)!
}

func flexible(_ id: String, _ minutes: Int, place: String? = nil, preferred: LocalTime? = nil, kind: ItemKind = .plan) -> PlanItem {
    PlanItem(id: id, kind: kind, title: id, placeId: place, timing: .flexible(minutes: minutes, preferredStart: preferred))
}

func fixed(
    _ id: String, _ start: String, _ end: String? = nil, place: String? = nil, booking: String? = nil,
    kind: ItemKind = .plan, zone: String = "Asia/Tokyo"
) -> PlanItem {
    PlanItem(
        id: id, kind: kind, title: id, placeId: place, bookingId: booking,
        timing: .fixed(start: t(start, zone), end: end.map { t($0, zone) }))
}

/// Places on one meridian so that walking estimates come out as round numbers:
/// A to B is just under 800 m (10 minutes at 80 m per minute), A to N is about 55 m (the 3-minute
/// minimum applies) and A to FAR is about 111 km (beyond the default estimate cap).
let testPlaces: [Place] = [
    Place(id: "A", name: "A", lat: 35.0, lon: 135.0, zone: "Asia/Tokyo"),
    Place(id: "B", name: "B", lat: 35.00719, lon: 135.0, zone: "Asia/Tokyo"),
    Place(id: "N", name: "N", lat: 35.0005, lon: 135.0, zone: "Asia/Tokyo"),
    Place(id: "FAR", name: "FAR", lat: 36.0, lon: 135.0, zone: "Asia/Tokyo"),
    Place(id: "NOCOORDS", name: "No coordinates", zone: "Asia/Tokyo"),
]

func makePack(
    version: Int = 1,
    days: [Day],
    items: [PlanItem],
    bookings: [Booking] = [],
    places: [Place] = testPlaces,
    legs: [TransitLeg] = [],
    documents: [Document] = []
) -> Pack {
    Pack(
        name: "test", version: version, builtAt: Date(timeIntervalSince1970: 1_800_000_000),
        trip: Trip(title: "Test trip", days: days),
        items: items, bookings: bookings, places: places, legs: legs, documents: documents)
}

/// A one-day trip on 2027-05-01 in Tokyo holding `items` in order.
func oneDayTrip(_ items: [PlanItem], bookings: [Booking] = [], legs: [TransitLeg] = []) -> (EffectiveTrip, Day) {
    let day = Day(id: "d1", date: date("2027-05-01"), city: "Test", zone: "Asia/Tokyo", itemIds: items.map(\.id))
    let trip = EffectiveTrip(pack: makePack(days: [day], items: items, bookings: bookings, legs: legs))
    return (trip, trip.days[0])
}

func flightBooking(_ id: String, status: BookingStatus, depart: String, arrive: String) -> Booking {
    Booking(
        id: id, provider: "Test Air", status: status,
        details: .flight(FlightDetails(
            number: "TA 1", from: Airport(iata: "AAA", city: "A"), to: Airport(iata: "BBB", city: "B"),
            scheduledDepart: t(depart), scheduledArrive: t(arrive))))
}

func stayBooking(_ id: String, checkIn: String, checkOut: String, status: BookingStatus = .confirmed) -> Booking {
    Booking(
        id: id, provider: "Test Stay", status: status,
        details: .stay(StayDetails(name: "Stay \(id)", address: "1 Test Street", checkIn: t(checkIn), checkOut: t(checkOut))))
}

// MARK: - A small JSON Schema validator

/// Validates a JSON value against the subset of JSON Schema draft 2020-12 that
/// `trip-pack.v1.schema.json` uses: type, const, enum, required, properties, items, $ref,
/// allOf, anyOf, oneOf, if/then, pattern, minLength, minimum, maximum, dependentRequired.
/// Any other keyword makes validation fail, so the schema cannot silently outgrow this checker.
struct SchemaValidator {
    let root: [String: Any]

    init(data: Data) throws {
        root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    static let annotations: Set<String> = ["$schema", "$id", "$defs", "title", "description"]

    func validate(_ value: Any) -> [String] {
        validate(value, schema: root, path: "$")
    }

    func validate(_ value: Any, schema: [String: Any], path: String) -> [String] {
        var errors: [String] = []
        for (keyword, rule) in schema {
            switch keyword {
            case _ where SchemaValidator.annotations.contains(keyword):
                continue
            case "$ref":
                guard let ref = rule as? String, let target = resolve(ref) else {
                    errors.append("\(path): unresolvable $ref \(rule)")
                    continue
                }
                errors += validate(value, schema: target, path: path)
            case "type":
                let allowed = (rule as? [String]) ?? [(rule as? String) ?? ""]
                if !allowed.contains(where: { matches(value, type: $0) }) {
                    errors.append("\(path): expected \(allowed.joined(separator: " or "))")
                }
            case "const":
                if !equal(value, rule) { errors.append("\(path): expected constant \(rule)") }
            case "enum":
                if !((rule as? [Any]) ?? []).contains(where: { equal(value, $0) }) {
                    errors.append("\(path): \(value) is not one of the allowed values")
                }
            case "required":
                guard let object = value as? [String: Any] else { continue }
                for key in (rule as? [String]) ?? [] where object[key] == nil {
                    errors.append("\(path): missing required '\(key)'")
                }
            case "dependentRequired":
                guard let object = value as? [String: Any], let rules = rule as? [String: [String]] else { continue }
                for (key, needs) in rules where object[key] != nil {
                    for need in needs where object[need] == nil {
                        errors.append("\(path): '\(key)' requires '\(need)'")
                    }
                }
            case "properties":
                guard let object = value as? [String: Any], let properties = rule as? [String: Any] else { continue }
                for (key, subschema) in properties {
                    guard let child = object[key], let subschema = subschema as? [String: Any] else { continue }
                    errors += validate(child, schema: subschema, path: "\(path).\(key)")
                }
            case "items":
                guard let array = value as? [Any], let subschema = rule as? [String: Any] else { continue }
                for (index, element) in array.enumerated() {
                    errors += validate(element, schema: subschema, path: "\(path)[\(index)]")
                }
            case "allOf":
                for subschema in (rule as? [[String: Any]]) ?? [] {
                    errors += validate(value, schema: subschema, path: path)
                }
            case "anyOf":
                let options = (rule as? [[String: Any]]) ?? []
                if !options.contains(where: { validate(value, schema: $0, path: path).isEmpty }) {
                    errors.append("\(path): matches none of anyOf")
                }
            case "oneOf":
                let options = (rule as? [[String: Any]]) ?? []
                let matching = options.filter { validate(value, schema: $0, path: path).isEmpty }.count
                if matching != 1 { errors.append("\(path): matches \(matching) of oneOf, expected exactly 1") }
            case "if":
                guard let condition = rule as? [String: Any] else { continue }
                if validate(value, schema: condition, path: path).isEmpty, let then = schema["then"] as? [String: Any] {
                    errors += validate(value, schema: then, path: path)
                }
            case "then":
                continue
            case "pattern":
                guard let text = value as? String, let pattern = rule as? String else { continue }
                if text.range(of: pattern, options: .regularExpression) == nil {
                    errors.append("\(path): '\(text)' does not match \(pattern)")
                }
            case "minLength":
                guard let text = value as? String, let minimum = rule as? Int else { continue }
                if text.count < minimum { errors.append("\(path): shorter than \(minimum)") }
            case "minimum":
                guard let number = number(value), let minimum = (rule as? NSNumber)?.doubleValue else { continue }
                if number < minimum { errors.append("\(path): \(number) is below \(minimum)") }
            case "maximum":
                guard let number = number(value), let maximum = (rule as? NSNumber)?.doubleValue else { continue }
                if number > maximum { errors.append("\(path): \(number) is above \(maximum)") }
            default:
                errors.append("\(path): schema keyword '\(keyword)' is not supported by the test validator")
            }
        }
        return errors
    }

    private func resolve(_ ref: String) -> [String: Any]? {
        guard ref.hasPrefix("#/") else { return nil }
        var node: Any = root
        for part in ref.dropFirst(2).split(separator: "/") {
            guard let object = node as? [String: Any], let next = object[String(part)] else { return nil }
            node = next
        }
        return node as? [String: Any]
    }

    private func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private func number(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, !isBoolean(value) else { return nil }
        return number.doubleValue
    }

    private func matches(_ value: Any, type: String) -> Bool {
        switch type {
        case "object": return value is [String: Any]
        case "array": return value is [Any]
        case "string": return value is String
        case "null": return value is NSNull
        case "boolean": return isBoolean(value)
        case "number": return number(value) != nil
        case "integer": return number(value).map { $0 == $0.rounded() } ?? false
        default: return false
        }
    }

    private func equal(_ a: Any, _ b: Any) -> Bool {
        if isBoolean(a) != isBoolean(b) { return false }
        guard let a = a as? NSObject, let b = b as? NSObject else { return false }
        return a.isEqual(b)
    }
}
