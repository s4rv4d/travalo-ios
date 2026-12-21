import Foundation

/// The edits the app makes on the owner's behalf.
///
/// Each helper takes the current base pack, checks the request against the effective trip, and
/// either changes the overlay or throws an `EditError` and changes nothing. Call
/// `apply(edits, to: pack)` afterwards for the new effective trip.
extension Edits {

    // MARK: Order and day

    /// Moves an item to position `index` (its final index) within the day it is already in.
    /// Any item may be reordered inside its day; fixed items keep their clock time regardless.
    public mutating func reorderItem(_ itemId: String, toIndex index: Int, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard trip.items[itemId] != nil, let day = trip.day(containing: itemId),
              let from = day.itemIds.firstIndex(of: itemId) else { throw .itemNotFound(itemId) }
        guard day.itemIds.indices.contains(index) else { throw .indexOutOfRange(index) }
        var order = day.itemIds
        order.remove(at: from)
        order.insert(itemId, at: index)
        dayOrder[day.id] = order
    }

    /// Replaces a day's whole order. `itemIds` must be exactly the day's current items.
    public mutating func setOrder(_ itemIds: [String], forDay dayId: String, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard let day = trip.day(id: dayId) else { throw .dayNotFound(dayId) }
        guard itemIds.count == day.itemIds.count, Set(itemIds) == Set(day.itemIds),
              Set(itemIds).count == itemIds.count else { throw .orderMismatch(dayId: dayId) }
        dayOrder[dayId] = itemIds
    }

    /// Moves an item to another day (appended, or at `index`). Also places an unplaced item.
    ///
    /// Refused with `.bookingFixed` for an item fixed by a booking. A fixed item without a
    /// booking keeps its wall-clock time and takes the new day's date.
    public mutating func moveItem(
        _ itemId: String, toDay dayId: String, at index: Int? = nil, base: Pack
    ) throws(EditError) {
        let trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        guard let target = trip.day(id: dayId) else { throw .dayNotFound(dayId) }
        let source = trip.day(containing: itemId)
        if source?.id == dayId {
            if let index { try reorderItem(itemId, toIndex: index, base: base) }
            return
        }
        guard !trip.isBookingFixed(item) else { throw .bookingFixed(itemId: itemId) }

        var targetOrder = target.itemIds
        let position = index ?? targetOrder.count
        guard position >= 0, position <= targetOrder.count else { throw .indexOutOfRange(position) }
        targetOrder.insert(itemId, at: position)

        let fromDate = source?.date ?? item.timing.anchorDay ?? target.date
        let timing = item.timing.moved(
            byDays: fromDate.days(until: target.date), fromZone: source?.zone, toZone: target.zone)

        if let added = addedItems.firstIndex(where: { $0.item.id == itemId }) {
            addedItems[added].dayId = dayId
            addedItems[added].item.timing = timing
        } else {
            var edit = existingEdit(for: itemId, base: base)
            edit.dayId = dayId
            if timing != item.timing { edit.timing = timing }
            items[itemId] = edit
        }
        if let source, var order = dayOrder[source.id] {
            order.removeAll { $0 == itemId }
            dayOrder[source.id] = order
        }
        dayOrder[dayId] = targetOrder
    }

    // MARK: Item fields

    public mutating func setTitle(_ title: String, ofItem itemId: String, base: Pack) throws(EditError) {
        try changeItem(itemId, base: base) { item in
            item.title = title
        } edit: { edit in
            edit.title = title
        }
    }

    /// Sets the owner's notes. Nil or an empty string clears them.
    public mutating func setNotes(_ notes: String?, ofItem itemId: String, base: Pack) throws(EditError) {
        let text = notes ?? ""
        try changeItem(itemId, base: base) { item in
            item.notes = text.isEmpty ? nil : text
        } edit: { edit in
            edit.notes = text
        }
    }

    /// Sets an item's time: a new length or preferred start for a flexible item, or a pinned
    /// time. Refused with `.bookingFixed` for an item fixed by a booking; use
    /// `setBookingTime` there.
    public mutating func setTiming(_ timing: Timing, ofItem itemId: String, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        guard !trip.isBookingFixed(item) else { throw .bookingFixed(itemId: itemId) }
        try changeItem(itemId, base: base) { item in
            item.timing = timing
        } edit: { edit in
            edit.timing = timing
        }
    }

    // MARK: Add and delete

    /// Adds an owner item to a day (appended, or at `index`). The caller supplies a fresh id.
    public mutating func addItem(
        _ item: PlanItem, toDay dayId: String, at index: Int? = nil, base: Pack
    ) throws(EditError) {
        let trip = apply(self, to: base)
        guard let day = trip.day(id: dayId) else { throw .dayNotFound(dayId) }
        guard trip.items[item.id] == nil, !base.items.contains(where: { $0.id == item.id }),
              items[item.id] == nil else { throw .duplicateId(item.id) }
        var order = day.itemIds
        let position = index ?? order.count
        guard position >= 0, position <= order.count else { throw .indexOutOfRange(position) }
        order.insert(item.id, at: position)
        addedItems.append(AddedItem(item: item, dayId: dayId))
        dayOrder[dayId] = order
    }

    /// Adds an owner booking. The caller supplies a fresh id. Link items to it by `bookingId`.
    public mutating func addBooking(_ booking: Booking, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard trip.bookings[booking.id] == nil else { throw .duplicateId(booking.id) }
        addedBookings.append(booking)
    }

