import Foundation

/// One problem found while decoding or validating a pack.
public struct PackIssue: Sendable, Hashable, Codable, CustomStringConvertible {
    public enum Severity: String, Sendable, Codable {
        /// The pack is usable; something looks off.
        case warning
        /// Data was lost or the pack is inconsistent. A downloaded pack with any error should be
        /// refused and the previous one kept.
        case error
    }

    public enum Code: String, Sendable, Codable {
        /// An array element could not be decoded and was left out.
        case malformedElement
        /// A collection was present but was not an array; it decoded as empty.
        case malformedCollection
        /// Two entities in one collection share an id.
        case duplicateId
        /// An id is referenced but no such entity exists.
        case missingReference
        /// Days are not in strictly ascending date order.
        case daysNotOrdered
        /// An item is listed in more than one day, or twice in one day.
        case itemInMultipleDays
        /// An item exists but no day lists it (warning).
        case itemNotInAnyDay
        /// A zone string is not a known IANA identifier.
        case invalidZone
        /// A fixed item linked to a booking starts at none of the booking's times (warning), so
        /// it will not follow the booking when its times change.
        case bookingTimeMismatch
    }

    public var severity: Severity
    public var code: Code
    /// Where in the pack, for example `items[3]` or `legs[1].steps[2]`.
    public var path: String
    /// The id of the entity concerned, when it could be read.
    public var entityId: String?
    public var message: String

    public init(severity: Severity, code: Code, path: String, entityId: String? = nil, message: String) {
        self.severity = severity
        self.code = code
        self.path = path
        self.entityId = entityId
        self.message = message
    }

    public var description: String {
        let id = entityId.map { " (\($0))" } ?? ""
        return "\(severity.rawValue) \(code.rawValue) at \(path)\(id): \(message)"
    }
}

extension Sequence where Element == PackIssue {
    /// True when any issue is an error, meaning the pack should be refused.
    public var containsErrors: Bool { contains { $0.severity == .error } }
}

/// Why a pack could not be decoded at all. Per-element problems never throw; they are returned
/// as `PackIssue` values.
public enum PackDecodingError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The data is not JSON, or the top level is not an object.
    case malformedJSON(String)
    /// `schema` is a number this build does not read.
    case unsupportedSchema(Int)
    /// A required top-level field (`schema`, `name`, `version`, `builtAt`, `trip`, `trip.title`)
    /// is missing or has the wrong type.
    case invalidEnvelope(String)

    public var description: String {
        switch self {
        case .malformedJSON(let detail): return "The pack is not valid JSON: \(detail)"
        case .unsupportedSchema(let schema): return "Pack schema \(schema) is not supported (expected \(Pack.supportedSchema))"
        case .invalidEnvelope(let detail): return "The pack's top-level fields are invalid: \(detail)"
        }
    }
}
