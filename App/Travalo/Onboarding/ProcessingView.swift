import SwiftUI
import TripCore

/// The real work after onboarding's questions, one stage at a time: read the documents and build
/// the trip, find its places, plan its journeys, save it to the account. A stage that fails stops
/// and offers "Try again" or "Continue anyway".
@MainActor
@Observable
final class ProcessingRun {
    enum Kind: Int, CaseIterable, Identifiable {
        case reading, places, journeys, saving
        var id: Int { rawValue }

        var title: String {
            switch self {
            case .reading: return "Reading your documents"
            case .places: return "Finding your places"
            case .journeys: return "Planning your journeys"
            case .saving: return "Saving to your account"
            }
        }

        var symbol: String {
            switch self {
            case .reading: return "doc.text.magnifyingglass"
            case .places: return "mappin.and.ellipse"
            case .journeys: return "tram.fill"
            case .saving: return "icloud.and.arrow.up"
            }
        }
    }

    enum StageState: Equatable {
        case waiting, running, done, skipped
        case failed(String)
        /// Waiting for the person to answer a question (whether to extend the dates).
        case asking(String)
    }

    struct DocResult: Identifiable, Equatable {
        let id: String
        var title: String
        var text: String
        var ok: Bool?
    }

    private(set) var states: [Kind: StageState] = [:]
    private(set) var details: [Kind: String] = [:]
    private(set) var docResults: [DocResult] = []
    /// Bookings that need fixing before they can go in (shown with "Check them").
    private(set) var needsReview = 0
    private(set) var finished = false
    /// The documents run outside the chosen dates: the range that would hold everything.
    private(set) var extendQuestion: (first: CalendarDate, last: CalendarDate)?
    @ObservationIgnored private var askedAboutDates = false
    private(set) var current: Kind = .reading

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var started = false

    struct Services {
        let session: ImportSession
        let store: TripStore
        let resolver: PlaceResolver
        let journeys: JourneyCoordinator
        let sync: SyncEngine
        let account: Account
    }
    @ObservationIgnored private var services: Services?

    /// Journeys planned here: those of the trip's first days (what the home opens on). The rest
    /// are planned by the home as each day is shown, with placeholder rows meanwhile.
    static let maxJourneys = 6
    static let firstDays = 2

    func state(_ kind: Kind) -> StageState { states[kind] ?? .waiting }

    var progress: Double {
        let done = Kind.allCases.filter { [.done, .skipped].contains(state($0)) }.count
        let running = Kind.allCases.contains { state($0) == .running } ? 0.5 : 0
        return (Double(done) + running) / Double(Kind.allCases.count)
    }

    func start(_ services: Services) {
        guard !started else { return }
        started = true
        self.services = services
        run(from: .reading)
    }

    /// Widens the trip to hold every document's dates.
    func extendDates() {
        guard let services, let wider = extendQuestion else { return }
        services.session.plannedStart = wider.first
        services.session.plannedEnd = wider.last
        askedAboutDates = true
        extendQuestion = nil
        run(from: .reading)
    }

    /// Keeps the chosen dates: bookings and itinerary days wholly outside them are left out.
    func keepDates() {
        guard let services, let start = services.session.plannedStart, let end = services.session.plannedEnd else { return }
        let session = services.session
        for draft in session.acceptedDrafts {
            if let range = session.range(of: draft), range.last < start || range.first > end { draft.accepted = false }
        }
        for index in session.dayDrafts.indices where session.dayDrafts[index].date < start || session.dayDrafts[index].date > end {
            for item in session.dayDrafts[index].items.indices { session.dayDrafts[index].items[item].include = false }
        }
        askedAboutDates = true
        extendQuestion = nil
        run(from: .reading)
    }

    func retry() {
        if current == .reading, let session = services?.session {
            for doc in session.docs { if case .attention = doc.state, doc.prepared != nil { session.retry(doc.id) } }
        }
        run(from: current)
    }

    /// Skips the failed stage. For reading, bookings that still need fixing are left out.
    func continueAnyway() {
        if current == .reading, let session = services?.session {
            for draft in session.acceptedDrafts where !session.problems(for: draft).isEmpty { draft.accepted = false }
            for doc in session.docs where doc.isFailed { session.remove(doc.id) }
            run(from: .reading)
            return
        }
        states[current] = .skipped
        if let next = Kind(rawValue: current.rawValue + 1) { run(from: next) } else { finish() }
    }

