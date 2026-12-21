import QuickLook
import SwiftUI
import TripCore

struct DocsView: View {
    @Environment(TripStore.self) private var store
    @Environment(SyncEngine.self) private var sync
    @State private var showSettings = false
    @State private var showImport = false
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let trip = store.trip {
                    let groups = BookingGroup.groups(for: trip)
                    if groups.isEmpty && sync.status == .syncing {
                        // First sync on a new phone: placeholders shaped like the booking list.
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Flights").tvOverline().skeleton()
                                ForEach(0..<4, id: \.self) { _ in SkeletonCard(lines: 3) }
                            }
                            .padding(16)
                        }
                    } else if groups.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "doc.text").font(.largeTitle).foregroundStyle(Color.tvSecondary)
                                .accessibilityHidden(true)
                            Text("No bookings yet").font(.tvHeadline)
                            Text("Flights, stays and tickets will be listed here.").tvSecondaryText()
                            Button("Add booking") { showImport = true }.buttonStyle(.tvSecondaryCompact).padding(.top, 8)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 20) {
                                let downloading = trip.documents.filter { sync.downloading.contains($0.id) }
                                if !downloading.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("Getting your documents").tvOverline()
                                        ForEach(downloading) { doc in DocumentSkeletonRow(title: doc.title) }
                                    }
                                    .transition(.opacity)
                                }
                                if let inbox = ImportInbox.shared.session, !inbox.isIdle {
                                    ImportInboxCard(session: inbox) { showImport = true }
                                }
                                ForEach(groups) { group in
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(group.title).tvOverline()
                                        ForEach(group.bookings) { booking in
                                            NavigationLink(value: BookingRoute(id: booking.id)) {
                                                BookingRow(trip: trip, booking: booking)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }
            .pageBackground()
            .navigationTitle("Docs")
            .toolbar {
                SettingsButton(isPresented: $showSettings)
                ToolbarItem(placement: .topBarLeading) {
                    Button { showImport = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add booking")
                }
            }
            .tripDestinations()
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showImport) { ImportFlowView() }
            #if DEBUG
            // Test hook: `-TravaloScreenshot bookingFlight|bookingStay` opens that booking's details.
            .task {
                guard let shot = DebugScreenshot.current, shot.isBookingDetail else { return }
                while store.trip == nil { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .milliseconds(600))
                if let id = store.trip.flatMap({ shot.booking(in: $0) })?.id { path.append(BookingRoute(id: id)) }
            }
            #endif
        }
    }
}

struct BookingGroup: Identifiable {
    let title: String
    let bookings: [Booking]
    var id: String { title }

    static func groups(for trip: EffectiveTrip) -> [BookingGroup] {
        let sorted = trip.bookings.values.sorted {
            (BookingText.sortInstant($0), $0.id) < (BookingText.sortInstant($1), $1.id)
        }
        func pick(_ match: (BookingType) -> Bool) -> [Booking] { sorted.filter { match($0.type) } }
        let candidates: [(String, [Booking])] = [
            ("Flights", pick { if case .flight = $0 { return true } else { return false } }),
            ("Stays", pick { if case .stay = $0 { return true } else { return false } }),
            ("Activities", pick { if case .activity = $0 { return true } else { return false } }),
            ("Transport", pick { if case .transport = $0 { return true } else { return false } }),
            ("Other", pick { $0.isUnknown }),
        ]
        return candidates.filter { !$0.1.isEmpty }.map { BookingGroup(title: $0.0, bookings: $0.1) }
    }
}

enum BookingText {
    static func sortInstant(_ booking: Booking) -> Date {
        switch booking.details {
        case .flight(let f): return f.scheduledDepart.instant
        case .stay(let s): return s.checkIn.instant
        case .activity(let a): return a.meetAt?.instant ?? .distantFuture
        case .transport(let t): return t.depart?.instant ?? .distantFuture
        case .unknown: return .distantFuture
        }
    }