    /// Removes an item. An owner item is removed outright; a pack item is hidden and can come
    /// back with `restoreItem`. Refused with `.bookingFixed` for a pack item fixed by a booking.
    public mutating func deleteItem(_ itemId: String, base: Pack) throws(EditError) {
        let trip = apply(self, to: base)
        guard let item = trip.items[itemId] else { throw .itemNotFound(itemId) }
        if let added = addedItems.firstIndex(where: { $0.item.id == itemId }) {
            addedItems.remove(at: added)
            removeFromOrders(itemId)
        } else if trip.orphanedItemIds.contains(itemId) {
            items[itemId] = nil
            removeFromOrders(itemId)
        } else {
            guard !trip.isBookingFixed(item) else { throw .bookingFixed(itemId: itemId) }
            if !deletedItemIds.contains(itemId) { deletedItemIds.append(itemId) }
        }
    }

    /// Brings back a pack item hidden by `deleteItem`, with its edits and position.
    public mutating func restoreItem(_ itemId: String) {
        deletedItemIds.removeAll { $0 == itemId }
    }

    // MARK: Bookings

    /// Sets a booking's status. For a pack booking the change holds until a new pack changes
    /// the status itself.
    public mutating func setBookingStatus(
        _ status: BookingStatus, ofBooking bookingId: String, base: Pack
    ) throws(EditError) {
        if let added = addedBookings.firstIndex(where: { $0.id == bookingId }) {
            addedBookings[added].status = status
            return
        }
        guard let packBooking = base.bookings.first(where: { $0.id == bookingId }) else {
            throw .bookingNotFound(bookingId)
        }
        var edit = bookings[bookingId] ?? BookingEdit()
        edit.status = status == packBooking.status ? nil : FieldOverride(value: status, base: packBooking.status)
        bookings[bookingId] = edit.isEmpty ? nil : edit
    }

    /// Sets one of a booking's times. Fixed items standing on the old time follow it. For a
    /// pack booking the change holds until a new pack changes that time itself.
    public mutating func setBookingTime(
        _ time: LocalTime, for field: BookingTimeField, ofBooking bookingId: String, base: Pack
    ) throws(EditError) {
        if let added = addedBookings.firstIndex(where: { $0.id == bookingId }) {
            guard addedBookings[added].supports(field) else { throw .fieldNotApplicable(field) }
            let old = addedBookings[added].time(field)
            addedBookings[added].setTime(time, for: field)
            guard let old else { return }
            for index in addedItems.indices where addedItems[index].item.bookingId == bookingId {
                guard case .fixed(let start, let end) = addedItems[index].item.timing else { continue }
                addedItems[index].item.timing = .fixed(
                    start: start.instant == old.instant ? time : start,
                    end: end.map { $0.instant == old.instant ? time : $0 })
            }
            return
        }
        guard let packBooking = base.bookings.first(where: { $0.id == bookingId }) else {
            throw .bookingNotFound(bookingId)
        }
        guard packBooking.supports(field) else { throw .fieldNotApplicable(field) }
        var edit = bookings[bookingId] ?? BookingEdit()
        let packTime = packBooking.time(field)
        edit.times[field.rawValue] = time == packTime ? nil : FieldOverride(value: time, base: packTime)
        bookings[bookingId] = edit.isEmpty ? nil : edit
    }

    // MARK: Pack import

    /// Call after importing a new pack: refreshes each edit's snapshot from the pack so that, if
    /// a later pack drops the item, the unplaced copy shows the latest known version.
    public mutating func refreshSnapshots(from pack: Pack) {
        for item in pack.items where items[item.id] != nil {
            items[item.id]?.snapshot = item
        }
    }

    // MARK: Internals

    private func existingEdit(for itemId: String, base: Pack) -> ItemEdit {
        items[itemId] ?? ItemEdit(snapshot: base.items.first { $0.id == itemId })
    }

    private mutating func removeFromOrders(_ itemId: String) {
        for (dayId, order) in dayOrder where order.contains(itemId) {
            dayOrder[dayId] = order.filter { $0 != itemId }
        }
    }

    /// Applies a field change to an owner item directly, or to a pack item through its edit.
    private mutating func changeItem(
        _ itemId: String, base: Pack,
        added: (inout PlanItem) -> Void,
        edit change: (inout ItemEdit) -> Void
    ) throws(EditError) {
        if let index = addedItems.firstIndex(where: { $0.item.id == itemId }) {
            added(&addedItems[index].item)
            return
        }
        guard items[itemId] != nil || base.items.contains(where: { $0.id == itemId }) else {
            throw .itemNotFound(itemId)
        }
        var edit = existingEdit(for: itemId, base: base)
        change(&edit)
        items[itemId] = edit
    }
}

extension Timing {
    /// The calendar day the timing is pinned to, when it names one.
    var anchorDay: CalendarDate? {
        switch self {
        case .fixed(let start, _): return start.day
        case .flexible(_, let preferredStart): return preferredStart?.day
        }
    }

    /// The timing after its item moved `days` calendar days: wall-clock times are kept, dates
    /// shift, and times that were in the old day's zone are read in the new day's zone.
    func moved(byDays days: Int, fromZone: String?, toZone: String) -> Timing {
        func shift(_ time: LocalTime) -> LocalTime {
            let shifted = time.adding(days: days)
            guard let fromZone, time.zone == fromZone, fromZone != toZone else { return shifted }
            return shifted.replacingZone(toZone) ?? shifted
        }
        switch self {
        case .fixed(let start, let end):
            return .fixed(start: shift(start), end: end.map(shift))
        case .flexible(let minutes, let preferredStart):
            return .flexible(minutes: minutes, preferredStart: preferredStart.map(shift))
        }
    }
}
