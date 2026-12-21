import Foundation
import Observation
import TripCore

/// The one observable store: owns the base pack and the owner's `Edits`, keeps both on disk as
/// plain JSON, and exposes the effective trip.
@MainActor
@Observable
final class TripStore {
    enum Phase {
        case loading
        case noTrip
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var base: Pack?
    private(set) var edits = Edits()
    private(set) var trip: EffectiveTrip?
    /// A problem with the last change, shown in an alert.
    var lastError: String?

    private(set) var meta: TripMeta?
    /// True from the moment onboarding starts until the person taps "Open my trip", so the flow
    /// can show its last step after the trip has been saved.
    var onboardingInProgress = false
    var tripId: String? { meta?.tripId }

    let files: TripFiles?
    private let defaults: UserDefaults

    init(files: TripFiles? = try? TripFiles.standard(), defaults: UserDefaults = .standard) {
        self.files = files
        self.defaults = defaults
        loadPretendClock()
        load()
    }

    // MARK: - Loading

    func load() {
        guard let files else {
            phase = .failed("The app's storage folder is not available.")
            return
        }
        do {
            guard let packData = try files.readActivePack() else {
                base = nil; trip = nil; edits = Edits(); meta = nil
                phase = .noTrip
                return
            }
            let decoded = try decodePack(from: packData)
            let issues = decoded.issues + validate(decoded.pack)
            if issues.containsErrors {
                let first = issues.first { $0.severity == .error }?.message ?? "unknown problem"
                throw StoreError.invalidPack(first)
            }
            var loadedEdits = Edits()
            if let editsData = try files.readEdits() {
                loadedEdits = try JSONDecoder().decode(Edits.self, from: editsData)
            }
            // One-time clean-up of trips imported by an older build (long stay names, itinerary
            // lines that belong to a booking). Safe to repeat: a second run changes nothing.
            var pack = decoded.pack
            var editsChanged = loadedEdits.migrateImported(base: pack)
            // Stays became places, not appointments: fixed check-in and check-out items turn into
            // untimed "Go to" and "Leave" steps, and each stay gets a place for its coordinates.
            if migrateStaySteps(base: &pack, edits: &loadedEdits) {
                editsChanged = true
                try? files.writePack(try Self.encoder.encode(pack), version: pack.version)
            }
            // Flights stored twice by older builds ("EK 0418" and "EK418") become one booking.
            // Pure and deterministic, so two phones doing it converge; a second run changes nothing.
            if let merged = FlightDeduplication.run(pack: pack, edits: loadedEdits) {
                if merged.packChanged {
                    pack = merged.pack
                    try? files.writePack(try Self.encoder.encode(pack), version: pack.version)
                }
                if merged.editsChanged {
                    loadedEdits = merged.edits
                    editsChanged = true
                }
            }
            // Once per install: itinerary lines that repeat a booking (a landing, a stay's
            // check-in) and the untimed ride from the airport fold into their bookings, so the
            // landing day reads landing, then "Go to <stay>" planned again from the airport.
            // Imports fold their own lines; repeating this on every launch could swallow a
            // plan the person added later.
            if !defaults.bool(forKey: Self.arrivalDayFoldKey) {
                if loadedEdits.foldItineraryLines(base: pack) { editsChanged = true }
                defaults.set(true, forKey: Self.arrivalDayFoldKey)
            }
            // The train of a move between stays in two cities, imported as itinerary lines (often
            // twice, an hour each, with no stations), becomes one planned ride between the main
            // stations, so the day shows the train and its station walks instead of a journey
            // straight from stay to stay as well. Safe to repeat.
            if consolidatePlannedRides(base: &pack, edits: &loadedEdits) {
                editsChanged = true
                try? files.writePack(try Self.encoder.encode(pack), version: pack.version)
            }
            // Booked trains imported before rides were ordered among stay steps go before "Go to
            // <next stay>", and a journey planned straight past a train is dropped (planned again
            // from its arrival station). Safe to repeat.
            if loadedEdits.placeRidesAmongStaySteps(base: pack) { editsChanged = true }
            if !loadedEdits.dropStaleRideJourneys(base: pack).isEmpty { editsChanged = true }
            if editsChanged {
                try? files.writeEdits(try Self.encoder.encode(loadedEdits))
            }
            base = pack
            edits = loadedEdits
            trip = apply(loadedEdits, to: pack)
            if let stored = files.readMeta() {
                meta = stored
            } else {
                let fresh = TripMeta(tripId: TripMeta.newTripId(), homeZone: TimeZone.current.identifier, isDemo: false)
                try? files.writeMeta(fresh)
                meta = fresh
            }
            phase = .ready
        } catch {
            base = nil; trip = nil
            phase = .failed(Self.describe(error))
        }
    }