    static func title(_ booking: Booking, trip: EffectiveTrip) -> String {
        let linked = trip.items.values.filter { $0.bookingId == booking.id }.sorted { $0.id < $1.id }.first?.title
        switch booking.details {
        case .flight(let f): return "\(f.number) · \(f.from.label) to \(f.to.label)"
        case .stay(let s): return s.name
        case .activity: return linked ?? booking.provider
        case .transport(let t): return linked ?? "\(t.mode.label) · \(booking.provider)"
        case .unknown(let type): return "\(booking.provider) (\(type))"
        }
    }

    static func dates(_ booking: Booking) -> String {
        switch booking.details {
        case .flight(let f): return f.scheduledDepart.shownDateTime
        case .stay(let s): return "\(s.checkIn.dateText) to \(s.checkOut.dateText)"
        case .activity(let a): return a.meetAt?.shownDateTime ?? "Time not set"
        case .transport(let t): return t.depart?.shownDateTime ?? "Time not set"
        case .unknown: return "Details not supported by this version"
        }
    }
}

private extension BookingType {
    var isUnknown: Bool { if case .unknown = self { return true } else { return false } }
}

/// Documents still being read (or that need attention) after the "Add booking" sheet was closed.
private struct ImportInboxCard: View {
    let session: ImportSession
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                if session.isReading { PulsingDot(size: 8).frame(width: 36, height: 36) } else {
                    KindBadge(symbol: "exclamationmark.circle.fill")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Adding documents").font(.tvHeadline)
                    Text(detail).tvSecondaryText()
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
            }
            .card(fill: .tvAccentSurface, border: .tvBorder)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        let reading = session.docs.filter(\.isBeingRead).count
        if reading > 0 { parts.append(reading == 1 ? "Reading 1 document…" : "Reading \(reading) documents…") }
        let failed = session.docs.filter { if case .attention = $0.state { return true } else { return false } }.count
        if failed > 0 { parts.append(failed == 1 ? "1 needs attention" : "\(failed) need attention") }
        let pending = session.pendingDrafts.count
        if pending > 0 { parts.append(pending == 1 ? "1 booking needs details" : "\(pending) bookings need details") }
        return parts.joined(separator: " · ")
    }
}

private struct BookingRow: View {
    let trip: EffectiveTrip
    let booking: Booking

