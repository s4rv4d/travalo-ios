import SwiftUI
import TripCore

struct RootView: View {
    @Environment(TripStore.self) private var store
    @Environment(ServerSettings.self) private var settings
    @Environment(ReminderCoordinator.self) private var reminders
    @Environment(Account.self) private var account
    @Environment(SyncEngine.self) private var sync
    @Environment(PlaceResolver.self) private var placeResolver
    @Environment(JourneyCoordinator.self) private var journeys
    @Environment(\.scenePhase) private var scenePhase
    /// "Not now" on the sign-in offer, for this launch.
    @State private var declinedSignIn = false

    /// The booked rides' stations and whether each is on the map yet.
    private var rideStationKey: String {
        guard let trip = store.trip else { return "" }
        return trip.rideStationPlaceIds.sorted()
            .map { $0 + (trip.places[$0]?.hasCoordinates == true ? "+" : "-") }.joined(separator: ",")
    }

    /// Changes whenever a place the trip leads to still needs coordinates.
    private var lookupKey: String {
        guard let trip = store.trip else { return "" }
        return PlaceResolver.needs(in: trip).map(\.placeId).joined(separator: ",")
    }

    /// What fills the whole screen. Onboarding and the first sign-in are pages of their own (the
    /// map home is not even created behind them); the root switches to the app when they finish.
    enum AppPhase: Equatable {
        case loading
        /// No trip yet, or the trip just built while onboarding shows its last step.
        case onboarding
        /// A trip from before accounts existed and nobody signed in: offer to keep it in the account.
        case keepTripSafe
        case main
        case failed(String)
    }

    private var appPhase: AppPhase {
        switch store.phase {
        case .loading: return .loading
        case .noTrip: return .onboarding
        case .failed(let message): return .failed(message)
        case .ready:
            if store.onboardingInProgress { return .onboarding }
            if !store.isDemo, !account.isSignedIn, !account.needsSignInAgain, !account.signedOutByChoice,
               settings.isConfigured, !declinedSignIn {
                return .keepTripSafe
            }
            return .main
        }
    }

    /// Only "Sign in again" (the person is already inside the app) is a sheet.
    private var asksToSignInAgain: Bool {
        appPhase == .main && account.needsSignInAgain && !declinedSignIn
    }

    var body: some View {
        @Bindable var store = store
        ZStack {
            switch appPhase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).pageBackground()
            case .onboarding:
                OnboardingView()
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 1.12))))
            case .keepTripSafe:
                SignInPage(again: false, onSkip: { declinedSignIn = true })
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 1.12))))
            case .main:
                MainTabs()
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)), removal: .opacity))
            case .failed(let message):
                LoadFailureView(message: message)
            }
        }
        .animation(.easeInOut(duration: 0.75), value: appPhase)
        #if DEBUG
        // Test hook: `-TravaloDemo YES` loads the demo trip when there is none (see DebugScreenshots).
        .task {
            guard DebugScreenshot.loadsDemo else { return }
            while case .loading = store.phase { try? await Task.sleep(for: .milliseconds(100)) }
            if case .noTrip = store.phase {
                store.onboardingInProgress = false
                store.loadDemo()
            }
        }
        #endif
        .task { await reminders.reschedule(trip: store.trip) }
        // Sync on launch (and pull a newer copy from the account).
        .task {
            sync.bind(store: store, account: account, settings: settings)
            await sync.syncNow()
        }
        // Coordinates for stays and meeting places that have none yet (Apple's place search).
        .task(id: lookupKey) {
            guard !lookupKey.isEmpty else { return }
            await placeResolver.resolveMissing(store: store)
        }
        // Booked trains whose stations are on the map: plan the journeys to and from them (the
        // day views plan only when their steps change, not when a station is found).
        .task(id: rideStationKey) {
            guard !rideStationKey.isEmpty else { return }
            await journeys.planAroundRides(store: store, resolver: placeResolver)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await reminders.reschedule(trip: store.trip) }
                Task { await sync.syncNow() }
            }
        }
        .onChange(of: store.trip) { _, trip in
            Task { await reminders.reschedule(trip: trip) }
            sync.tripChanged()
        }
        .onChange(of: account.needsSignInAgain) { _, again in
            if again { declinedSignIn = false }
        }
        .onChange(of: account.isSignedIn) { _, signedIn in
            if signedIn { Task { await sync.syncNow() } } else { sync.stop() }
        }
        // The server asked to sign in again: a sheet over the app. Local data stays either way.
        .sheet(isPresented: Binding(get: { asksToSignInAgain }, set: { if !$0 { declinedSignIn = true } })) {
            SignInPage(again: true, onSkip: { declinedSignIn = true })
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { store.lastError != nil },
            set: { if !$0 { store.lastError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.lastError ?? "")
        }
    }
}

