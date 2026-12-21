import Foundation

/// The owner's overlay (`edits.json`). The base pack is never changed; `apply(_:to:)` merges
/// the two into an `EffectiveTrip` every time either changes.
///
/// JSON keys: `schema`, `items` (overrides keyed by item id), `bookings` (overrides keyed by
/// booking id), `addedItems`, `addedBookings`, `deletedItemIds`, `dayOrder` (day id to item ids).
/// Every key is optional when reading.
///
/// Change it through the mutating helpers in `EditMutations.swift`; they keep it consistent.
public struct Edits: Codable, Sendable, Hashable {
    public var schema: Int
    /// Overrides for pack items, keyed by item id.
    public var items: [String: ItemEdit]
    /// Overrides for pack bookings, keyed by booking id.
    public var bookings: [String: BookingEdit]
    /// Items the owner created, each with the day it sits in.
    public var addedItems: [AddedItem]
    /// Bookings the owner created.
    public var addedBookings: [Booking]
    /// Pack items the owner removed.
    public var deletedItemIds: [String]
    /// The owner's item order per day id. Days without an entry use the pack's order.
    public var dayOrder: [String: [String]]
    /// How the person gets to an item, by item id (see `Journey`). Leg statuses live here.
    public var journeys: [String: Journey]
    /// The person's status for steps that are not journey legs (a landing, a booked item), by
    /// step id: an item id or a landing row id. Absent means upcoming. JSON `stepStatuses`,
    /// written only when there is one. Shares the single-active rule with journey legs.
    public var stepStatuses: [String: JourneyLegStatus]
    /// Pins the owner confirmed or moved, by place id. They win over any looked-up coordinates
    /// in the pack. JSON `placePins`, written only when there is one.
    public var placePins: [String: PlacePin]

    public static let currentSchema = 1

    public init(
        items: [String: ItemEdit] = [:],
        bookings: [String: BookingEdit] = [:],
        addedItems: [AddedItem] = [],
        addedBookings: [Booking] = [],
        deletedItemIds: [String] = [],
        dayOrder: [String: [String]] = [:],
        journeys: [String: Journey] = [:],
        stepStatuses: [String: JourneyLegStatus] = [:],
        placePins: [String: PlacePin] = [:]
    ) {
        self.placePins = placePins
        self.stepStatuses = stepStatuses
        self.schema = Edits.currentSchema
        self.items = items
        self.bookings = bookings
        self.addedItems = addedItems
        self.addedBookings = addedBookings
        self.deletedItemIds = deletedItemIds
        self.dayOrder = dayOrder
        self.journeys = journeys
    }

    /// True when the overlay changes nothing.
    public var isEmpty: Bool {
        items.isEmpty && bookings.isEmpty && addedItems.isEmpty && addedBookings.isEmpty
            && deletedItemIds.isEmpty && dayOrder.isEmpty && journeys.isEmpty && stepStatuses.isEmpty
            && placePins.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case schema, items, bookings, addedItems, addedBookings, deletedItemIds, dayOrder, journeys, stepStatuses, placePins
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? Edits.currentSchema
        items = try container.decodeIfPresent([String: ItemEdit].self, forKey: .items) ?? [:]
        bookings = try container.decodeIfPresent([String: BookingEdit].self, forKey: .bookings) ?? [:]
        addedItems = try container.decodeIfPresent([AddedItem].self, forKey: .addedItems) ?? []
        addedBookings = try container.decodeIfPresent([Booking].self, forKey: .addedBookings) ?? []
        deletedItemIds = try container.decodeIfPresent([String].self, forKey: .deletedItemIds) ?? []
        dayOrder = try container.decodeIfPresent([String: [String]].self, forKey: .dayOrder) ?? [:]
        let stored = (try? container.decodeIfPresent([String: Failable<Journey>].self, forKey: .journeys)) ?? nil
        journeys = (stored ?? [:]).compactMapValues(\.value)
        let statuses = (try? container.decodeIfPresent([String: JourneyLegStatus].self, forKey: .stepStatuses)) ?? nil
        stepStatuses = (statuses ?? [:]).filter { !$0.value.isUnknown && $0.value != .upcoming }
        let pins = (try? container.decodeIfPresent([String: Failable<PlacePin>].self, forKey: .placePins)) ?? nil
        placePins = (pins ?? [:]).compactMapValues(\.value)
    }

    /// Writes every key; `journeys` only when there is one, so older overlays read back unchanged.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schema, forKey: .schema)
        try container.encode(items, forKey: .items)
        try container.encode(bookings, forKey: .bookings)
        try container.encode(addedItems, forKey: .addedItems)
        try container.encode(addedBookings, forKey: .addedBookings)
        try container.encode(deletedItemIds, forKey: .deletedItemIds)
        try container.encode(dayOrder, forKey: .dayOrder)
        if !journeys.isEmpty { try container.encode(journeys, forKey: .journeys) }
        if !stepStatuses.isEmpty { try container.encode(stepStatuses, forKey: .stepStatuses) }
        if !placePins.isEmpty { try container.encode(placePins, forKey: .placePins) }
    }
}