    var body: some View {
        HStack(spacing: 12) {
            KindBadge(symbol: booking.type.symbol)
            VStack(alignment: .leading, spacing: 4) {
                Text(BookingText.title(booking, trip: trip)).font(.tvHeadline).multilineTextAlignment(.leading)
                Text(BookingText.dates(booking)).tvSecondaryText()
                HStack(spacing: 6) {
                    StatusPill(status: booking.status)
                    if booking.review != nil {
                        Pill(text: "Needs a check", color: .tvAmber, icon: "exclamationmark.circle.fill")
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Detail

struct BookingDetailView: View {
    @Environment(TripStore.self) private var store
    let bookingId: String
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        Group {
            if let trip = store.trip, let booking = trip.bookings[bookingId] {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            KindBadge(symbol: booking.type.symbol)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(BookingText.title(booking, trip: trip)).font(.tvTitle)
                                StatusPill(status: booking.status)
                            }
                        }
                        if let review = booking.review {
                            NeedsCheckPill(bookingId: booking.id, count: review.fields.count)
                        }
                        if let hero = hero(booking, trip: trip) { hero }
                        BookingFacts(facts: facts(booking, trip: trip))
                        if case .transport = booking.details { RideDetailsCard(bookingId: booking.id) }
                        if let place = place(of: booking, in: trip) {
                            PlaceCard(place: place, target: target(place, booking: booking), title: placeTitle(booking, place: place))
                        }
                        if case .stay = booking.details, let move = LuggageMoves.move(leaving: booking.id, in: trip) {
                            LuggageCard(move: move)
                        }
                        if !booking.steps.isEmpty { BookingStepsCard(steps: booking.steps, dayZone: nil) }
                        if case .stay = booking.details, trip.ownerBookingIds.contains(booking.id) {
                            Button("Rename") { renaming = true }.buttonStyle(.tvSecondary)
                        }
                        let docs = trip.documents(forBooking: booking.id)
                        if !docs.isEmpty { BookingDocuments(documents: docs) }
                        if case .stay = booking.details { PrivateNoteSection(bookingId: booking.id) }
                    }
                    .padding(16)
                }
                // The floating tab bar sits over the bottom of the scroll view.
                .contentMargins(.bottom, 40, for: .scrollContent)
            } else {
                Text("This booking no longer exists.").tvSecondaryText().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .pageBackground()
        .navigationTitle("Booking")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Rename this stay", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { store.renameStay(bookingId: bookingId, name: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: renaming) { _, on in
            if on, case .stay(let stay)? = store.trip?.bookings[bookingId]?.details { newName = stay.name }
        }
    }

    /// The place a booking leads to: a stay's own place, or an activity's meeting place.
    private func place(of booking: Booking, in trip: EffectiveTrip) -> Place? {
        switch booking.details {
        case .stay: return trip.stayPlace(forBooking: booking.id)
        case .activity(let activity): return activity.meetingPlaceId.flatMap { trip.places[$0] }
        default: return nil
        }
    }

    private func placeTitle(_ booking: Booking, place: Place) -> String {
        if case .stay(let stay) = booking.details { return stay.name }
        return place.name
    }

    private func target(_ place: Place, booking: Booking) -> DirectionsTarget? {
        guard let lat = place.lat, let lon = place.lon else { return nil }
        return DirectionsTarget(placeId: place.id, name: placeTitle(booking, place: place),
                                coordinate: .init(latitude: lat, longitude: lon), isApproximate: place.isApproximate)
    }

    private func zoneNote(_ a: LocalTime, _ b: LocalTime) -> (String?, String?) {
        guard a.timeZone.secondsFromGMT(for: a.instant) != b.timeZone.secondsFromGMT(for: b.instant) else { return (nil, nil) }
        return (a.zoneLabel, b.zoneLabel)
    }

    /// The two ends of the booking, big: flight, stay, ride or activity.
    private func hero(_ booking: Booking, trip: EffectiveTrip) -> BookingHero? {
        func placeName(_ id: String?) -> String? {
            guard let id else { return nil }
            return DisplayText.titled(trip.places[id]?.name ?? id)
        }
        switch booking.details {
        case .flight(let f):
            let depart = f.estimatedDepart ?? f.scheduledDepart
            let arrive = f.estimatedArrive ?? f.scheduledArrive
            let minutes = Int(arrive.instant.timeIntervalSince(depart.instant) / 60)
            let zones = zoneNote(depart, arrive)
            func city(_ a: Airport) -> String? { a.iata.isEmpty ? nil : DisplayText.titled(a.city).nonEmpty }
            return BookingHero(
                start: HeroSide(headline: f.from.label, headlineIsCode: !f.from.iata.isEmpty, name: city(f.from),
                                time: depart, was: f.estimatedDepart.flatMap { $0 == f.scheduledDepart ? nil : f.scheduledDepart },
                                zone: zones.0, chip: DisplayText.terminal(f.from)),
                end: HeroSide(headline: f.to.label, headlineIsCode: !f.to.iata.isEmpty, name: city(f.to),
                              time: arrive, was: f.estimatedArrive.flatMap { $0 == f.scheduledArrive ? nil : f.scheduledArrive },
                              zone: zones.1, chip: DisplayText.terminal(f.to), dayOffset: max(0, depart.day.days(until: arrive.day))),
                symbol: "airplane", middle: minutes > 0 ? durationText(minutes: minutes) : nil)
        case .stay(let s):
            let nights = s.checkIn.day.days(until: s.checkOut.day)
            return BookingHero(
                start: HeroSide(caption: "Check-in", time: s.checkIn),
                end: HeroSide(caption: "Check-out", time: s.checkOut),
                symbol: "moon.stars.fill", middle: nights > 0 ? (nights == 1 ? "1 night" : "\(nights) nights") : nil)
        case .activity(let a):
            let place = a.meetingPlaceId.flatMap { trip.places[$0] }
            let hasEnd = a.endsAt.map { $0.instant > (a.meetAt?.instant ?? .distantFuture) } ?? false
            let minutes = hasEnd ? Int(a.endsAt!.instant.timeIntervalSince(a.meetAt!.instant) / 60) : 0
            return BookingHero(
                start: HeroSide(caption: "Meet at", name: place.map { DisplayText.titled($0.name) }, time: a.meetAt),
                end: hasEnd ? HeroSide(caption: "Ends", time: a.endsAt) : nil,
                symbol: "clock", middle: minutes > 0 ? durationText(minutes: minutes) : nil)
        case .transport(let t):
            guard t.depart != nil || t.arrive != nil || t.fromPlaceId != nil || t.toPlaceId != nil else { return nil }
            let minutes = (t.depart != nil && t.arrive != nil) ? Int(t.arrive!.instant.timeIntervalSince(t.depart!.instant) / 60) : 0
            let zones = (t.depart != nil && t.arrive != nil) ? zoneNote(t.depart!, t.arrive!) : (nil, nil)
            return BookingHero(
                start: HeroSide(headline: placeName(t.fromPlaceId), time: t.depart, zone: zones.0),
                end: HeroSide(headline: placeName(t.toPlaceId), time: t.arrive, zone: zones.1,
                              dayOffset: (t.depart != nil && t.arrive != nil) ? max(0, t.depart!.day.days(until: t.arrive!.day)) : 0),
                symbol: t.mode.symbol, middle: minutes > 0 ? durationText(minutes: minutes) : nil)
        case .unknown:
            return nil
        }
    }

    /// Labelled facts, one per field that has a value. What the header and the hero already say is left out.
    private func facts(_ booking: Booking, trip: EffectiveTrip) -> [BookingFact] {
        var facts: [BookingFact] = []
        func add(_ label: String, _ value: String?, code: Bool = false, wide: Bool = false) {
            if let value = value?.nonEmpty { facts.append(BookingFact(label: label, value: value, isCode: code, wide: wide)) }
        }
        let provider = DisplayText.titled(booking.provider)
        switch booking.details {
        case .flight(let f):
            add("Airline", provider)
            add("Flight", f.number)
            add("Cabin", f.cabin.map(DisplayText.titled))
            add("Seat", f.seat)
            add("Baggage", f.baggage)
        case .stay(let s):
            add("Provider", provider)
            if place(of: booking, in: trip) == nil { add("Address", s.address, wide: true) }
            add("Address in Japanese", s.addressJapanese, wide: true)
            add("Title as printed", s.listingTitle, wide: true)
            add("Host", s.host.map(DisplayText.titled))
            add("Guests", s.guests.map(String.init))
            add("Details unlock", s.unlockAt?.shownDateTime, wide: true)
        case .activity(let a):
            add("Provider", provider)
            if place(of: booking, in: trip) == nil, let id = a.meetingPlaceId {
                add("Meeting place", trip.places[id].map { $0.name + ($0.address.map { ", " + $0 } ?? "") } ?? id, wide: true)
            }
            add("Participants", a.participants.map(String.init))
            add("Redemption", a.redemption, wide: true)
        case .transport(let t):
            // Train, car, seat, platform and the stations are on the ride's own card.
            add("Provider", provider)
            add("Mode", t.mode.label)
        case .unknown(let type):
            add("Provider", provider)
            add("Type", type)
            add("Details", "This version of the app does not know how to show this kind of booking.", wide: true)
        }
        add("Reference", booking.reference, code: true)
        // Short facts first so they pair up; long ones after.
        return facts.filter { !$0.wide } + facts.filter(\.wide)
    }
}


// MARK: - Documents

/// A document row while its file comes down from the account: shimmering in the row's shape.
struct DocumentSkeletonRow: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.tvRaised).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.tvBody).lineLimit(1)
                SkeletonBar(width: 90, height: 8)
            }
            Spacer()
        }
        .card()
        .skeleton()
    }
}

