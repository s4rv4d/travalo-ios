import Foundation
import Observation
import TripCore

/// One import: documents being read, the drafts they produced, and the commit into the trip.
/// Used by onboarding (new trip) and by the Docs tab (more bookings during the trip).
@MainActor
@Observable
final class ImportSession {
    enum State: Equatable {
        case preparing(String)
        case waiting
        case reading
        case read(bookings: Int, days: Int)
        case attention(String)
    }

    struct SourceDoc: Identifiable {
        let id: String
        var title: String
        var kind: DocumentKind
        var fileName: String
        var state: State
        var prepared: PreparedDocument?
    }

    var docs: [SourceDoc] = []
    var drafts: [DraftBooking] = []
    var dayDrafts: [DraftDay] = []
    var warnings: [ExtractWarning] = []
    var tripTitle = ""
    var homeZone = TimeZone.current.identifier
    var tripId = TripMeta.newTripId()
    /// Dates the person gave while creating the trip (optional).
    var plannedStart: CalendarDate?
    var plannedEnd: CalendarDate?
    /// Set when the commit fails.
    var commitError: String?
    private(set) var committed: ImportSummary?
    var didCommit: Bool { committed != nil }

    private var store: TripStore?
    private var settings: ServerSettings?
    private var account: Account?
    private var worker: Task<Void, Never>?
    private var photoCount = 0

    /// True when this session creates the trip (onboarding).
    var createsTrip: Bool { store?.trip == nil }

    /// Where a ride's station on `date` is likely to be, for telling stations of the same name
    /// apart: the centre of the city the trip (or the itinerary being read) has on that day.
    func stationAnchors(on date: CalendarDate?) -> [JourneyCoordinate] {
        guard let date else { return [] }
        var cities: [String] = []
        if let city = store?.trip?.days.first(where: { $0.date == date })?.city.nonEmpty { cities.append(city) }
        if let city = dayDrafts.first(where: { $0.date == date })?.city.nonEmpty { cities.append(city) }
        return cities.compactMap { TransitNames.area(in: [$0])?.center }
    }

    func bind(store: TripStore, settings: ServerSettings, account: Account) {
        self.store = store
        self.settings = settings
        self.account = account
        if let meta = store.meta, store.trip != nil {
            tripId = meta.tripId
            homeZone = meta.homeZone
        }
    }

    // MARK: Adding documents

    func addFile(_ url: URL) {
        Task {
            let title = url.deletingPathExtension().lastPathComponent
            do {
                let data = try await Task.detached { try DocumentPreparer.readFile(url) }.value
                if DocumentPreparer.isPDF(data) {
                    await addPDF(data, title: title)
                } else {
                    guard let prepared = await DocumentPreparer.fromImageData(data) else { throw PrepareError.unreadable }
                    if prepared.data.count > DocumentPreparer.maxBytes { throw PrepareError.tooLarge }
                    add(prepared, title: title)
                }
            } catch { addFailed(title: url.lastPathComponent, error: error) }
        }
    }

    /// A PDF's row appears at once; its text layer is read (and pages without usable text are OCR'd)
    /// in the background, with progress on the row.
    private func addPDF(_ data: Data, title: String) async {
        let id = newDocId()
        let fileName = "\(id).pdf"
        var state = State.preparing("Opening")
        if let files = store?.files {
            do {
                try files.ensureDocsDirectory()
                try data.write(to: files.docsDirectory.appendingPathComponent(fileName), options: .atomic)
            } catch {
                state = .attention("The file could not be saved on this phone: \(error.localizedDescription)")
            }
        }
        docs.append(SourceDoc(id: id, title: title, kind: .pdf, fileName: fileName, state: state, prepared: nil))
        guard case .preparing = state else { return }
        do {
            let prepared = try await DocumentPreparer.pdf(data) { [weak self] message in
                Task { @MainActor in self?.setPreparing(id, message) }
            }
            guard let index = docs.firstIndex(where: { $0.id == id }) else { return }
            docs[index].prepared = prepared
            docs[index].state = .waiting
            pump()
        } catch {
            setState(id, .attention(String(describing: error)))
        }
    }

    private func setPreparing(_ id: String, _ message: String) {
        if let index = docs.firstIndex(where: { $0.id == id }), case .preparing = docs[index].state {
            docs[index].state = .preparing(message)
        }
    }