    // MARK: - Creating and clearing a trip

    /// Creates an empty base pack with one Day per date and an empty overlay.
    func startNewTrip(title: String, firstDay: CalendarDate, lastDay: CalendarDate, homeZone: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var days: [Day] = []
        var date = firstDay
        while date <= lastDay, days.count < 366 {
            days.append(Day(id: "d-\(date)", date: date, city: "", zone: homeZone))
            date = date.adding(days: 1)
        }
        let pack = Pack(
            name: "trip-" + UUID().uuidString.lowercased(),
            version: 1,
            builtAt: Date(),
            trip: Trip(title: name.isEmpty ? "My trip" : name, days: days))
        install(pack, meta: TripMeta(tripId: TripMeta.newTripId(), homeZone: homeZone, isDemo: false))
    }

    /// Loads the bundled demo pack.
    func loadDemo() {
        guard let url = Bundle.main.url(forResource: "demo-pack.v1", withExtension: "json") else {
            lastError = "The demo trip is missing from this build."
            return
        }
        do {
            let decoded = try decodePack(from: try Data(contentsOf: url))
            install(decoded.pack, meta: TripMeta(tripId: TripMeta.newTripId(), homeZone: TimeZone.current.identifier, isDemo: true))
        } catch {
            lastError = Self.describe(error)
        }
    }

    private func install(_ pack: Pack, meta: TripMeta) {
        guard let files else { lastError = "The app's storage folder is not available."; return }
        do {
            try files.removeEverything()
            try files.writePack(try Self.encoder.encode(pack), version: pack.version)
            try files.writeEdits(try Self.encoder.encode(Edits()))
            try files.writeMeta(meta)
        } catch {
            lastError = Self.describe(error)
        }
        load()
    }

    /// Deletes the trip and every edit; the app returns to the first-run screen.
    func resetAll() {
        do {
            try files?.removeEverything()
            files?.removeDocs()
        } catch {
            lastError = Self.describe(error)
        }
        PrivateNoteVault.deleteAll()
        clearPretendClock()
        base = nil; trip = nil; edits = Edits(); meta = nil
        phase = .noTrip
    }

    // MARK: - Mutations (each persists, then recomputes the effective trip)

    @discardableResult
    func addItem(title: String, kind: ItemKind, dayId: String, startHour: Int?, startMinute: Int?, minutes: Int) -> Bool {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        return commit { edits, base in
            let day = try Self.requireDay(dayId, edits: edits, base: base)
            var preferred: LocalTime?
            if let startHour, let startMinute { preferred = day.time(hour: startHour, minute: startMinute) }
            let item = PlanItem(
                id: "owner-" + UUID().uuidString.lowercased(),
                kind: kind,
                title: cleaned,
                timing: .flexible(minutes: max(0, minutes), preferredStart: preferred))
            try edits.addItem(item, toDay: dayId, base: base)
        }
    }

    /// Edits an item. `timing` is applied only when it is non-nil (flexible items).
    @discardableResult
    func updateItem(id: String, title: String, notes: String, timing: Timing?) -> Bool {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        return commit { edits, base in
            try edits.setTitle(cleaned, ofItem: id, base: base)
            try edits.setNotes(notes.isEmpty ? nil : notes, ofItem: id, base: base)
            if let timing { try edits.setTiming(timing, ofItem: id, base: base) }
        }
    }

    /// Renames an imported stay; its "Go to" and "Leave" steps follow.
    @discardableResult
    func renameStay(bookingId: String, name: String) -> Bool {
        commit { edits, _ in try edits.renameStay(name, ofBooking: bookingId) }
    }

    @discardableResult
    func deleteItem(id: String) -> Bool {
        commit { edits, base in try edits.deleteItem(id, base: base) }
    }

    @discardableResult
    func setOrder(_ itemIds: [String], forDay dayId: String) -> Bool {
        commit { edits, base in try edits.setOrder(itemIds, forDay: dayId, base: base) }
    }

    // MARK: - Coordinates

    struct PlaceLocation {
        var placeId: String
        var latitude: Double
        var longitude: Double
        var isApproximate: Bool

        init(placeId: String, match: PlaceMatch) {
            self.placeId = placeId
            latitude = match.latitude
            longitude = match.longitude
            isApproximate = match.isApproximate
        }
    }

