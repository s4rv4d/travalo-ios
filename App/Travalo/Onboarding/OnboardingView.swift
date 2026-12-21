import SwiftUI
import TripCore

/// First run, full screen: welcome over photos → Sign in with Apple → the trip's first and last day →
/// add booking documents (read with those dates as hints) → processing (reading, places, journeys,
/// saving) → the app.
/// A person whose account already holds a trip is offered that trip after signing in.
struct OnboardingView: View {
    @Environment(TripStore.self) private var store
    @Environment(ServerSettings.self) private var settings
    @Environment(Account.self) private var account
    @Environment(SyncEngine.self) private var sync
    @Environment(ReminderCoordinator.self) private var reminders
    @Environment(PlaceResolver.self) private var resolver
    @Environment(JourneyCoordinator.self) private var journeys

    enum Step: Int, Comparable {
        case welcome, signIn, restore, dates, documents, processing
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    @State private var step: Step = .welcome
    @State private var forward = true
    @State private var session = ImportSession()
    @State private var run = ProcessingRun()
    @State private var remoteTrips: [BackendClient.TripSummary] = []
    @State private var checkingAccount = false
    @State private var reviewing = false
    @State private var opening = false

    var body: some View {
        ZStack {
            switch step {
            case .welcome:
                WelcomePager(onStart: { go(.signIn) }, onDemo: {
                    store.onboardingInProgress = false
                    store.loadDemo()
                })
                .transition(transition)
            case .signIn:
                signInStep.transition(transition)
            case .restore:
                RestoreTripView(trips: remoteTrips, onRestored: openApp, onNewTrip: { go(.dates) })
                    .transition(transition)
            case .documents:
                documentsStep.transition(transition)
            case .dates:
                TripDatesStep(session: session, onContinue: { go(.documents) })
                    .transition(transition)
            case .processing:
                ProcessingView(run: run, session: session, onOpen: openApp)
                    .transition(transition)
                    .onAppear {
                        // Into the app on its own once everything has run.
                        run.onFinished = { openApp() }
                        run.start(.init(session: session, store: store, resolver: resolver, journeys: journeys,
                                        sync: sync, account: account))
                    }
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: step)
        .foregroundStyle(Color.tvText)
        .background(Color.tvPage.ignoresSafeArea())
        .onAppear {
            session.bind(store: store, settings: settings, account: account)
            // Signed in already (an earlier run stopped part-way): go straight to the trip questions.
            if account.isSignedIn && step == .welcome {
                store.onboardingInProgress = true
                afterSignIn()
            }
        }
    }

    private var transition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity))
    }

    private func go(_ next: Step) {
        forward = next > step
        if next >= .signIn { store.onboardingInProgress = true }
        step = next
    }

    // MARK: Sign in

    private var signInStep: some View {
        ZStack(alignment: .top) {
            PhotoBackdrop(photo: .fuji, solidFrom: 0.62)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button { go(.welcome) } label: {
                        Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Back")
                    Spacer()
                    PhotoCredit(photo: .fuji)
                }
                Spacer(minLength: 0)
                Text("SIGN IN").font(.system(.footnote).weight(.bold)).tracking(1.2).foregroundStyle(Color.tvAccentText)
                Text("Save your trip\nto your account")
                    .font(.system(size: 34, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Your trip is kept in your account, so it is safe if you change phones. Door codes and private notes stay on this phone. Documents you import are read and backed up to your account, so do not import passports or visa QR codes.")
                    .font(.tvBody).foregroundStyle(Color.tvText.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                if checkingAccount {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking for your trips…").tvSecondaryText()
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                } else {
                    SignInPanel { afterSignIn() }.padding(.top, 6)
                    if !settings.isConfigured {
                        Button("Continue without an account") { go(.dates) }
                            .font(.system(.footnote).weight(.semibold))
                            .foregroundStyle(Color.tvSecondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    /// Offers the account's trips when it has any, else carries on to the trip's dates.
    private func afterSignIn() {
        checkingAccount = true
        Task {
            defer { checkingAccount = false }
            await account.refreshProfile(settings: settings)
            let trips = (try? await sync.remoteTrips()) ?? []
            remoteTrips = trips
            go(trips.isEmpty ? .dates : .restore)
        }
    }

    // MARK: Documents

    private var documentsStep: some View {
        VStack(spacing: 0) {
            StepHeader(title: "Add documents", index: 2, count: 3, onBack: { go(.dates) })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Add your bookings").font(.tvTitle)
                    Text("Flights, stays and tickets: PDFs, screenshots or a pasted email. Each one is read while you carry on.")
                        .tvSecondaryText()
                    AddDocumentsContent(session: session)
                    if !session.docs.isEmpty || !session.drafts.isEmpty {
                        Button { reviewing = true } label: {
                            Label("Check what was read", systemImage: "checklist").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.tvSecondary)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: 8) {
                // Only once something usable has been read or added; still-reading documents
                // carry on in the background once there is.
                Button("Continue") { go(.processing) }
                    .buttonStyle(.tvPrimary)
                    .disabled(!session.hasUsableDrafts)
                if let reason = session.continueBlockedReason {
                    Text(reason).tvSecondaryText().multilineTextAlignment(.center)
                        .accessibilityIdentifier("continue-reason")
                }
            }
            .animation(.snappy, value: session.hasUsableDrafts)
            .padding(20)
        }
        .sheet(isPresented: $reviewing) {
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

    // MARK: Into the app

    private func openApp() {
        guard !opening else { return }
        opening = true
        Task {
            await reminders.requestPermission(trip: store.trip)
            withAnimation(.easeInOut(duration: 0.4)) { store.onboardingInProgress = false }
        }
    }
}

/// Back button, title, and a three-segment progress bar for the question steps.
struct StepHeader: View {
    let title: String
    let index: Int
    let count: Int
    var onBack: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                if let onBack {
                    Button(action: onBack) { Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44) }
                        .accessibilityLabel("Back")
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                Spacer()
                Text(title).tvOverline()
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            HStack(spacing: 6) {
                ForEach(1...count, id: \.self) { i in
                    Capsule().fill(i <= index ? Color.tvAccent : Color.tvRaised).frame(height: 4)
                }
            }
            .animation(.snappy, value: index)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(index) of \(count)")
        }
        .padding(.horizontal, 20).padding(.top, 4)
    }
}

// MARK: - Dates

/// The trip's first and last day, asked before the documents so every extraction gets them as
/// hints (`tripStart` / `tripEnd`) for dates printed without a year.
struct TripDatesStep: View {
    @Bindable var session: ImportSession
    var onContinue: () -> Void

    @State private var firstDay = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    @State private var lastDay = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
    @State private var showZone = false

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: "Trip dates", index: 1, count: 3, onBack: nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("When is your trip?").font(.tvTitle)
                    Text("The first and last day of the trip. Every day in between gets its own plan, and your documents are read with these dates in mind.")
                        .tvSecondaryText()
                    VStack(spacing: 0) {
                        DatePicker("First day", selection: Binding(get: { firstDay }, set: { firstDay = $0; if lastDay < $0 { lastDay = $0 } }),
                                   displayedComponents: .date)
                            .environment(\.locale, Locale(identifier: "en_GB"))
                            .padding(.vertical, 6)
                        Divider().overlay(Color.tvHairline)
                        DatePicker("Last day", selection: $lastDay, in: firstDay..., displayedComponents: .date)
                            .environment(\.locale, Locale(identifier: "en_GB"))
                            .padding(.vertical, 6)
                    }
                    .font(.tvBody)
                    .card()
                    Text(daysText).font(.tvHeadline).foregroundStyle(Color.tvAccentText)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: daysText)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Trip name").tvOverline()
                        TextField("", text: $session.tripTitle, prompt: tvPrompt("My trip"))
                            .font(.tvBody)
                            .submitLabel(.done)
                            .tvField()
                            .accessibilityLabel("Trip name")
                    }
                    DisclosureGroup(isExpanded: $showZone) {
                        ZonePickerRow(title: "Time zone", zone: $session.homeZone).padding(.top, 8)
                        Text("Used for any time a document does not give a zone for.").tvSecondaryText()
                    } label: {
                        Text("Home time zone").font(.tvBody)
                    }
                    .card()
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            Button("Continue") { apply(); onContinue() }
                .buttonStyle(.tvPrimary)
                .padding(20)
        }
        .onAppear {
            if let start = session.plannedStart?.date, let end = session.plannedEnd?.date { firstDay = start; lastDay = end }
        }
    }

    private var daysText: String {
        let days = (Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: firstDay),
                                                    to: Calendar.current.startOfDay(for: max(firstDay, lastDay))).day ?? 0) + 1
        return days == 1 ? "1 day" : "\(days) days"
    }

    private func apply() {
        session.plannedStart = CalendarDate(firstDay)
        session.plannedEnd = CalendarDate(max(firstDay, lastDay))
    }
}

extension CalendarDate {
    init?(_ date: Date) {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
    }

    /// Noon of this day in the phone's calendar (for date pickers).
    var date: Date? {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }
}

extension ImportSession {
    /// The first and last day one booking covers, or nil when it cannot be built yet.
    func range(of draft: DraftBooking) -> (first: CalendarDate, last: CalendarDate)? {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        guard problems(for: draft).isEmpty,
              let today = CalendarDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1),
              let outcome = try? TripImporter.run(
                drafts: [draft], days: [], documents: [], base: nil, edits: Edits(), title: "",
                homeZone: homeZone, today: today, plannedRange: nil),
              let first = outcome.summary.firstDay, let last = outcome.summary.lastDay else { return nil }
        return (first, last)
    }

    /// The first and last day the documents read so far cover (bookings that can be built, and
    /// itinerary days), or nil when they hold no dates.
    func documentRange() -> (first: CalendarDate, last: CalendarDate)? {
        let usable = drafts.filter { $0.accepted && problems(for: $0).isEmpty }
        guard !usable.isEmpty || !dayDrafts.isEmpty else { return nil }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        guard let today = CalendarDate(year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1),
              let outcome = try? TripImporter.run(
                drafts: usable, days: dayDrafts, documents: [], base: nil, edits: Edits(), title: "",
                homeZone: homeZone, today: today, plannedRange: nil),
              let first = outcome.summary.firstDay, let last = outcome.summary.lastDay else { return nil }
        return (first, last)
    }
}