struct MainTabs: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var journeys
    @Environment(PlaceResolver.self) private var resolver
    @Environment(StepTracker.self) private var tracker
    @Environment(LocationService.self) private var location
    @Environment(\.scenePhase) private var scenePhase
    /// "Go home": the pill over the tab bar and its sheet.
    @State private var home = GoHomeModel()
    #if DEBUG
    /// Debug-only test hook: `-TravaloImportFiles <comma-separated absolute paths>` opens the import
    /// sheet with those files once the app has a trip.
    @State private var hookFiles = MainTabs.launchHookFiles()
    @State private var debugSheet: DebugScreenshot?
    private static var hookConsumed = false
    private static var replanned = false

    private static func launchHookFiles() -> [URL] {
        guard !hookConsumed, let raw = UserDefaults.standard.string(forKey: "TravaloImportFiles") else { return [] }
        hookConsumed = true
        return raw.split(separator: ",").map { URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespaces)) }
    }
    #endif

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            // The map is home: the day's journey on the map, its steps in a sheet over it.
            Tab("Map", systemImage: "map.fill", value: AppNavigation.TabId.map) { MapHomeView().modifier(HomePillBacking()) }
            Tab("Days", systemImage: "calendar", value: AppNavigation.TabId.days) { DaysView().modifier(HomePillBacking()) }
            Tab("Docs", systemImage: "doc.text.fill", value: AppNavigation.TabId.docs) { DocsView().modifier(HomePillBacking()) }
                .badge(store.checkCount)   // bookings with values still to check
            Tab("Translate", systemImage: "character.bubble", value: AppNavigation.TabId.translate) { TranslateView().modifier(HomePillBacking()) }
            Tab("Convert", systemImage: "yensign.circle", value: AppNavigation.TabId.currency) { CurrencyView().modifier(HomePillBacking()) }
        }
        // "Go home" floats over the tab bar on every tab while there is a stay to go back to.
        .modifier(HomeAccessory(isEnabled: showsHomePill) { HomePill { home.isSheetOpen = true } })
        .sheet(isPresented: $home.isSheetOpen) { GoHomeSheet() }
        // The route home is read again every 15 s while the app is in front, and when the
        // position, the trip or the sheet changes (the policy decides whether to ask a planner).
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            updateHome(becameActive: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { updateHome() }
            }
        }
        // Positions as the phone moves, only in front and only while home matters.
        .task(id: scenePhase == .active && home.wantsLocation) {
            guard scenePhase == .active, home.wantsLocation else { return }
            location.startWatching()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            location.stopWatching()
        }
        .onChange(of: location.location) { _, _ in updateHome() }
        .onChange(of: home.isSheetOpen) { _, _ in updateHome() }
        // Follow the active step with location (and stop when nothing is active).
        .task { tracker.sync(store: store) }
        // Once per launch: pins found with older lookup rules are looked up again, and a wrong
        // one (a meeting point 2 km from the station it names) is corrected and re-planned.
        .task {
            await resolver.recheckStored(store: store, coordinator: journeys)
            // Then, once per launch: journeys to a fixed time planned the old way (leaving at its
            // start) are planned again to arrive by it; owner-edited or started ones are left alone.
            await journeys.replanOldArrivals(store: store, resolver: resolver)
        }
        .onChange(of: store.trip) { _, _ in
            tracker.sync(store: store)
            updateHome()
        }
        #if DEBUG
        // Test hook: `-TravaloReplanFromCache YES` reads every router journey again (from the
        // Transitous cache when launched with `-TravaloTransitousCacheOnly YES`), so stored legs
        // pick up fields added since they were planned.
        .task {
            guard UserDefaults.standard.bool(forKey: "TravaloReplanFromCache"), !MainTabs.replanned else { return }
            MainTabs.replanned = true
            for (itemId, journey) in store.trip?.journeys ?? [:] where !journey.hasOwnerLegs {
                await journeys.replanWithTransit(itemId, store: store, resolver: resolver)
            }
        }
        #endif
        #if DEBUG
        .sheet(isPresented: Binding(get: { !hookFiles.isEmpty }, set: { if !$0 { hookFiles = [] } })) {
            ImportFlowView(debugFiles: hookFiles)
        }
        // Test hook: `-TravaloScreenshot <sheet>` opens one input sheet with demo data.
        .task {
            guard let shot = DebugScreenshot.current, !shot.isStepDetail, !shot.isFood, !shot.isAmenity, !shot.isHome else { return }
            if shot.isBookingDetail { navigation.tab = .docs; return }
            if shot.isCurrency { navigation.tab = .currency; return }
            if shot.isTranslate { navigation.tab = .translate; return }
            while store.trip == nil { try? await Task.sleep(for: .milliseconds(200)) }
            if shot == .legEdit || shot == .stationChooser {
                await DebugScreenshot.planAllJourneys(store: store, journeys: journeys, resolver: resolver)
            }
            try? await Task.sleep(for: .milliseconds(800))
            debugSheet = shot
        }
        .sheet(item: $debugSheet) { DebugScreenshotSheet(shot: $0) }
        // Test hook: `-TravaloScreenshot homePill | homeRoute | homeRouteUpdating` shows "Go home" on
        // a demo evening in Tokyo, from a fixed position with a canned route (no network).
        .task {
            guard let shot = DebugScreenshot.current, shot.isHome else { return }
            while store.trip == nil { try? await Task.sleep(for: .milliseconds(200)) }
            store.setScreenshotClock(DebugScreenshot.homeNow)
            navigation.tab = .map
            try? await Task.sleep(for: .milliseconds(1500))
            home.loadScreenshot(trip: store.trip, now: DebugScreenshot.homeNow, here: DebugScreenshot.homeHere,
                                route: DebugScreenshot.homeRoute(), updating: shot == .homeRouteUpdating)
            guard shot == .homeRoute || shot == .homeRouteUpdating else { return }
            try? await Task.sleep(for: .milliseconds(800))
            home.isSheetOpen = true
        }
        #endif
        .environment(home)
    }

    /// The pill shows while there is a stay to go back to (and you are not already there).
    private var showsHomePill: Bool { home.target != nil }

    private func updateHome(becameActive: Bool = false) {
        home.update(trip: store.trip, now: home.now(store), here: home.position(location), becameActive: becameActive)
    }
}

