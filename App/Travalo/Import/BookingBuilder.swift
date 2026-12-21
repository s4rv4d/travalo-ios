import Foundation
import TripCore

/// Collects the places created while building bookings, reusing ones with the same name and zone.
/// A place found on the map (Confirm screen) carries its coordinates.
final class PlaceBook {
    private(set) var created: [Place] = []
    /// Coordinates found for places that already existed (applied to the pack by the importer).
    private(set) var locations: [String: PlaceMatch] = [:]
    private var known: [String: String] = [:]   // "name|zone" -> id

    init(existing: [Place]) {
        for place in existing { known[Self.key(place.name, place.zone)] = place.id }
    }

    private static func key(_ name: String, _ zone: String) -> String { name.lowercased() + "|" + zone }

    func id(name: String, address: String?, zone: String, addressJapanese: String? = nil, match: PlaceMatch? = nil) -> String {
        let k = Self.key(name, zone)
        if let id = known[k] {
            if let match {
                if let index = created.firstIndex(where: { $0.id == id }) { Self.locate(&created[index], match) }
                else { locations[id] = match }
            }
            return id
        }
        let id = "pl-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12)
        var place = Place(id: id, name: name, zone: zone, address: address?.nonEmpty, addressJapanese: addressJapanese?.nonEmpty)
        if let match { Self.locate(&place, match) }
        created.append(place)
        known[k] = id
        return id
    }

    static func locate(_ place: inout Place, _ match: PlaceMatch) {
        place.lat = match.latitude
        place.lon = match.longitude
        place.isApproximate = match.isApproximate
        // Picked by the person on the Confirm screen: later lookups leave it alone.
        if match.pickedByPerson == true { place.isOwnerSet = true }
    }
}

struct BuiltBooking {
    var booking: Booking
    /// New plan items, each with the calendar day it belongs to. Empty when updating an existing booking.
    var items: [(item: PlanItem, day: CalendarDate)]
}

/// Draft -> TripCore `Booking` plus the fixed plan items that stand on its times. A booking-linked
/// fixed item always starts exactly at one of its booking's times.
@MainActor
enum BookingBuilder {
    static let defaultCheckIn = (hour: 15, minute: 0)
    static let defaultCheckOut = (hour: 11, minute: 0)

    /// Problems that stop a draft being added (empty when it is fine).
    static func problems(_ draft: DraftBooking, existing: Booking?, homeZone: String) -> [String] {
        let places = PlaceBook(existing: [])
        if case .failure(let failure) = build(draft, existing: existing, homeZone: homeZone, places: places, bookingId: "check", documentId: nil) {
            return failure.problems
        }
        return []
    }

