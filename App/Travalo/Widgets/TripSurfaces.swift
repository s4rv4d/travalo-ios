import ActivityKit
import CoreLocation
import SwiftUI
import TripCore
import WidgetKit

/// Keeps what the app shows outside itself in step with the trip: the widget snapshot in the App
/// Group (whenever the trip, a day's schedule or the step under way changes), the Live Activity
/// for the journey leg under way, and links back in from both.
struct TripSurfaces: ViewModifier {
    @Environment(TripStore.self) private var store
    @Environment(StepTracker.self) private var tracker
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase
    @State private var widgets = WidgetSnapshotWriter()
    @State private var liveActivity = LegActivityController()

    func body(content: Content) -> some View {
        content
            .task { refresh() }
            .onChange(of: store.trip) { _, _ in refresh() }
            .onChange(of: store.clockOffset) { _, _ in refresh() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
            // Stops left on a ride follow the position while the leg is tracked.
            .onChange(of: tracker.location) { _, location in liveActivity.sync(store: store, location: location) }
            .onOpenURL { open($0) }
    }

    private func refresh() {
        widgets.write(store: store)
        liveActivity.sync(store: store, location: tracker.location)
    }

    /// A tap on a widget or the Live Activity: the map, on the step it showed.
    private func open(_ url: URL) {
        guard let link = TravaloLink(url: url) else { return }
        switch link {
        case .today:
            navigation.tab = .map
        case .step(let dayId, let stepId):
            let day = dayId ?? store.trip.flatMap { DayContext.dayId(containingStep: stepId, in: $0) }
            navigation.showOnMap(dayId: day, stepId: stepId)
        }
    }
}

// MARK: - Widget snapshot

/// Writes the widget snapshot when it changes and asks WidgetKit to read it again.
@MainActor
final class WidgetSnapshotWriter {
    private var last: WidgetSnapshot?
    private var wroteEmpty = false

    func write(store: TripStore) {
        guard let trip = store.trip,
              var snapshot = WidgetSnapshot.make(from: trip, generatedAt: Date(), clockOffset: store.clockOffset) else {
            // No trip (or it was deleted): the widgets say so.
            guard !wroteEmpty else { return }
            wroteEmpty = true
            last = nil
            WidgetSnapshotFile.remove()
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        wroteEmpty = false
        let stamp = snapshot.generatedAt
        snapshot.generatedAt = .distantPast
        guard snapshot != last else { return }
        last = snapshot
        snapshot.generatedAt = stamp
        do {
            try WidgetSnapshotFile.write(snapshot)
        } catch {
            #if DEBUG
            print("TravaloWidgets: snapshot not written: \(error)")
            #endif
            return
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}

// MARK: - Live Activity

/// Runs the Live Activity for the journey leg the person started: one activity, started with the
/// first leg, updated as legs change and as a ride goes along, ended when nothing is under way
/// (Stop, Done, or the journey's last leg finished). Updated on the phone only, no push.
@MainActor
final class LegActivityController {
    private var activity: Activity<LegActivityAttributes>?
    private var adopted = false
    private var lastContent: LiveLegContent?
    /// The leg under way and when the person started it (on the real clock).
    private var started: (legId: String, at: Date)?
    /// The person swiped the activity away while this leg was under way: not shown again for it.
    private var dismissedLegId: String?

    func sync(store: TripStore, location: CLLocation?) {
        adoptRunningActivity()
        if let state = activity?.activityState, state == .dismissed || state == .ended {
            if state == .dismissed { dismissedLegId = started?.legId }
            activity = nil
            lastContent = nil
        }
        guard let trip = store.trip, let active = trip.activeLeg else {
            endAll()
            return
        }
        if started?.legId != active.leg.id { started = (active.leg.id, Date()) }
        guard let startedAt = started?.at,
              let engineContent = LiveLegContent.make(
                trip: trip, now: store.now(), startedAt: store.now(at: startedAt), fix: StepTracker.fix(location))
        else {
            endAll()
            return
        }
        // The activity counts down on the real clock (the test clock only moves the trip's "now").
        let content = Self.onRealClock(engineContent, store: store)
        guard content != lastContent || activity == nil else { return }
        let staleDate = (content.arrives ?? content.journeyArrives ?? Date().addingTimeInterval(3600)).addingTimeInterval(15 * 60)
        let update = ActivityContent(state: content, staleDate: staleDate)
        if let activity {
            lastContent = content
            let id = activity.id
            Task.detached { await Self.update(id: id, to: update) }
            return
        }
        guard dismissedLegId != active.leg.id, ActivityAuthorizationInfo().areActivitiesEnabled else {
            #if DEBUG
            print("TravaloLiveActivity: not started (dismissed for this leg, or Live Activities are off)")
            #endif
            return
        }
        do {
            activity = try Activity.request(attributes: LegActivityAttributes(tripTitle: trip.title), content: update, pushType: nil)
            lastContent = content
            dismissedLegId = nil
            #if DEBUG
            print("TravaloLiveActivity: started for \(content.legId)")
            #endif
        } catch {
            #if DEBUG
            print("TravaloLiveActivity: not started: \(error)")
            #endif
        }
    }

    /// After a relaunch: keep following the activity already on screen, end any extra ones.
    private func adoptRunningActivity() {
        guard !adopted else { return }
        adopted = true
        let running = Activity<LegActivityAttributes>.activities
        activity = running.first
        let extras = running.dropFirst().map(\.id)
        if !extras.isEmpty { Task.detached { await Self.end(ids: Set(extras)) } }
    }

    private func endAll() {
        started = nil
        lastContent = nil
        dismissedLegId = nil
        activity = nil
        let ids = Activity<LegActivityAttributes>.activities.map(\.id)
        if !ids.isEmpty { Task.detached { await Self.end(ids: Set(ids)) } }
    }

    // Activities are not Sendable: they are looked up by id where they are used.
    private nonisolated static func update(id: String, to content: ActivityContent<LiveLegContent>) async {
        for activity in Activity<LegActivityAttributes>.activities where activity.id == id {
            await activity.update(content)
        }
    }

    private nonisolated static func end(ids: Set<String>) async {
        for activity in Activity<LegActivityAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func onRealClock(_ content: LiveLegContent, store: TripStore) -> LiveLegContent {
        var content = content
        content.departs = content.departs.map(store.realDate(forEngine:))
        content.arrives = content.arrives.map(store.realDate(forEngine:))
        content.journeyArrives = content.journeyArrives.map(store.realDate(forEngine:))
        return content
    }
}
