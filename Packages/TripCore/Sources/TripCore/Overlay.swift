import Foundation

// MARK: - EffectiveTrip

/// The trip the app shows: base pack plus the owner's edits. Recomputed by `apply(_:to:)`,
/// never stored.
public struct EffectiveTrip: Sendable, Hashable {
    public var name: String
    /// `version` of the pack this was built from.
    public var packVersion: Int
    public var title: String
    /// Days in date order; each `itemIds` is the effective display order.
    public var days: [Day]
    /// Every effective item, placed or not, by id.
    public var items: [String: PlanItem]
    public var bookings: [String: Booking]
    public var places: [String: Place]
    public var legs: [TransitLeg]
    public var documents: [Document]
    /// Items that belong to no day: an edit whose pack item vanished, an added item whose day
    /// vanished, or a pack item no day lists. Never dropped; `moveItem` can place them again.
    public var unplacedItemIds: [String]
    /// Items the owner created.
    public var ownerItemIds: Set<String>
    /// Bookings the owner created.
    public var ownerBookingIds: Set<String>
    /// Pack items carrying an owner override.
    public var editedItemIds: Set<String>
    /// Edited items whose pack item no longer exists (rebuilt from the edit's snapshot).
    public var orphanedItemIds: Set<String>
    /// Journeys of items that exist, by item id (from the overlay).
    public var journeys: [String: Journey]
    /// Statuses of steps that are not journey legs, by step id (see `Edits.stepStatuses`).
    public var stepStatuses: [String: JourneyLegStatus]

    public init(
        name: String,
        packVersion: Int,
        title: String,
        days: [Day],
        items: [String: PlanItem],
        bookings: [String: Booking] = [:],
        places: [String: Place] = [:],
        legs: [TransitLeg] = [],
        documents: [Document] = [],
        unplacedItemIds: [String] = [],
        ownerItemIds: Set<String> = [],
        ownerBookingIds: Set<String> = [],
        editedItemIds: Set<String> = [],
        orphanedItemIds: Set<String> = [],
        journeys: [String: Journey] = [:],
        stepStatuses: [String: JourneyLegStatus] = [:]
    ) {
        self.stepStatuses = stepStatuses
        self.name = name
        self.packVersion = packVersion
        self.title = title
        self.days = days
        self.items = items
        self.bookings = bookings
        self.places = places
        self.legs = legs
        self.documents = documents
        self.unplacedItemIds = unplacedItemIds
        self.ownerItemIds = ownerItemIds
        self.ownerBookingIds = ownerBookingIds
        self.editedItemIds = editedItemIds
        self.orphanedItemIds = orphanedItemIds
        self.journeys = journeys
    }

    /// The pack with no edits.
    public init(pack: Pack) {
        self = apply(Edits(), to: pack)
    }

    public func day(id: String) -> Day? {
        days.first { $0.id == id }
    }

    /// The day that lists the item; nil for an unplaced or unknown item.
    public func day(containing itemId: String) -> Day? {
        days.first { $0.itemIds.contains(itemId) }
    }

    /// The day's items in display order.
    public func items(on day: Day) -> [PlanItem] {
        day.itemIds.compactMap { items[$0] }
    }

    public var unplacedItems: [PlanItem] {
        unplacedItemIds.compactMap { items[$0] }
    }

    /// The item's booking; nil when it has none or the booking no longer exists.
    public func booking(for item: PlanItem) -> Booking? {
        item.bookingId.flatMap { bookings[$0] }
    }

    public func place(for item: PlanItem) -> Place? {
        item.placeId.flatMap { places[$0] }
    }

    public func documents(forBooking bookingId: String) -> [Document] {
        let listed = Set(bookings[bookingId]?.documentIds ?? [])
        return documents.filter { $0.bookingId == bookingId || listed.contains($0.id) }
    }

    /// True when the item is pinned by a booking: fixed timing and a booking that exists.
    /// Such items cannot change day or time; edit the booking instead.
    public func isBookingFixed(_ item: PlanItem) -> Bool {
        item.timing.isFixed && booking(for: item) != nil
    }

    public func isBookingFixed(itemId: String) -> Bool {
        items[itemId].map(isBookingFixed) ?? false
    }