private struct BookingDocuments: View {
    @Environment(TripStore.self) private var store
    @Environment(SyncEngine.self) private var sync
    let documents: [TripCore.Document]
    @State private var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Documents").tvOverline()
            ForEach(documents) { doc in
                if sync.downloading.contains(doc.id) {
                    DocumentSkeletonRow(title: doc.title)
                } else if !store.hasDocumentFile(doc) && SyncEngine.contentType(for: doc) != nil {
                    Button { Task { await sync.syncNow() } } label: {
                        HStack(spacing: 10) {
                            KindBadge(symbol: "icloud.and.arrow.down")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(doc.title).font(.tvBody).foregroundStyle(Color.tvText).lineLimit(1)
                                Text("Not on this phone yet. Tap to download.").tvSecondaryText()
                            }
                            Spacer()
                        }
                        .card()
                    }
                    .buttonStyle(.plain)
                } else {
                Button {
                    if let dir = store.files?.docsDirectory { preview = dir.appendingPathComponent(doc.file) }
                } label: {
                    HStack(spacing: 10) {
                        KindBadge(symbol: doc.kind == .pdf ? "doc.fill" : (doc.kind == .image ? "photo.fill" : "text.alignleft"))
                        Text(doc.title).font(.tvBody).foregroundStyle(Color.tvText).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.tvSecondary).accessibilityHidden(true)
                    }
                    .card()
                }
                .buttonStyle(.plain)
                }
            }
        }
        .animation(.snappy, value: sync.downloading)
        .quickLookPreview($preview)
    }
}

