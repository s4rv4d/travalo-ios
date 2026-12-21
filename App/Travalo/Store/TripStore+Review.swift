import Foundation
import TripCore

extension TripStore {
    /// Sets or clears a booking's "needs a check" marker.
    @discardableResult
    func setReview(_ review: BookingReview?, ofBooking bookingId: String) -> Bool {
        commit { edits, _ in try edits.setReview(review, ofBooking: bookingId) }
    }

    /// Removes a booking the owner added (from a document or by hand) with its plan items.
    @discardableResult
    func removeOwnerBooking(_ bookingId: String) -> Bool {
        commit { edits, _ in try edits.removeOwnerBooking(bookingId) }
    }

    /// How many bookings still have values to check.
    var checkCount: Int { trip?.bookingsNeedingCheck.count ?? 0 }
}
