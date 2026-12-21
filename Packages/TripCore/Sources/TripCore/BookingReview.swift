import Foundation

// Bookings read from a document after onboarding go into the trip as soon as the document is
// read. Values the reader was not sure of are kept on the booking as a review marker ("needs a
// check") until the owner looks at them; discarding the booking from that review removes it.

/// Values read from a document that were not confirmed when the booking went into the trip.
/// JSON: `{"fields": [{"key", "label", "reason"?, "snippet"?, "note"?}], "documentId"?}`.
public struct BookingReview: Codable, Sendable, Hashable {
    public struct Field: Codable, Sendable, Hashable {
        /// The extraction field name (`scheduledDepart`, `checkIn`, `number`...).
        public var key: String
        public var label: String
        /// The server's reason code (`snippet_not_found`, `zone_unknown`...), when known.
        public var reason: String?
        /// The text the value came from.
        public var snippet: String?
        /// The app's own note (an assumed time, a shortened name).
        public var note: String?

        public init(key: String, label: String, reason: String? = nil, snippet: String? = nil, note: String? = nil) {
            self.key = key
            self.label = label
            self.reason = reason
            self.snippet = snippet
            self.note = note
        }
    }

    public var fields: [Field]
    /// The document the values were read from.
    public var documentId: String?

    public init(fields: [Field], documentId: String? = nil) {
        self.fields = fields
        self.documentId = documentId
    }

    public func field(_ key: String) -> Field? { fields.first { $0.key == key } }
}

extension EffectiveTrip {
    /// Bookings with values still to check, in id order.
    public var bookingsNeedingCheck: [Booking] {
        bookings.values.filter { $0.review != nil }.sorted { $0.id < $1.id }
    }
}

extension Edits {
    /// Sets or clears (nil, or no fields) the review marker of an owner booking.
    public mutating func setReview(_ review: BookingReview?, ofBooking bookingId: String) throws(EditError) {
        guard let index = addedBookings.firstIndex(where: { $0.id == bookingId }) else { throw .bookingNotFound(bookingId) }
        addedBookings[index].review = (review?.fields.isEmpty ?? true) ? nil : review
    }

    /// Removes an owner booking with everything that stands for it: its items (from their days),
    /// their journeys and step statuses. Pack bookings cannot be removed (`.bookingNotFound`).
    public mutating func removeOwnerBooking(_ bookingId: String) throws(EditError) {
        guard let index = addedBookings.firstIndex(where: { $0.id == bookingId }) else { throw .bookingNotFound(bookingId) }
        addedBookings.remove(at: index)
        let itemIds = Set(addedItems.filter { $0.item.bookingId == bookingId }.map(\.item.id))
        addedItems.removeAll { itemIds.contains($0.item.id) }
        for (dayId, order) in dayOrder where order.contains(where: itemIds.contains) {
            dayOrder[dayId] = order.filter { !itemIds.contains($0) }
        }
        for id in itemIds {
            journeys[id] = nil
            stepStatuses[id] = nil
        }
        stepStatuses[LandingRow.itemId(forBooking: bookingId)] = nil
    }
}
