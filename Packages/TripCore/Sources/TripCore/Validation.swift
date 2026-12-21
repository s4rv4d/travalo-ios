import Foundation

/// Checks a decoded pack for referential integrity.
///
/// Errors: duplicate ids, references to ids that do not exist, days out of date order, an item
/// listed in more than one day, an unknown time zone on a day or place.
/// Warnings: an item no day lists, a booking-linked fixed item whose start matches none of the
/// booking's times.
///
/// The app should refuse a downloaded pack when `issues.containsErrors` is true (for either the
/// decoding issues or these) and keep the previous pack.
public func validate(_ pack: Pack) -> [PackIssue] {
    var issues: [PackIssue] = []

    func duplicates(_ ids: [String], collection: String) {
        var seen: Set<String> = []
        for (index, id) in ids.enumerated() where !seen.insert(id).inserted {
            issues.append(PackIssue(
                severity: .error, code: .duplicateId, path: "\(collection)[\(index)]", entityId: id,
                message: "id '\(id)' is used more than once in \(collection)"))
        }
    }

    duplicates(pack.trip.days.map(\.id), collection: "trip.days")
    duplicates(pack.items.map(\.id), collection: "items")
    duplicates(pack.bookings.map(\.id), collection: "bookings")
    duplicates(pack.places.map(\.id), collection: "places")
    duplicates(pack.legs.map(\.id), collection: "legs")
    duplicates(pack.documents.map(\.id), collection: "documents")

    let itemIds = Set(pack.items.map(\.id))
    let bookingsById = Dictionary(pack.bookings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let placeIds = Set(pack.places.map(\.id))
    let documentIds = Set(pack.documents.map(\.id))

    func missing(_ kind: String, _ id: String, path: String, owner: String) {
        issues.append(PackIssue(
            severity: .error, code: .missingReference, path: path, entityId: owner,
            message: "\(kind) '\(id)' does not exist"))
    }

    // Days: order, zones, item references.
    var listedIn: [String: String] = [:]
    for (index, day) in pack.trip.days.enumerated() {
        let path = "trip.days[\(index)]"
        if index > 0, pack.trip.days[index - 1].date >= day.date {
            issues.append(PackIssue(
                severity: .error, code: .daysNotOrdered, path: path, entityId: day.id,
                message: "day \(day.date) does not come after \(pack.trip.days[index - 1].date)"))
        }
        if TimeZone(identifier: day.zone) == nil {
            issues.append(PackIssue(
                severity: .error, code: .invalidZone, path: path + ".zone", entityId: day.id,
                message: "'\(day.zone)' is not a known IANA time zone"))
        }
        for (position, itemId) in day.itemIds.enumerated() {
            let itemPath = "\(path).itemIds[\(position)]"
            guard itemIds.contains(itemId) else {
                missing("item", itemId, path: itemPath, owner: day.id)
                continue
            }
            if let other = listedIn[itemId] {
                issues.append(PackIssue(
                    severity: .error, code: .itemInMultipleDays, path: itemPath, entityId: itemId,
                    message: "item '\(itemId)' is already listed in day '\(other)'"))
            } else {
                listedIn[itemId] = day.id
            }
        }
    }

    // Items.
    for (index, item) in pack.items.enumerated() {
        let path = "items[\(index)]"
        if let placeId = item.placeId, !placeIds.contains(placeId) {
            missing("place", placeId, path: path + ".placeId", owner: item.id)
        }
        if let bookingId = item.bookingId {
            if let booking = bookingsById[bookingId] {
                if let start = item.timing.fixedStart, !booking.anchors.isEmpty,
                   booking.anchor(forStart: start) == nil {
                    issues.append(PackIssue(
                        severity: .warning, code: .bookingTimeMismatch, path: path + ".timing", entityId: item.id,
                        message: "fixed start \(start) matches none of the times of booking '\(bookingId)'"))
                }
            } else {
                missing("booking", bookingId, path: path + ".bookingId", owner: item.id)
            }
        }
        if listedIn[item.id] == nil {
            issues.append(PackIssue(
                severity: .warning, code: .itemNotInAnyDay, path: path, entityId: item.id,
                message: "item '\(item.id)' is not listed in any day"))
        }
    }

    // Bookings.
    for (index, booking) in pack.bookings.enumerated() {
        let path = "bookings[\(index)]"
        for (position, documentId) in booking.documentIds.enumerated() where !documentIds.contains(documentId) {
            missing("document", documentId, path: "\(path).documentIds[\(position)]", owner: booking.id)
        }
        switch booking.details {
        case .activity(let activity):
            if let placeId = activity.meetingPlaceId, !placeIds.contains(placeId) {
                missing("place", placeId, path: path + ".activity.meetingPlaceId", owner: booking.id)
            }
        case .transport(let transport):
            if let placeId = transport.fromPlaceId, !placeIds.contains(placeId) {
                missing("place", placeId, path: path + ".transport.fromPlaceId", owner: booking.id)
            }
            if let placeId = transport.toPlaceId, !placeIds.contains(placeId) {
                missing("place", placeId, path: path + ".transport.toPlaceId", owner: booking.id)
            }
        case .flight, .stay, .unknown:
            break
        }
    }

    // Places.
    for (index, place) in pack.places.enumerated() where TimeZone(identifier: place.zone) == nil {
        issues.append(PackIssue(
            severity: .error, code: .invalidZone, path: "places[\(index)].zone", entityId: place.id,
            message: "'\(place.zone)' is not a known IANA time zone"))
    }

    // Legs.
    for (index, leg) in pack.legs.enumerated() {
        let path = "legs[\(index)]"
        if !placeIds.contains(leg.fromPlaceId) {
            missing("place", leg.fromPlaceId, path: path + ".fromPlaceId", owner: leg.id)
        }
        if !placeIds.contains(leg.toPlaceId) {
            missing("place", leg.toPlaceId, path: path + ".toPlaceId", owner: leg.id)
        }
    }

    // Documents.
    for (index, document) in pack.documents.enumerated() {
        if let bookingId = document.bookingId, bookingsById[bookingId] == nil {
            missing("booking", bookingId, path: "documents[\(index)].bookingId", owner: document.id)
        }
    }

    return issues
}