    /// Stores looked-up coordinates on the trip's places (the base pack, which this app owns for
    /// a trip it created). Places that are not in the pack, and pins the owner set, are ignored.
    func setPlaceLocations(_ updates: [PlaceLocation]) {
        guard var pack = base, let files else { return }
        var changed = false
        for update in updates {
            guard let index = pack.places.firstIndex(where: { $0.id == update.placeId }),
                  !pack.places[index].isOwnerSet, edits.placePins[update.placeId] == nil else { continue }
            pack.places[index].lat = update.latitude
            pack.places[index].lon = update.longitude
            pack.places[index].isApproximate = update.isApproximate
            changed = true
        }
        guard changed else { return }
        do {
            try files.writePack(try Self.encoder.encode(pack), version: pack.version)
        } catch {
            lastError = Self.describe(error)
            return
        }
        base = pack
        trip = apply(edits, to: pack)
    }

    func commit(_ change: (inout Edits, Pack) throws -> Void) -> Bool {
        guard let base, let files else { return false }
        var updated = edits
        do {
            try change(&updated, base)
            try files.writeEdits(try Self.encoder.encode(updated))
        } catch {
            lastError = Self.describe(error)
            return false
        }
        edits = updated
        trip = apply(updated, to: base)
        return true
    }

    private static func requireDay(_ id: String, edits: Edits, base: Pack) throws -> Day {
        guard let day = apply(edits, to: base).day(id: id) else { throw EditError.dayNotFound(id) }
        return day
    }

    // MARK: - Test clock (DEBUG only)

    /// Seconds added to the real clock for the engine. Always 0 in release builds.
    private(set) var clockOffset: TimeInterval = 0

    var isPretending: Bool { clockOffset != 0 }

    /// What the engine treats as "now".
    func now(at real: Date = Date()) -> Date {
        real.addingTimeInterval(clockOffset)
    }

    /// Converts an engine instant back to the real clock, for `Text(timerInterval:)`.
    func realDate(forEngine date: Date) -> Date {
        date.addingTimeInterval(-clockOffset)
    }

    /// Set once the one-time arrival-day fold (`Edits.foldItineraryLines`) has run.
    private static let arrivalDayFoldKey = "migration.arrivalDayFold.v1"
    private static let pretendAnchorKey = "debug.pretendAnchor"
    private static let pretendSetAtKey = "debug.pretendSetAt"

    /// Test control: makes the engine believe it is `date` (the clock keeps running from there).
    /// Pass nil to go back to the real time. No effect in release builds.
    func setPretendNow(_ date: Date?) {
        #if DEBUG
        if let date {
            let setAt = Date()
            defaults.set(date.timeIntervalSince1970, forKey: Self.pretendAnchorKey)
            defaults.set(setAt.timeIntervalSince1970, forKey: Self.pretendSetAtKey)
            clockOffset = date.timeIntervalSince(setAt)
        } else {
            clearPretendClock()
        }
        #endif
    }

    #if DEBUG
    /// Screenshots: the engine believes it is `date`, for this launch only (nothing is saved).
    func setScreenshotClock(_ date: Date) {
        clockOffset = date.timeIntervalSince(Date())
    }
    #endif

    private func loadPretendClock() {
        #if DEBUG
        // Test hook: `-TravaloPretendNow 2026-11-21T12:30:00+09:00` sets the pretend clock at launch.
        if let text = UserDefaults.standard.string(forKey: "TravaloPretendNow"),
           let date = ISO8601DateFormatter().date(from: text) {
            setPretendNow(date)
            return
        }
        guard defaults.object(forKey: Self.pretendAnchorKey) != nil else { return }
        let anchor = defaults.double(forKey: Self.pretendAnchorKey)
        let setAt = defaults.double(forKey: Self.pretendSetAtKey)
        clockOffset = anchor - setAt
        #endif
    }

    private func clearPretendClock() {
        defaults.removeObject(forKey: Self.pretendAnchorKey)
        defaults.removeObject(forKey: Self.pretendSetAtKey)
        clockOffset = 0
    }

    // MARK: - Helpers

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static func describe(_ error: Error) -> String {
        if let error = error as? EditError { return error.description }
        if let error = error as? PackDecodingError { return error.description }
        if let error = error as? StoreError { return error.description }
        return error.localizedDescription
    }
}

enum StoreError: Error, CustomStringConvertible {
    case invalidPack(String)

    var description: String {
        switch self {
        case .invalidPack(let detail): return "The saved trip could not be read: \(detail)"
        }
    }
}