    private func run(from kind: Kind) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            var stage: Kind? = kind
            while let current = stage {
                self.current = current
                self.states[current] = .running
                let ok = await self.perform(current)
                if Task.isCancelled { return }
                guard ok else { return }
                self.states[current] = .done
                stage = Kind(rawValue: current.rawValue + 1)
            }
            self.finish()
        }
    }

    /// Called a moment after the last stage finishes (into the app).
    @ObservationIgnored var onFinished: (() -> Void)?

    private func finish() {
        withAnimation(.snappy) { finished = true }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            self?.onFinished?()
        }
    }

    // MARK: Stages

    private func perform(_ kind: Kind) async -> Bool {
        guard let services else { return false }
        switch kind {
        case .reading: return await read(services)
        case .places: return await findPlaces(services)
        case .journeys: return await planJourneys(services)
        case .saving: return await save(services)
        }
    }

    private func read(_ s: Services) async -> Bool {
        let session = s.session
        // Keep the screen moving even when documents were read before this screen opened.
        try? await Task.sleep(for: .milliseconds(700))
        while session.isReading {
            refreshDocs(session)
            details[.reading] = "Reading \(session.docs.filter(\.isBusy).count) of \(session.docs.count)"
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return false }
        }
        refreshDocs(session)
        let failed = session.docs.filter(\.isFailed)
        if !failed.isEmpty {
            states[.reading] = .failed(failed.count == 1
                ? "1 document could not be read."
                : "\(failed.count) documents could not be read.")
            return false
        }
        needsReview = session.acceptedDrafts.filter { !session.problems(for: $0).isEmpty }.count
        if needsReview > 0 {
            states[.reading] = .failed(needsReview == 1
                ? "1 booking needs a check before it can go in."
                : "\(needsReview) bookings need a check before they can go in.")
            return false
        }
        if !session.didCommit, !askedAboutDates,
           let start = session.plannedStart, let end = session.plannedEnd,
           let range = session.documentRange(), range.first < start || range.last > end {
            let wider = (first: min(start, range.first), last: max(end, range.last))
            extendQuestion = wider
            states[.reading] = .asking("Your documents run from \(range.first.displayText) to \(range.last.displayText), outside the dates you chose (\(start.displayText) to \(end.displayText)).")
            return false
        }
        if !session.didCommit {
            guard session.commit() else {
                states[.reading] = .failed(session.commitError ?? "The trip could not be built.")
                return false
            }
        }
        let summary = session.committed
        let count = summary?.addedBookings ?? 0
        details[.reading] = count == 0 ? "No bookings yet: your days are ready to fill"
            : (count == 1 ? "1 booking added" : "\(count) bookings added")
        return true
    }

    private func refreshDocs(_ session: ImportSession) {
        docResults = session.docs.map { doc in
            switch doc.state {
            case .preparing(let message): return DocResult(id: doc.id, title: doc.title, text: message, ok: nil)
            case .waiting: return DocResult(id: doc.id, title: doc.title, text: "Waiting", ok: nil)
            case .reading: return DocResult(id: doc.id, title: doc.title, text: "Reading", ok: nil)
            case .read(let bookings, let days):
                var text = bookings == 1 ? "1 booking" : "\(bookings) bookings"
                if days > 0 { text += days == 1 ? ", 1 itinerary day" : ", \(days) itinerary days" }
                return DocResult(id: doc.id, title: doc.title, text: text, ok: true)
            case .attention(let reason): return DocResult(id: doc.id, title: doc.title, text: reason, ok: false)
            }
        }
    }

    private func findPlaces(_ s: Services) async -> Bool {
        guard let trip = s.store.trip else { return true }
        let total = PlaceResolver.needs(in: trip).count
        details[.places] = total == 0 ? "Nothing to look up" : "Looking up \(total) \(total == 1 ? "place" : "places")"
        try? await Task.sleep(for: .milliseconds(500))
        await s.resolver.resolveMissing(store: s.store)
        while s.resolver.isWorking {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return false }
        }
        if total > 0 {
            let left = s.store.trip.map { PlaceResolver.needs(in: $0).count } ?? 0
            let found = total - left
            details[.places] = left == 0 ? "Found \(found) on the map"
                : "Found \(found) of \(total); check the rest later"
        }
        return true
    }

    private func planJourneys(_ s: Services) async -> Bool {
        guard let trip = s.store.trip else { return true }
        var wanted: [String] = []
        for day in trip.days.prefix(Self.firstDays) {
            for entry in schedule(day, in: trip).entries where trip.journeys[entry.item.id] == nil
                && JourneyRules.needsJourney(entry, in: trip) {
                wanted.append(entry.item.id)
            }
        }
        wanted = Array(wanted.prefix(Self.maxJourneys))
        if wanted.isEmpty {
            details[.journeys] = "No journeys to plan yet"
            try? await Task.sleep(for: .milliseconds(500))
            return true
        }
        for (index, itemId) in wanted.enumerated() {
            details[.journeys] = "Journey \(index + 1) of \(wanted.count)"
            await s.journeys.ensureJourney(for: itemId, store: s.store, resolver: s.resolver)
            if Task.isCancelled { return false }
        }
        let planned = wanted.filter { s.store.trip?.journeys[$0] != nil }.count
        details[.journeys] = planned == 1 ? "1 journey planned" : "\(planned) journeys planned"
        return true
    }

    private func save(_ s: Services) async -> Bool {
        guard s.account.isSignedIn else {
            details[.saving] = "Not signed in: kept on this phone"
            return true
        }
        details[.saving] = "Uploading your trip"
        await s.sync.syncNow()
        switch s.sync.status {
        case .idle:
            let docs = s.store.base?.documents.filter { SyncEngine.contentType(for: $0) != nil }.count ?? 0
            details[.saving] = docs == 0 ? "Saved" : "Saved with \(docs) \(docs == 1 ? "document" : "documents")"
            return true
        case .offline:
            states[.saving] = .failed("You look offline. Your trip is on this phone and saves when you are back online.")
            return false
        case .failed(let message):
            states[.saving] = .failed(message)
            return false
        case .off, .syncing:
            states[.saving] = .failed("Not saved yet. It will be saved the next time the app syncs.")
            return false
        }
    }
}