    /// Which moment of its booking a fixed item stands for (departure, check-in, ...).
    public func anchor(of item: PlanItem) -> BookingAnchor? {
        guard let start = item.timing.fixedStart, let booking = booking(for: item) else { return nil }
        return booking.anchor(forStart: start)
    }
}

// MARK: - Merge

/// `effective trip = base pack + edits`.
///
/// Merge rule:
/// - The owner wins on order, day, notes, title, flexible timing, additions and deletions.
/// - The pack wins on booking facts. An item fixed by a booking keeps the pack's day and time;
///   a booking override applies only while the pack still holds the value it replaced
///   (`FieldOverride.base`). When a booking time is overridden, fixed items that stood on the
///   old time follow it.
/// - A new pack item lands in an owner-ordered day right after its nearest pack predecessor.
/// - An edit whose pack item vanished is rebuilt from its snapshot and kept: in the day the
///   owner moved it to if that day exists, otherwise unplaced. Nothing is dropped.
///
/// Pure: the same inputs always give the same trip, and `edits` is never modified.
public func apply(_ edits: Edits, to pack: Pack) -> EffectiveTrip {
    // Bookings: pack first (with still-valid overrides), then owner additions.
    var baseBookings: [String: Booking] = [:]
    var bookings: [String: Booking] = [:]
    for booking in pack.bookings where baseBookings[booking.id] == nil {
        baseBookings[booking.id] = booking
        bookings[booking.id] = edits.bookings[booking.id]?.applied(to: booking) ?? booking
    }
    var ownerBookingIds: Set<String> = []
    for booking in edits.addedBookings where bookings[booking.id] == nil {
        bookings[booking.id] = booking
        ownerBookingIds.insert(booking.id)
    }

    func isBookingFixed(_ item: PlanItem) -> Bool {
        item.timing.isFixed && item.bookingId.flatMap { bookings[$0] } != nil
    }

    // Items.
    let deleted = Set(edits.deletedItemIds)
    var baseItems: [String: PlanItem] = [:]
    for item in pack.items where baseItems[item.id] == nil { baseItems[item.id] = item }

    var items: [String: PlanItem] = [:]
    var editedItemIds: Set<String> = []
    var packOrder: [String] = []
    for item in pack.items where items[item.id] == nil && !deleted.contains(item.id) {
        var effective = item
        if let edit = edits.items[item.id], edit.hasChanges {
            editedItemIds.insert(item.id)
            if let title = edit.title { effective.title = title }
            if let notes = edit.notes { effective.notes = notes.isEmpty ? nil : notes }
            if let timing = edit.timing, !isBookingFixed(item) { effective.timing = timing }
        }
        effective.timing = followBooking(effective, base: baseBookings, effective: bookings)
        items[item.id] = effective
        packOrder.append(item.id)
    }

    var ownerItemIds: Set<String> = []
    var addedOrder: [String] = []
    var addedDay: [String: String] = [:]
    for added in edits.addedItems where items[added.item.id] == nil && baseItems[added.item.id] == nil {
        var item = added.item
        item.timing = followBooking(item, base: baseBookings, effective: bookings)
        items[item.id] = item
        ownerItemIds.insert(item.id)
        addedOrder.append(item.id)
        addedDay[item.id] = added.dayId
    }

    // Edits whose pack item vanished: rebuild from the snapshot so the owner's work survives.
    var orphanedItemIds: Set<String> = []
    var orphanOrder: [String] = []
    for id in edits.items.keys.sorted() where baseItems[id] == nil && items[id] == nil && !deleted.contains(id) {
        guard let edit = edits.items[id], edit.hasChanges else { continue }
        var item = edit.snapshot ?? PlanItem(
            id: id, kind: .note, title: edit.title ?? "Edited item",
            timing: edit.timing ?? .flexible(minutes: 0, preferredStart: nil))
        item.id = id
        if let title = edit.title { item.title = title }
        if let notes = edit.notes { item.notes = notes.isEmpty ? nil : notes }
        if let timing = edit.timing { item.timing = timing }
        items[id] = item
        orphanedItemIds.insert(id)
        orphanOrder.append(id)
    }

    // Which day each item belongs to.
    let dayIds = Set(pack.trip.days.map(\.id))
    var baseDay: [String: String] = [:]
    for day in pack.trip.days {
        for id in day.itemIds where items[id] != nil && baseItems[id] != nil && baseDay[id] == nil {
            baseDay[id] = day.id
        }
    }
    var dayOf: [String: String] = [:]
    for id in packOrder {
        if let base = baseItems[id], !isBookingFixed(base),
           let moved = edits.items[id]?.dayId, dayIds.contains(moved) {
            dayOf[id] = moved
        } else {
            dayOf[id] = baseDay[id]
        }
    }
    for id in addedOrder {
        if let dayId = addedDay[id], dayIds.contains(dayId) { dayOf[id] = dayId }
    }
    for id in orphanOrder {
        if let dayId = edits.items[id]?.dayId, dayIds.contains(dayId) { dayOf[id] = dayId }
    }

    // Order inside each day.
    let everyId = packOrder + addedOrder + orphanOrder
    var days: [Day] = []
    for day in pack.trip.days {
        let members = Set(everyId.filter { dayOf[$0] == day.id })
        var packMembers: [String] = []
        for id in day.itemIds where members.contains(id) && baseDay[id] == day.id && !packMembers.contains(id) {
            packMembers.append(id)
        }

        var order: [String] = []
        var placed: Set<String> = []
        if let ownerOrder = edits.dayOrder[day.id] {
            for id in ownerOrder where members.contains(id) && placed.insert(id).inserted {
                order.append(id)
            }
            // Pack items the owner's order does not mention (new in this pack version) go right
            // after their nearest pack predecessor.
            for (index, id) in packMembers.enumerated() where !placed.contains(id) {
                var insertAt = 0
                var back = index - 1
                while back >= 0 {
                    if let position = order.firstIndex(of: packMembers[back]) {
                        insertAt = position + 1
                        break
                    }
                    back -= 1
                }
                order.insert(id, at: insertAt)
                placed.insert(id)
            }
        } else {
            order = packMembers
            placed = Set(packMembers)
        }
        for id in everyId where members.contains(id) && placed.insert(id).inserted {
            order.append(id)
        }

        var effectiveDay = day
        effectiveDay.itemIds = order
        days.append(effectiveDay)
    }

    var places: [String: Place] = [:]
    for place in pack.places where places[place.id] == nil { places[place.id] = place }
    // The owner's pins win over looked-up coordinates.
    for (id, pin) in edits.placePins {
        guard var place = places[id] else { continue }
        place.lat = pin.lat
        place.lon = pin.lon
        place.isApproximate = false
        place.isOwnerSet = true
        places[id] = place
    }

    return EffectiveTrip(
        name: pack.name,
        packVersion: pack.version,
        title: pack.trip.title,
        days: days,
        items: items,
        bookings: bookings,
        places: places,
        legs: pack.legs,
        documents: pack.documents,
        unplacedItemIds: everyId.filter { dayOf[$0] == nil },
        ownerItemIds: ownerItemIds,
        ownerBookingIds: ownerBookingIds,
        editedItemIds: editedItemIds,
        orphanedItemIds: orphanedItemIds,
        journeys: edits.journeys.filter { items[$0.key] != nil }.mapValues(\.withTidyDirections),
        stepStatuses: edits.stepStatuses.filter { key, _ in
            items[key] != nil || LandingRow.bookingId(fromItemId: key).map { bookings[$0] != nil } == true
        })
}

/// A fixed item that stood on one of its booking's times follows that time when an owner
/// override changes it. Compares against the pack's booking, so it is safe to call on every merge.
private func followBooking(_ item: PlanItem, base: [String: Booking], effective: [String: Booking]) -> Timing {
    guard case .fixed(let start, let end) = item.timing, let bookingId = item.bookingId,
          let baseBooking = base[bookingId], let effectiveBooking = effective[bookingId],
          baseBooking != effectiveBooking else { return item.timing }
    var newStart = start
    var newEnd = end
    for (_, field, baseTime) in baseBooking.anchors {
        guard let newTime = effectiveBooking.time(field), newTime != baseTime else { continue }
        if start.instant == baseTime.instant { newStart = newTime }
        if let end, end.instant == baseTime.instant { newEnd = newTime }
    }
    return .fixed(start: newStart, end: newEnd)
}