struct LoadFailureView: View {
    @Environment(TripStore.self) private var store
    let message: String
    @State private var confirmReset = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundStyle(Color.tvWarning)
                .accessibilityHidden(true)
            Text("Your trip could not be opened").font(.tvTitle).multilineTextAlignment(.center)
            Text(message).tvSecondaryText().multilineTextAlignment(.center)
            Spacer()
            Button("Try again") { store.load() }.buttonStyle(.tvSecondary)
            Button("Reset") { confirmReset = true }.buttonStyle(.tvPrimary)
        }
        .padding(24)
        .foregroundStyle(Color.tvText)
        .pageBackground()
        .confirmationDialog("Reset the app?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Delete trip and start over", role: .destructive) { store.resetAll() }
        } message: {
            Text("This removes the trip and all your edits from this phone.")
        }
    }
}

/// Toolbar gear that opens the settings sheet. Shared by the tabs with a navigation bar.
struct SettingsButton: ToolbarContent {
    @Binding var isPresented: Bool

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { isPresented = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
        }
    }
}

extension View {
    /// Registers the item and booking destinations used across tabs.
    func tripDestinations() -> some View {
        navigationDestination(for: ItemRoute.self) { ItemDetailView(itemId: $0.id) }
            .navigationDestination(for: BookingRoute.self) { BookingDetailView(bookingId: $0.id) }
    }
}