private extension ImportSession.SourceDoc {
    var isBusy: Bool {
        switch state {
        case .preparing, .waiting, .reading: return true
        default: return false
        }
    }

    var isFailed: Bool {
        if case .attention = state { return true }
        return false
    }
}

// MARK: - View

/// The full-screen processing view over a photo.
struct ProcessingView: View {
    @Bindable var run: ProcessingRun
    let session: ImportSession
    var onOpen: () -> Void
    @State private var reviewing = false

    var body: some View {
        ZStack(alignment: .top) {
            PhotoBackdrop(photo: .tower, solidFrom: 0.55)
            VStack(alignment: .leading, spacing: 18) {
                Spacer(minLength: 120)
                VStack(alignment: .leading, spacing: 8) {
                    Text(run.finished ? "Your trip is ready" : "Building your trip")
                        .font(.system(size: 32, weight: .bold))
                        .contentTransition(.opacity)
                    ProgressView(value: run.progress)
                        .tint(run.finished ? Color.tvGreen : Color.tvAccentText)
                        .animation(.easeInOut(duration: 0.5), value: run.progress)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(ProcessingRun.Kind.allCases.enumerated()), id: \.element) { index, kind in
                        stageRow(kind)
                            .slideIn(index: index)
                        if kind == .reading, !run.docResults.isEmpty, run.state(.reading) != .done {
                            docList.padding(.leading, 44).padding(.bottom, 6)
                        }
                    }
                }
                .padding(14)
                .background(Color.tvCard.opacity(0.88), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.tvBorder) }
                Spacer(minLength: 0)
                footer
            }
            .padding(20)
        }
        .foregroundStyle(Color.tvText)
        .background(Color.tvPage.ignoresSafeArea())
        .sheet(isPresented: $reviewing, onDismiss: { run.retry() }) {
            NavigationStack {
                ScrollView { ConfirmContent(session: session).padding(16) }
                    .foregroundStyle(Color.tvText)
                    .pageBackground()
                    .navigationTitle("Check what was read")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { reviewing = false } } }
            }
            .presentationBackground(Color.tvPage)
        }
    }

    private func stageRow(_ kind: ProcessingRun.Kind) -> some View {
        let state = run.state(kind)
        return HStack(alignment: .top, spacing: 14) {
            StageIcon(state: state, symbol: kind.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title)
                    .font(.tvHeadline)
                    .foregroundStyle(state == .waiting ? Color.tvSecondary : Color.tvText)
                if case .failed(let reason) = state {
                    Text(reason).font(.tvCaption).foregroundStyle(Color.tvWarning).fixedSize(horizontal: false, vertical: true)
                } else if case .asking(let question) = state {
                    Text(question).font(.tvCaption).foregroundStyle(Color.tvAccentText).fixedSize(horizontal: false, vertical: true)
                } else if state == .skipped {
                    Text("Skipped").tvSecondaryText()
                } else if let detail = run.details[kind], state != .waiting {
                    Text(detail).tvSecondaryText().contentTransition(.opacity)
                        .animation(.easeInOut, value: detail)
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .animation(.snappy, value: state)
    }

    private var docList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(run.docResults) { doc in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Group {
                        switch doc.ok {
                        case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.tvGreen)
                        case false?: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.tvWarning)
                        case nil: PulsingDot(size: 6).frame(width: 14)
                        }
                    }
                    .font(.caption)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(doc.title).font(.system(.footnote).weight(.semibold)).lineLimit(1)
                        Text(doc.text).font(.caption).foregroundStyle(doc.ok == false ? Color.tvWarning : Color.tvSecondary)
                            .lineLimit(2)
                    }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: run.docResults)
    }

    @ViewBuilder private var footer: some View {
        if run.finished {
            Button("Open my trip", action: onOpen)
                .buttonStyle(.tvPrimary)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let wider = run.extendQuestion {
            VStack(spacing: 10) {
                Button("Extend to \(wider.first.displayText) – \(wider.last.displayText)") { run.extendDates() }
                    .buttonStyle(.tvPrimary)
                Button("Keep my dates") { run.keepDates() }.buttonStyle(.tvSecondary)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if case .failed = run.state(run.current) {
            VStack(spacing: 10) {
                if run.current == .reading, run.needsReview > 0 {
                    Button("Check them") { reviewing = true }.buttonStyle(.tvPrimary)
                } else {
                    Button("Try again") { run.retry() }.buttonStyle(.tvPrimary)
                }
                Button(run.current == .reading ? "Continue without them" : "Continue anyway") { run.continueAnyway() }
                    .buttonStyle(.tvSecondary)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            Text("This takes a moment. You can leave it running.")
                .tvSecondaryText()
                .frame(maxWidth: .infinity)
        }
    }
}

/// A stage's icon: a dim ring while waiting, a spinner while running, a green tick drawn in when
/// done, a warning when it failed.
private struct StageIcon: View {
    let state: ProcessingRun.StageState
    let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false

    var body: some View {
        ZStack {
            switch state {
            case .waiting:
                Circle().strokeBorder(Color.tvBorder, lineWidth: 2)
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.tvSecondary)
            case .running:
                Circle().fill(Color.tvAccentSurface)
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(Color.tvAccentText, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { spin = true }
                    }
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.tvAccentText)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
            case .done, .skipped:
                Circle().fill(state == .done ? Color.tvGreen.opacity(0.2) : Color.tvRaised)
                Circle().strokeBorder(state == .done ? Color.tvGreen.opacity(0.7) : Color.tvBorder, lineWidth: 2)
                DrawnCheckmark(color: state == .done ? .tvGreen : .tvSecondary).padding(8)
            case .asking:
                Circle().fill(Color.tvAccentSurface)
                Circle().strokeBorder(Color.tvAccentText.opacity(0.7), lineWidth: 2)
                Image(systemName: "calendar").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.tvAccentText)
            case .failed:
                Circle().fill(Color.tvWarning.opacity(0.18))
                Image(systemName: "exclamationmark").font(.system(size: 14, weight: .heavy)).foregroundStyle(Color.tvWarning)
            }
        }
        .frame(width: 30, height: 30)
        .transition(.scale.combined(with: .opacity))
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .waiting: return "Waiting"
        case .running: return "In progress"
        case .done: return "Done"
        case .skipped: return "Skipped"
        case .failed: return "Needs attention"
        case .asking: return "Question"
        }
    }
}