    static func build(
        _ draft: DraftBooking, existing: Booking?, homeZone: String, places: PlaceBook,
        bookingId: String, documentId: String?
    ) -> Result<BuiltBooking, BuildFailure> {
        var problems: [String] = []
        let id = existing?.id ?? bookingId
        let isUpdate = existing != nil

        func str(_ key: String) -> String? { draft.text(key).nonEmpty.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        func int(_ key: String) -> Int? { str(key).flatMap { Int($0) } }

        func zone(_ text: String, fallback: String?, label: String) -> String {
            let candidate = text.trimmingCharacters(in: .whitespaces)
            if candidate.isEmpty { return fallback ?? homeZone }
            if TimeZone(identifier: candidate) == nil {
                problems.append("\(label): \"\(candidate)\" is not a time zone name such as Asia/Tokyo.")
                return fallback ?? homeZone
            }
            return candidate
        }
        let startZone = zone(draft.startZone, fallback: nil, label: "Time zone")
        let endZone = zone(draft.endZone, fallback: startZone, label: "Arrival time zone")

        /// A date-time. `needTime` makes a date without a time a problem.
        func time(_ key: String, label: String, zone: String, needTime: Bool, defaultTime: (hour: Int, minute: Int)? = nil) -> LocalTime? {
            guard let text = str(key) else { return nil }
            guard let parsed = DraftTime.parse(text) else {
                problems.append("\(label): write it as 2026-11-21 11:55.")
                return nil
            }
            var hour = parsed.hour, minute = parsed.minute
            if hour == nil, let defaultTime { hour = defaultTime.hour; minute = defaultTime.minute }
            guard let h = hour, let m = minute else {
                if needTime { problems.append("\(label): add a time, for example 2026-11-21 11:55.") }
                return nil
            }
            guard let result = LocalTime(day: parsed.date, hour: h, minute: m, zone: zone) else {
                problems.append("\(label): not a valid time.")
                return nil
            }
            return result
        }

        let statusText = draft.text("status").lowercased()
        let status = BookingStatus(rawValue: statusText) ?? existing?.status ?? .unknown
        let reference = str("reference") ?? existing?.reference
        var documentIds = existing?.documentIds ?? []
        if let documentId, !documentIds.contains(documentId) { documentIds.append(documentId) }

        var items: [(PlanItem, CalendarDate)] = []
        func itemId() -> String { "owner-" + UUID().uuidString.lowercased() }

        let details: BookingDetails
        var provider = ""

        switch draft.kind {
        case .flight:
            let ex: FlightDetails? = { if case .flight(let f)? = existing?.details { return f } else { return nil } }()
            let number = str("number") ?? ex?.number
            let fromIata = (str("fromIata") ?? ex?.from.iata)?.uppercased() ?? ""
            let toIata = (str("toIata") ?? ex?.to.iata)?.uppercased() ?? ""
            let fromCity = str("fromCity") ?? ex?.from.city ?? ""
            let toCity = str("toCity") ?? ex?.to.city ?? ""
            let depart = time("scheduledDepart", label: "Departs", zone: startZone, needTime: true) ?? ex?.scheduledDepart
            let arrive = time("scheduledArrive", label: "Arrives", zone: endZone, needTime: true) ?? ex?.scheduledArrive
            if number == nil { problems.append("Flight number is needed.") }
            // An airport code or a city is enough for each end.
            if fromIata.isEmpty && fromCity.isEmpty { problems.append("Add the departure airport code or city.") }
            if toIata.isEmpty && toCity.isEmpty { problems.append("Add the arrival airport code or city.") }
            if depart == nil && !problems.contains(where: { $0.hasPrefix("Departs") }) { problems.append("Departure date and time are needed.") }
            if arrive == nil && !problems.contains(where: { $0.hasPrefix("Arrives") }) { problems.append("Arrival date and time are needed.") }
            guard problems.isEmpty, let number, let depart, let arrive else {
                return .failure(BuildFailure(problems: problems))
            }
            provider = str("airline") ?? existing?.provider ?? ""
            let fromAirport = Airport(iata: fromIata, city: fromCity, terminal: str("fromTerminal") ?? ex?.from.terminal)
            let toAirport = Airport(iata: toIata, city: toCity, terminal: str("toTerminal") ?? ex?.to.terminal)
            let flight = FlightDetails(
                number: number, from: fromAirport, to: toAirport,
                scheduledDepart: depart, scheduledArrive: arrive,
                estimatedDepart: ex?.estimatedDepart, estimatedArrive: ex?.estimatedArrive,
                seat: str("seat") ?? ex?.seat, cabin: str("cabin") ?? ex?.cabin, baggage: str("baggage") ?? ex?.baggage)
            details = .flight(flight)
            if !isUpdate {
                let end: LocalTime? = arrive.instant > depart.instant ? arrive : nil
                items.append((PlanItem(
                    id: itemId(), kind: .flight, title: "\(number) · \(fromAirport.label) to \(toAirport.label)", bookingId: id,
                    timing: .fixed(start: depart, end: end)), depart.day))
            }

        case .stay:
            let ex: StayDetails? = { if case .stay(let s)? = existing?.details { return s } else { return nil } }()
            let name = str("name") ?? ex?.name
            let checkIn = time("checkIn", label: "Check-in", zone: startZone, needTime: false, defaultTime: defaultCheckIn) ?? ex?.checkIn
            let checkOut = time("checkOut", label: "Check-out", zone: endZone, needTime: false, defaultTime: defaultCheckOut) ?? ex?.checkOut
            if name == nil { problems.append("The name of the stay is needed.") }
            if checkIn == nil && !problems.contains(where: { $0.hasPrefix("Check-in") }) { problems.append("Check-in date is needed.") }
            if checkOut == nil && !problems.contains(where: { $0.hasPrefix("Check-out") }) { problems.append("Check-out date is needed.") }
            if let checkIn, let checkOut, checkOut.instant <= checkIn.instant {
                problems.append("Check-out must be after check-in.")
            }
            guard problems.isEmpty, let name, let checkIn, let checkOut else { return .failure(BuildFailure(problems: problems)) }
            provider = str("provider") ?? existing?.provider ?? name
            let stay = StayDetails(
                name: name, address: str("address") ?? ex?.address ?? "",
                addressJapanese: str("addressJapanese") ?? ex?.addressJapanese,
                checkIn: checkIn, checkOut: checkOut, host: str("host") ?? ex?.host,
                guests: int("guests") ?? ex?.guests, unlockAt: ex?.unlockAt,
                listingTitle: str("listingTitle") ?? ex?.listingTitle)
            details = .stay(stay)
            if !isUpdate {
                // A stay is a place, not an appointment: untimed "Go to" and "Leave" steps at the
                // stay's place. Check-in and check-out stay on the booking as information.
                let placeId = places.id(
                    name: name, address: stay.address, zone: startZone, addressJapanese: stay.addressJapanese,
                    match: draft.placeMatch)
                for step in StaySteps.items(for: id, stay: stay, placeId: placeId, goToId: itemId(), leaveId: itemId()) {
                    items.append((step.item, step.day))
                }
            }

        case .activity:
            let ex: ActivityDetails? = { if case .activity(let a)? = existing?.details { return a } else { return nil } }()
            let displayName = str("name") ?? existing?.provider
            // A date without a time is fine: the activity goes on that day with "Time not set".
            let meetParsed = str("meetAt").flatMap { DraftTime.parse($0) }
            let meet = time("meetAt", label: "Meet at", zone: startZone, needTime: false) ?? ex?.meetAt
            let ends = time("endsAt", label: "Ends", zone: endZone, needTime: false) ?? ex?.endsAt
            if displayName == nil { problems.append("The name of the activity is needed.") }
            if meet == nil && meetParsed == nil && !problems.contains(where: { $0.hasPrefix("Meet at") }) {
                problems.append("The date to meet is needed.")
            }
            guard problems.isEmpty, let displayName, let meetDay = meet?.day ?? meetParsed?.date else {
                return .failure(BuildFailure(problems: problems))
            }
            provider = str("provider") ?? existing?.provider ?? displayName
            var placeId = ex?.meetingPlaceId
            if str("meetingPlace") != nil || str("address") != nil {
                placeId = places.id(name: str("meetingPlace") ?? displayName, address: str("address"), zone: startZone,
                                    match: draft.placeMatch)
            }
            details = .activity(ActivityDetails(
                meetAt: meet, meetingPlaceId: placeId, endsAt: ends, redemption: str("redemption") ?? ex?.redemption,
                participants: int("participants") ?? ex?.participants))
            if !isUpdate {
                if let meet {
                    let end: LocalTime? = ends.flatMap { $0.instant > meet.instant ? $0 : nil }
                    items.append((PlanItem(id: itemId(), kind: .activity, title: displayName, placeId: placeId, bookingId: id,
                                           timing: .fixed(start: meet, end: end)), meet.day))
                } else {
                    items.append((PlanItem(id: itemId(), kind: .activity, title: displayName, placeId: placeId, bookingId: id,
                                           timing: UntimedPlans.timing, timeNotSet: true), meetDay))
                }
            }

        case .transport:
            let ex: TransportDetails? = { if case .transport(let t)? = existing?.details { return t } else { return nil } }()
            let from = str("from"), to = str("to")
            if (from == nil || to == nil) && ex == nil { problems.append("Both \"From\" and \"To\" are needed.") }
            let departText = str("depart")
            let departParsed = departText.flatMap { DraftTime.parse($0) }
            if departText != nil && departParsed == nil { problems.append("Departs: write it as 2026-11-21 11:55.") }
            if departText == nil && ex?.depart == nil { problems.append("The departure date is needed.") }
            let depart = time("depart", label: "Departs", zone: startZone, needTime: false) ?? ex?.depart
            let arrive = time("arrive", label: "Arrives", zone: endZone, needTime: false) ?? ex?.arrive
            guard problems.isEmpty else { return .failure(BuildFailure(problems: problems)) }
            let modeText = str("mode")
            let mode: TransitMode = modeText.map(transitMode) ?? ex?.mode ?? .mixed
            // The stations are places of their own, pinned where the Confirm screen found (or the
            // person picked) them; a station not found yet is looked up after the import.
            let fromId = from.map { places.id(name: $0, address: nil, zone: startZone, match: draft.stationMatches["from"]) }
                ?? ex?.fromPlaceId
            let toId = to.map { places.id(name: $0, address: nil, zone: endZone, match: draft.stationMatches["to"]) }
                ?? ex?.toPlaceId
            provider = str("name") ?? existing?.provider ?? modeText ?? ""
            let collection = str("ticketCollection")
            details = .transport(TransportDetails(
                mode: mode, fromPlaceId: fromId, toPlaceId: toId, depart: depart, arrive: arrive, seat: str("seat") ?? ex?.seat,
                trainNumber: str("trainNumber") ?? ex?.trainNumber, car: str("car") ?? ex?.car,
                platform: str("platform") ?? ex?.platform,
                collectTickets: collection.map(Self.saysCollectTickets) ?? ex?.collectTickets ?? false,
                ticketNote: collection ?? ex?.ticketNote))
            if !isUpdate, let day = depart?.day ?? departParsed?.date {
                let label = str("name") ?? modeText ?? mode.label
                let route = [from, to].compactMap { $0 }.joined(separator: " to ")
                let title = route.isEmpty ? label : "\(label): \(route)"
                // A date without a time (a train booked later): on that day with "Time not set",
                // still tied to its booking so setting the time later gives the booking its departure.
                let timing: Timing
                if let depart {
                    let end: LocalTime? = arrive.flatMap { $0.instant > depart.instant ? $0 : nil }
                    timing = .fixed(start: depart, end: end)
                } else {
                    timing = UntimedPlans.timing
                }
                items.append((PlanItem(id: itemId(), kind: .transport, title: title, placeId: nil, bookingId: id,
                                       timing: timing, timeNotSet: depart == nil ? true : nil), day))
            }

        case .other(let raw):
            provider = str("provider") ?? str("name") ?? existing?.provider ?? ""
            details = .unknown(raw)
        }

        let booking = Booking(
            id: id, provider: provider, status: status, reference: reference, documentIds: documentIds, details: details,
            steps: existing?.steps ?? [])
        return .success(BuiltBooking(booking: booking, items: items))
    }

    /// The booking's sentence about tickets says they have to be collected or exchanged first
    /// (`TransportDetails.ticketCollectionIsNeeded`).
    static func saysCollectTickets(_ text: String) -> Bool {
        TransportDetails.ticketCollectionIsNeeded(text)
    }

    static func transitMode(_ text: String) -> TransitMode {
        let t = text.lowercased()
        if t.contains("bus") { return .bus }
        if t.contains("metro") || t.contains("subway") { return .metro }
        if t.contains("walk") { return .walk }
        if t.contains("train") || t.contains("rail") || t.contains("shinkansen") || t.contains("express") || t.contains("line") || t.contains("jr") {
            return .rail
        }
        return t.isEmpty ? .mixed : .unknown(text)
    }
}

struct BuildFailure: Error {
    var problems: [String]
}