    private func newDocId() -> String {
        "doc-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    func addPhoto(_ data: Data) {
        Task {
            photoCount += 1
            let title = "Photo \(photoCount)"
            if let prepared = await DocumentPreparer.fromImageData(data) { add(prepared, title: title) }
            else { addFailed(title: title, error: PrepareError.unreadable) }
        }
    }

    func addText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        add(DocumentPreparer.fromText(trimmed), title: "Pasted: " + String(firstLine.prefix(36)))
    }

    private func addFailed(title: String, error: Error) {
        let id = "failed-" + UUID().uuidString
        docs.append(SourceDoc(id: id, title: title, kind: .pdf, fileName: "", state: .attention(String(describing: error)), prepared: nil))
    }

    private func add(_ prepared: PreparedDocument, title: String) {
        let id = newDocId()
        let fileName = "\(id).\(prepared.fileExtension)"
        var state = State.waiting
        if let files = store?.files {
            do {
                try files.ensureDocsDirectory()
                try prepared.data.write(to: files.docsDirectory.appendingPathComponent(fileName), options: .atomic)
            } catch {
                state = .attention("The file could not be saved on this phone: \(error.localizedDescription)")
            }
        }
        let kind: DocumentKind = prepared.kind == "pdf" ? .pdf : (prepared.kind == "image" ? .image : .unknown("text"))
        docs.append(SourceDoc(id: id, title: title, kind: kind, fileName: fileName, state: state, prepared: prepared))
        if state == .waiting { pump() }
    }

    func retry(_ id: String) {
        guard let index = docs.firstIndex(where: { $0.id == id }), docs[index].prepared != nil else { return }
        docs[index].state = .waiting
        pump()
    }

    func remove(_ id: String) {
        guard let doc = docs.first(where: { $0.id == id }) else { return }
        drafts.removeAll { $0.sourceDocId == id }
        dayDrafts.removeAll { $0.sourceDocId == id }
        docs.removeAll { $0.id == id }
        outcomes[id] = nil
        // A document whose bookings are in the trip is part of it now: only its row goes.
        if !committedDocIds.contains(id) { deleteFile(doc) }
    }

    private func deleteFile(_ doc: SourceDoc) {
        guard let files = store?.files, !doc.fileName.isEmpty else { return }
        try? FileManager.default.removeItem(at: files.docsDirectory.appendingPathComponent(doc.fileName))
    }

    /// Throws away documents that were copied but never committed.
    func discard() {
        worker?.cancel()
        for doc in docs { deleteFile(doc) }
        docs = []; drafts = []; dayDrafts = []
    }

    // MARK: Extraction

    private func pump() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let id = self.docs.first(where: { $0.state == .waiting })?.id {
                await self.process(id)
            }
            self?.worker = nil
        }
    }

    private func setState(_ id: String, _ state: State) {
        if let index = docs.firstIndex(where: { $0.id == id }) { docs[index].state = state }
    }

    private func process(_ id: String) async {
        guard let doc = docs.first(where: { $0.id == id }), let prepared = doc.prepared else { return }
        setState(id, .reading)
        do {
            let response = try await fetch(prepared)
            let existing = existingBookings
            let result = DraftFactory.makeDrafts(from: response, sourceDocId: id, existing: existing)
            if result.bookings.isEmpty && result.days.isEmpty {
                setState(id, .attention("Nothing that looks like a booking was found in this document."))
                return
            }
            for draft in result.bookings {
                if !draft.mergeKey.isEmpty, drafts.contains(where: { $0.mergeKey == draft.mergeKey && $0.kind == draft.kind }) {
                    draft.isDuplicate = true
                    draft.accepted = false
                }
            }
            drafts.append(contentsOf: result.bookings)
            DraftFactory.resolveZones(drafts, existing: Array(existing.values), homeZone: homeZone)
            markBookingsAlreadyInTrip(result.bookings)
            dayDrafts.append(contentsOf: result.days)
            for warning in response.warnings where !warnings.contains(warning) { warnings.append(warning) }
            setState(id, .read(bookings: result.bookings.count, days: result.days.count))
            if autoAdd { addToTrip(docId: id) }
        } catch {
            setState(id, .attention(Self.reason(for: error)))
        }
    }

    /// A booking the trip already holds (same flight on the same day, same stay...) is not added
    /// again: the draft is set aside as a duplicate. Drafts the server matched to a booking
    /// (`existingId`) update it instead and are left alone.
    private func markBookingsAlreadyInTrip(_ new: [DraftBooking]) {
        let existing = Array(existingBookings.values)
        guard !existing.isEmpty else { return }
        let tripPlaces = store?.trip?.places ?? [:]
        for draft in new where draft.existingId == nil && draft.accepted {
            // Stations with the trip's names get the trip's place ids; others are compared by name.
            let book = PlaceBook(existing: Array(tripPlaces.values))
            guard case .success(let built) = BookingBuilder.build(
                draft, existing: nil, homeZone: homeZone, places: book, bookingId: "check", documentId: nil) else { continue }
            let names = book.created.reduce(into: tripPlaces.mapValues(\.name)) { $0[$1.id] = $1.name }
            guard let match = DuplicateBookings.existing(matching: built.booking, in: existing, placeName: { names[$0] })
            else { continue }
            draft.isDuplicate = true
            draft.accepted = false
            draft.duplicateOf = match.id
        }
    }

    // MARK: Adding straight to the trip (after onboarding)

    /// After onboarding, what a document holds goes into the trip as soon as it is read, without
    /// a Confirm step. Values to check are kept on each booking as a "needs a check" marker.
    var autoAdd = false

    /// What happened to each document's bookings when they were added, by document id.
    struct DocOutcome: Equatable {
        var added = 0
        var updated = 0
        var alreadyInTrip = 0
        /// Bookings that could not be added as read (a value is missing): fixed on Confirm.
        var needDetails = 0
        var failure: String?
    }
    private(set) var outcomes: [String: DocOutcome] = [:]
    /// Titles of bookings added by hand straight into the trip.
    private(set) var addedByHand: [String] = []

    /// Drafts read or entered but not in the trip yet (they need details first).
    var pendingDrafts: [DraftBooking] { drafts.filter { $0.accepted } }

    /// Adds a read document's bookings and itinerary days to the trip. Bookings that cannot be
    /// built as read stay here for the Confirm screen; duplicates are left out.
    private func addToTrip(docId: String) {
        let mine = drafts.filter { $0.sourceDocId == docId }
        let ready = mine.filter { $0.accepted && problems(for: $0).isEmpty }
        let days = dayDrafts.filter { $0.sourceDocId == docId }
        var outcome = DocOutcome()
        outcome.alreadyInTrip = mine.filter(\.isDuplicate).count
        outcome.needDetails = mine.filter { $0.accepted && !problems(for: $0).isEmpty }.count
        if !ready.isEmpty || !days.isEmpty {
            guard let summary = commitPart(drafts: ready, days: days, docIds: [docId]) else {
                // Not added: the card offers "Try again" (read and add once more).
                let reason = commitError ?? "The bookings could not be added."
                drafts.removeAll { $0.sourceDocId == docId }
                dayDrafts.removeAll { $0.sourceDocId == docId }
                commitError = nil
                setState(docId, .attention("Read, but not added to your trip: " + reason))
                return
            }
            outcome.added = summary.addedBookings
            outcome.updated = summary.updated
        }
        // What went in (and the duplicates) leaves the session; the rest waits for Confirm.
        let gone = Set(ready.map(\.id)).union(mine.filter(\.isDuplicate).map(\.id))
        drafts.removeAll { gone.contains($0.id) }
        dayDrafts.removeAll { $0.sourceDocId == docId }
        outcomes[docId] = outcome
    }

    /// Adds the drafts still waiting (fixed on Confirm). Returns false with `commitError` set.
    @discardableResult
    func addPending() -> Bool {
        let ready = pendingDrafts
        guard !ready.isEmpty || !dayDrafts.isEmpty else { return true }
        let docIds = Set(ready.compactMap(\.sourceDocId)).union(dayDrafts.compactMap(\.sourceDocId))
        guard commitPart(drafts: ready, days: dayDrafts, docIds: docIds) != nil else { return false }
        for docId in docIds {
            var outcome = outcomes[docId] ?? DocOutcome()
            outcome.added += ready.filter { $0.sourceDocId == docId && $0.existingId == nil }.count
            outcome.needDetails = 0
            outcomes[docId] = outcome
        }
        addedByHand += ready.filter { $0.sourceDocId == nil }.map(\.title)
        let gone = Set(ready.map(\.id))
        drafts.removeAll { gone.contains($0.id) || $0.isDuplicate }
        dayDrafts = []
        return true
    }

    /// Ends an import after onboarding: files of documents that never went into the trip are
    /// deleted (those that did are part of the trip now).
    func finish() {
        worker?.cancel()
        for doc in docs where !committedDocIds.contains(doc.id) { deleteFile(doc) }
        docs = []; drafts = []; dayDrafts = []
    }

    /// Nothing is reading, waiting to be fixed or failed: the import can end.
    var isIdle: Bool {
        !isReading && pendingDrafts.isEmpty && !docs.contains { if case .attention = $0.state { return true } else { return false } }
    }

    /// First and last day of the trip (the trip's days, or the dates given in onboarding), if any.
    var hintStart: CalendarDate? { store?.trip?.days.first?.date ?? plannedStart }
    var hintEnd: CalendarDate? { store?.trip?.days.last?.date ?? plannedEnd }

    var existingBookings: [String: Booking] { store?.trip?.bookings ?? [:] }

    private func fetch(_ prepared: PreparedDocument) async throws -> ExtractResponse {
        #if DEBUG
        if CannedExtraction.isOn {
            try await Task.sleep(for: .milliseconds(700))
            return try CannedExtraction.response()
        }
        #endif
        guard let config = settings?.config else { throw BackendError.notConfigured }
        guard let session = account?.sessionToken else { throw BackendError.notSignedIn }
        let client = BackendClient(config: config, session: session)
        let request = ExtractRequest(
            kind: prepared.kind,
            dataBase64: prepared.kind == "text" ? nil : prepared.data.base64EncodedString(),
            mediaType: prepared.mediaType, text: prepared.text, ocrText: prepared.ocrText,
            known: knownBookings(), homeZone: homeZone,
            tripStart: hintStart?.description, tripEnd: hintEnd?.description)
        return try await client.extract(request, documentBytes: prepared.data)
    }

    private func knownBookings() -> [KnownBooking]? {
        let list = existingBookings.values.sorted { $0.id < $1.id }.map { booking -> KnownBooking in
            let anchors = booking.anchors
            return KnownBooking(
                id: booking.id, type: booking.type.rawValue, provider: booking.provider.nonEmpty, reference: booking.reference,
                start: anchors.first?.time.local, end: anchors.count > 1 ? anchors.last?.time.local : nil)
        }.filter { ["flight", "stay", "activity", "transport"].contains($0.type) }
        return list.isEmpty ? nil : list
    }

    static func reason(for error: Error) -> String {
        switch error {
        case BackendError.notConfigured:
            return "No server is set up on this phone, so this document cannot be read automatically. Add the booking by hand, or add a server in Settings and try again."
        case BackendError.offline:
            return "The server could not be reached; the phone may be offline. Try again later, or add the booking by hand."
        case BackendError.extractUnconfigured:
            return "The server is reachable, but reading documents is not switched on there. Add the booking by hand."
        case BackendError.unreadable:
            return "No booking could be read from this document. Add the booking by hand."
        case BackendError.notSignedIn, BackendError.sessionInvalid:
            return "Sign in again to read documents automatically, then try again. You can also add the booking by hand."
        case let error as BackendError:
            return error.description
        case is CancellationError:
            return "Cancelled."
        default:
            return error.localizedDescription
        }
    }

    // MARK: Manual drafts

    func addManual(_ draft: DraftBooking) {
        drafts.append(draft)
        guard autoAdd else { return }
        markBookingsAlreadyInTrip([draft])
        if draft.isDuplicate {
            drafts.removeAll { $0.id == draft.id }
            commitError = "\(draft.title) is already in your trip."
            return
        }
        if commitPart(drafts: [draft], days: [], docIds: []) != nil {
            addedByHand.append(draft.title)
            drafts.removeAll { $0.id == draft.id }
        }
    }

    // MARK: Review state

    var acceptedDrafts: [DraftBooking] { drafts.filter(\.accepted) }
    var isReading: Bool { docs.contains {
        switch $0.state {
        case .reading, .waiting, .preparing: return true
        case .read, .attention: return false
        }
    } }

    func problems(for draft: DraftBooking) -> [String] {
        BookingBuilder.problems(draft, existing: draft.existingId.flatMap { existingBookings[$0] }, homeZone: homeZone)
    }

    var hasBlockingProblems: Bool { acceptedDrafts.contains { !problems(for: $0).isEmpty } }

    /// At least one booking (read from a document or added by hand) or itinerary line is there
    /// to add. Documents may still be reading.
    var hasUsableDrafts: Bool {
        !acceptedDrafts.isEmpty || dayDrafts.contains { $0.items.contains(where: \.include) }
    }

    /// Why "Continue" is not available yet, or nil when it is.
    var continueBlockedReason: String? {
        guard !hasUsableDrafts else { return nil }
        return isReading ? "Reading your documents…" : "Add a booking to continue"
    }

    // MARK: Itinerary lines that belong to a booking

    /// Item id to the draft booking it is part of. Same rule as the commit.
    var foldedItems: [UUID: UUID] {
        let owners = store?.trip?.ownerBookingIds ?? []
        var candidates: [ItineraryFolder.Candidate] = []
        var draftByKey: [String: UUID] = [:]
        for draft in acceptedDrafts {
            if let existingId = draft.existingId, !owners.contains(existingId) { continue }
            let existing = draft.existingId.flatMap { existingBookings[$0] }
            let places = PlaceBook(existing: [])
            guard case .success(let built) = BookingBuilder.build(
                draft, existing: existing, homeZone: homeZone, places: places, bookingId: "check", documentId: nil) else { continue }
            let key = draft.id.uuidString
            candidates.append(.init(key: key, booking: built.booking))
            draftByKey[key] = draft.id
        }
        var result: [UUID: UUID] = [:]
        for (itemId, key) in ItineraryFolder.assign(days: dayDrafts, candidates: candidates) {
            if let draftId = draftByKey[key] { result[itemId] = draftId }
        }
        return result
    }

    // MARK: Commit

    /// Builds the trip from accepted drafts and writes it. Returns false (with `commitError` set) on failure.
    @discardableResult
    func commit() -> Bool {
        let usedDocIds = Set(acceptedDrafts.compactMap(\.sourceDocId))
            .union(dayDrafts.filter { $0.items.contains(where: \.include) }.compactMap(\.sourceDocId))
        guard commitPart(drafts: drafts, days: dayDrafts, docIds: usedDocIds) != nil else { return false }
        for doc in docs where !usedDocIds.contains(doc.id) { deleteFile(doc) }
        // Drafts are left in place: the Confirm screen may still be on screen for a moment, and
        // removing rows from under a ForEach over bindings traps.
        return true
    }

    /// Documents whose bookings or days are in the trip (their files stay).
    private(set) var committedDocIds: Set<String> = []

    /// Builds the given drafts (accepted ones), days and documents into the trip and writes it.
    /// Returns the summary, or nil with `commitError` set.
    private func commitPart(drafts: [DraftBooking], days: [DraftDay], docIds: Set<String>) -> ImportSummary? {
        guard let store else { return nil }
        commitError = nil
        let documents = docs.filter { docIds.contains($0.id) && !$0.fileName.isEmpty }.map {
            Document(id: $0.id, kind: $0.kind, title: $0.title, file: $0.fileName)
        }
        let creating = store.trip == nil
        let calendar = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let today = CalendarDate(year: calendar.year ?? 2026, month: calendar.month ?? 1, day: calendar.day ?? 1) ?? CalendarDate(year: 2026, month: 1, day: 1)!
        do {
            let outcome = try TripImporter.run(
                drafts: drafts, days: days, documents: documents, base: store.base, edits: store.edits,
                title: tripTitle, homeZone: homeZone, today: today,
                plannedRange: creating ? plannedStart.flatMap { first in plannedEnd.map { (first: first, last: $0) } } : nil)
            let meta = creating ? TripMeta(tripId: tripId, homeZone: homeZone, isDemo: false) : nil
            try store.commitImport(outcome, newTripMeta: meta)
            committedDocIds.formUnion(docIds)
            committed = outcome.summary
            return outcome.summary
        } catch {
            commitError = error.description
            return nil
        }
    }

    /// Saves what the person changed while checking a booking that is already in the trip
    /// (`draft.existingId`): the booking is rebuilt from the draft through the same path as an
    /// import, and its "needs a check" marker keeps only the values still not looked at. A
    /// discarded draft removes the booking.
    @discardableResult
    func saveReview(_ draft: DraftBooking, documentId: String?) -> Bool {
        guard let store, let bookingId = draft.existingId else { return false }
        if !draft.accepted {
            return store.removeOwnerBooking(bookingId)
        }
        guard commitPart(drafts: [draft], days: [], docIds: []) != nil else { return false }
        let left = DraftFactory.review(of: draft, documentId: documentId)
        return store.setReview(left, ofBooking: bookingId)
    }
}