// MARK: - Private note

/// A note kept only in this phone's Keychain (door code, lockbox). Hidden until revealed with
/// Face ID or the passcode, and hidden again when the app leaves the foreground.
private struct PrivateNoteSection: View {
    let bookingId: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var revealed = false
    @State private var note = ""
    @State private var message: String?
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Private note").tvOverline()
            VStack(alignment: .leading, spacing: 10) {
                if revealed {
                    TextField("", text: $note, prompt: tvPrompt("Door code, lockbox, anything private"), axis: .vertical)
                        .font(.tvBody)
                        .lineLimit(2...8)
                        .tvField()
                        .accessibilityLabel("Private note")
                    HStack {
                        Button("Save") {
                            saved = PrivateNoteVault.save(note, bookingId: bookingId)
                            message = saved ? "Saved on this phone only." : "Could not save the note."
                        }.buttonStyle(.tvSecondaryCompact)
                        Button("Hide") { hide() }.buttonStyle(.tvSecondaryCompact)
                    }
                } else {
                    Label(PrivateNoteVault.hasNote(bookingId: bookingId) ? "A note is saved. Hidden." : "Hidden until you unlock it.",
                          systemImage: "lock.fill")
                        .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                    Button(PrivateNoteVault.hasNote(bookingId: bookingId) ? "Reveal" : "Add a private note") { reveal() }
                        .buttonStyle(.tvSecondaryCompact)
                }
                if let message { Text(message).font(.tvCaption).foregroundStyle(Color.tvSecondary) }
                Text("Stored only on this phone. Never backed up or sent anywhere.").tvSecondaryText()
            }
            .card()
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { hide() } }
    }

    private func reveal() {
        Task {
            switch await PrivateNoteVault.authenticate(reason: "Show your private note for this stay") {
            case .ok:
                note = PrivateNoteVault.read(bookingId: bookingId)
                revealed = true
                message = nil
            case .cancelled:
                message = "Not unlocked."
            case .unavailable(let text):
                message = text
            }
        }
    }

    private func hide() {
        revealed = false
        note = ""
    }
}

// MARK: - Steps

/// The itinerary lines that belong to a booking, in clock order.
struct BookingStepsCard: View {
    let steps: [BookingStep]
    let dayZone: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Steps").tvOverline()
            ForEach(steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(step.time.map { dayZone.map($0.time(inDay:)) ?? $0.timeText } ?? "")
                        .tvTimeStyle(.subheadline).frame(minWidth: 48, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).font(.tvBody)
                        if let place = step.place { Text(place).tvSecondaryText() }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}