/// Where the owner put a place's pin ("Move pin", or "This pin is right").
public struct PlacePin: Codable, Sendable, Hashable {
    public var lat: Double
    public var lon: Double
    /// What the owner picked, when it came from a search ("West Exit of Shinjuku Station").
    public var label: String?

    public init(lat: Double, lon: Double, label: String? = nil) {
        self.lat = lat
        self.lon = lon
        self.label = label
    }
}

/// Decodes a value or nothing, so one bad entry does not spoil a whole dictionary.
struct Failable<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// The owner's changes to one pack item. Nil fields are untouched.
public struct ItemEdit: Codable, Sendable, Hashable {
    public var title: String?
    /// The owner's notes. An empty string means "notes cleared".
    public var notes: String?
    /// The owner's timing. Ignored while the item is fixed by a booking (the pack wins there).
    public var timing: Timing?
    /// The day the owner moved the item to. Ignored while the item is fixed by a booking.
    public var dayId: String?
    /// The pack item as it was when last seen. If a later pack drops the item, this is what the
    /// edit is shown on, as an unplaced item.
    public var snapshot: PlanItem?

    public init(
        title: String? = nil,
        notes: String? = nil,
        timing: Timing? = nil,
        dayId: String? = nil,
        snapshot: PlanItem? = nil
    ) {
        self.title = title
        self.notes = notes
        self.timing = timing
        self.dayId = dayId
        self.snapshot = snapshot
    }

    /// True when the edit changes something (a bare snapshot does not).
    public var hasChanges: Bool {
        title != nil || notes != nil || timing != nil || dayId != nil
    }
}

/// An item the owner created.
public struct AddedItem: Codable, Sendable, Hashable {
    public var item: PlanItem
    public var dayId: String

    public init(item: PlanItem, dayId: String) {
        self.item = item
        self.dayId = dayId
    }
}

/// An owner value recorded together with the pack value it replaced.
///
/// The pack wins on booking facts: the override applies only while the pack still holds `base`.
/// When a new pack changes that fact, the pack's new value shows and the override goes dormant.
public struct FieldOverride<Value: Codable & Sendable & Hashable>: Codable, Sendable, Hashable {
    public var value: Value
    /// The pack's value when the owner made the change (nil when the pack had none).
    public var base: Value?

    public init(value: Value, base: Value?) {
        self.value = value
        self.base = base
    }
}

/// The owner's changes to one pack booking.
public struct BookingEdit: Codable, Sendable, Hashable {
    public var status: FieldOverride<BookingStatus>?
    /// Time overrides keyed by `BookingTimeField.rawValue`.
    public var times: [String: FieldOverride<LocalTime>]

    public init(status: FieldOverride<BookingStatus>? = nil, times: [String: FieldOverride<LocalTime>] = [:]) {
        self.status = status
        self.times = times
    }

    public var isEmpty: Bool { status == nil && times.isEmpty }

    private enum CodingKeys: String, CodingKey { case status, times }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decodeIfPresent(FieldOverride<BookingStatus>.self, forKey: .status)
        times = try container.decodeIfPresent([String: FieldOverride<LocalTime>].self, forKey: .times) ?? [:]
    }

    /// The booking with every override that is still valid against it applied.
    public func applied(to booking: Booking) -> Booking {
        var result = booking
        if let status, status.base == booking.status {
            result.status = status.value
        }
        for key in times.keys.sorted() {
            guard let field = BookingTimeField(rawValue: key), let override = times[key],
                  booking.supports(field), booking.time(field) == override.base else { continue }
            result.setTime(override.value, for: field)
        }
        return result
    }
}

/// Why an edit was refused. Nothing is changed when one of these is thrown.
public enum EditError: Error, Sendable, Hashable, CustomStringConvertible {
    case itemNotFound(String)
    case dayNotFound(String)
    case bookingNotFound(String)
    /// The item is fixed by a booking: it cannot change day or time, and a pack item of this
    /// kind cannot be deleted. Change the booking instead.
    case bookingFixed(itemId: String)
    /// The id is already used by another item or booking.
    case duplicateId(String)
    case indexOutOfRange(Int)
    /// The given order is not exactly the day's current items.
    case orderMismatch(dayId: String)
    /// The booking's type has no such time field.
    case fieldNotApplicable(BookingTimeField)
    /// The item has no journey yet.
    case journeyNotFound(String)
    /// The journey has no such leg.
    case legNotFound(String)
    /// The trip has no such place.
    case placeNotFound(String)

    public var description: String {
        switch self {
        case .itemNotFound(let id): return "There is no item '\(id)'."
        case .dayNotFound(let id): return "There is no day '\(id)'."
        case .bookingNotFound(let id): return "There is no booking '\(id)'."
        case .bookingFixed: return "This is fixed by a booking. Change the booking instead."
        case .duplicateId(let id): return "The id '\(id)' is already in use."
        case .indexOutOfRange(let index): return "Position \(index) is out of range."
        case .orderMismatch: return "The new order does not match the day's items."
        case .fieldNotApplicable(let field): return "This booking has no '\(field.rawValue)' time."
        case .journeyNotFound: return "There is no journey for this step yet."
        case .legNotFound: return "That part of the journey no longer exists."
        case .placeNotFound: return "That place is no longer in the trip."
        }
    }
}