// MARK: - Restore

/// "Welcome back": the trips already in this account, on a phone that has none.
struct RestoreTripView: View {
    @Environment(SyncEngine.self) private var sync
    let trips: [BackendClient.TripSummary]
    var onRestored: () -> Void
    var onNewTrip: () -> Void
    @State private var restoring: String?
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .top) {
            PhotoBackdrop(photo: .tower, solidFrom: 0.5)
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 160)
                Text("Welcome back").font(.system(size: 34, weight: .bold))
                Text(trips.count == 1 ? "Your account has a trip. Open it on this phone, or start a new one."
                     : "Your account has \(trips.count) trips. Pick one to open on this phone, or start a new one.")
                    .font(.tvBody).foregroundStyle(Color.tvText.opacity(0.85))
                ForEach(Array(trips.enumerated()), id: \.element.id) { index, trip in
                    Button { restore(trip) } label: {
                        HStack(spacing: 12) {
                            KindBadge(symbol: "suitcase.fill")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(trip.name).font(.tvHeadline).foregroundStyle(Color.tvText)
                                Text("Saved \(Self.updated(trip.updatedAt))").tvSecondaryText()
                            }
                            Spacer()
                            if restoring == trip.tripId { ProgressView() } else {
                                Image(systemName: "icloud.and.arrow.down").foregroundStyle(Color.tvAccentText)
                            }
                        }
                        .card()
                        .skeleton(restoring == trip.tripId)
                    }
                    .buttonStyle(.plain)
                    .disabled(restoring != nil)
                    .slideIn(index: index)
                }
                if let problem { Text(problem).font(.tvCaption).foregroundStyle(Color.tvWarning) }
                Spacer(minLength: 0)
                Button("Start a new trip", action: onNewTrip).buttonStyle(.tvSecondary).disabled(restoring != nil)
            }
            .padding(20)
        }
    }

    private func restore(_ trip: BackendClient.TripSummary) {
        restoring = trip.tripId
        problem = nil
        Task {
            do {
                try await sync.restore(trip)
                onRestored()
            } catch {
                problem = (error as? BackendError)?.description ?? error.localizedDescription
                restoring = nil
            }
        }
    }

    static func updated(_ iso: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        return date.map { $0.formatted(.relative(presentation: .named)) } ?? "earlier"
    }
}
