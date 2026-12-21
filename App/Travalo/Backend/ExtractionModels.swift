import Foundation

// MARK: - Request

struct KnownBooking: Codable, Sendable {
    var id: String
    var type: String
    var provider: String?
    var reference: String?
    var start: String?
    var end: String?
}

struct ExtractRequest: Encodable, Sendable {
    var kind: String            // "pdf" | "image" | "text"
    var dataBase64: String?
    var mediaType: String?
    var text: String?
    var ocrText: String?
    var known: [KnownBooking]?
    var homeZone: String?
    /// `YYYY-MM-DD`; help the server give a year to dates a document prints without one.
    var tripStart: String?
    var tripEnd: String?
}

// MARK: - Response (decoded tolerantly: unknown fields ignored, bad elements skipped)

/// Decodes to nil instead of throwing, so one bad element does not lose the rest.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

enum FieldValue: Decodable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case dateTime(local: String, zone: String?)
    case date(String)

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let text = try? single.decode(String.self) { self = .string(text); return }
        if let number = try? single.decode(Double.self) { self = .number(number); return }
        struct Object: Decodable { var local: String?; var zone: String?; var date: String? }
        let object = try single.decode(Object.self)
        if let local = object.local { self = .dateTime(local: local, zone: object.zone); return }
        if let date = object.date { self = .date(date); return }
        throw DecodingError.dataCorruptedError(in: single, debugDescription: "unknown field value")
    }

    /// The text a person sees and edits. Date-times read `YYYY-MM-DD HH:MM`.
    var text: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .dateTime(let local, _): return local.replacingOccurrences(of: "T", with: " ")
        case .date(let d): return d
        }
    }

    var zone: String? {
        if case .dateTime(_, let zone) = self, let zone, !zone.isEmpty { return zone }
        return nil
    }
}

struct WrappedField: Decodable, Sendable, Equatable {
    var value: FieldValue?
    var snippet: String?
    var review: Bool
    /// Why the field needs review (server `reason` code); nil when absent or not flagged.
    var reason: String?

    init(value: FieldValue?, snippet: String? = nil, review: Bool = true, reason: String? = nil) {
        self.value = value; self.snippet = snippet; self.review = review; self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case value, snippet, review, reason }

    init(from decoder: Decoder) throws {
        // Tolerate a bare string where a wrapped field is expected.
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            value = .string(text); snippet = nil; review = true
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try? c.decodeIfPresent(FieldValue.self, forKey: .value)
        snippet = try? c.decodeIfPresent(String.self, forKey: .snippet)
        review = (try? c.decodeIfPresent(Bool.self, forKey: .review)) ?? true
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil
    }
}

struct ExtractedBooking: Decodable, Sendable {
    var type: String
    var matchId: String?
    var mergeKey: String
    var fields: [String: WrappedField]

    private enum CodingKeys: String, CodingKey { case type, matchId, mergeKey, fields }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        matchId = try? c.decodeIfPresent(String.self, forKey: .matchId)
        mergeKey = (try? c.decodeIfPresent(String.self, forKey: .mergeKey)) ?? ""
        let raw = (try? c.decodeIfPresent([String: Lossy<WrappedField>].self, forKey: .fields)) ?? [:]
        fields = raw.compactMapValues { $0.value }
    }

    init(type: String, matchId: String?, mergeKey: String, fields: [String: WrappedField]) {
        self.type = type; self.matchId = matchId; self.mergeKey = mergeKey; self.fields = fields
    }
}

struct ExtractedDayItem: Sendable {
    var title: String?
    var time: String?
    var kind: String?
    var place: String?
    var snippet: String?
    var review: Bool
    var reason: String? = nil
}

struct ExtractedDay: Decodable, Sendable {
    var date: WrappedField
    var city: WrappedField
    var items: [ExtractedDayItem]

    private enum CodingKeys: String, CodingKey { case date, city, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try? c.decode(WrappedField.self, forKey: .date)) ?? WrappedField(value: nil)
        city = (try? c.decode(WrappedField.self, forKey: .city)) ?? WrappedField(value: nil)
        let raw = (try? c.decodeIfPresent([Lossy<DayItemWire>].self, forKey: .items)) ?? []
        items = raw.compactMap { $0.value?.item }
    }

    init(date: WrappedField, city: WrappedField, items: [ExtractedDayItem]) {
        self.date = date; self.city = city; self.items = items
    }
}

/// An itinerary item: wrapped `{value: {...}, snippet, review}`; a plain `{title, ...}` is tolerated.
private struct DayItemWire: Decodable {
    var item: ExtractedDayItem

    private struct Inner: Decodable { var title: String?; var time: String?; var kind: String?; var place: String? }
    private enum CodingKeys: String, CodingKey { case value, snippet, review, reason, title, time, kind, place }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.value) {
            let inner = try? c.decodeIfPresent(Inner.self, forKey: .value)
            item = ExtractedDayItem(
                title: inner?.title, time: inner?.time, kind: inner?.kind, place: inner?.place,
                snippet: try? c.decodeIfPresent(String.self, forKey: .snippet),
                review: (try? c.decodeIfPresent(Bool.self, forKey: .review)) ?? true,
                reason: (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil)
        } else {
            item = ExtractedDayItem(
                title: try? c.decodeIfPresent(String.self, forKey: .title),
                time: try? c.decodeIfPresent(String.self, forKey: .time),
                kind: try? c.decodeIfPresent(String.self, forKey: .kind),
                place: try? c.decodeIfPresent(String.self, forKey: .place),
                snippet: nil, review: true)
        }
    }
}

struct ExtractWarning: Sendable, Equatable {
    var code: String
    var message: String
}

struct ExtractResponse: Decodable, Sendable {
    var bookings: [ExtractedBooking]
    var days: [ExtractedDay]
    var warnings: [ExtractWarning]
    var model: String

    private enum CodingKeys: String, CodingKey { case bookings, days, warnings, model }

    private struct WarningWire: Decodable {
        var warning: ExtractWarning
        private enum CodingKeys: String, CodingKey { case code, message }
        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
                warning = ExtractWarning(code: "", message: text)
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            warning = ExtractWarning(
                code: (try? c.decodeIfPresent(String.self, forKey: .code)) ?? "",
                message: (try? c.decodeIfPresent(String.self, forKey: .message)) ?? "")
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookings = ((try? c.decodeIfPresent([Lossy<ExtractedBooking>].self, forKey: .bookings)) ?? []).compactMap { $0.value }
        days = ((try? c.decodeIfPresent([Lossy<ExtractedDay>].self, forKey: .days)) ?? []).compactMap { $0.value }
        warnings = ((try? c.decodeIfPresent([Lossy<WarningWire>].self, forKey: .warnings)) ?? [])
            .compactMap { $0.value?.warning }.filter { !$0.message.isEmpty }
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
    }
}
