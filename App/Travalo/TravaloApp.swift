import SwiftUI
import UserNotifications

@main
struct TravaloApp: App {
    @State private var store = TripStore()
    @State private var settings = ServerSettings()
    @State private var reminders = ReminderCoordinator()
    @State private var account = Account()
    @State private var sync = SyncEngine()
    @State private var location = LocationService()
    @State private var travelTimes = TravelTimes()
    @State private var placeResolver = PlaceResolver()
    @State private var journeys: JourneyCoordinator
    @State private var walkingRoutes: WalkingRoutes
    @State private var navigation = AppNavigation()
    @State private var tracker = StepTracker()
    // The Translate tab's state and voice, made once (not with each tab bar update).
    @State private var translate = TranslateModel()
    @State private var speaker = Speaker()
    @Environment(\.scenePhase) private var scenePhase
    private static let notificationDelegate = NotificationDelegate()

    init() {
        // The route check reads Apple's walking routes, so the coordinator shares them.
        let routes = WalkingRoutes()
        let coordinator = JourneyCoordinator()
        coordinator.routes = routes
        _walkingRoutes = State(initialValue: routes)
        _journeys = State(initialValue: coordinator)
        UNUserNotificationCenter.current().delegate = Self.notificationDelegate
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // Widget snapshot, Live Activity and links back in from them.
                .modifier(TripSurfaces())
                .environment(store)
                .environment(settings)
                .environment(reminders)
                .environment(account)
                .environment(sync)
                .environment(location)
                .environment(travelTimes)
                .environment(placeResolver)
                .environment(journeys)
                .environment(walkingRoutes)
                .environment(navigation)
                .environment(tracker)
                .environment(translate)
                .environment(speaker)
                .preferredColorScheme(.dark)
                .tint(Color.tvAccentText)
        }
        // Keep the Translate text if the app is closed from the background.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { translate.saveNow() }
        }
    }
}
