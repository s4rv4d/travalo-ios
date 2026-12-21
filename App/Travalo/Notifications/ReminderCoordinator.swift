import Foundation
import Observation
import TripCore
import UserNotifications

/// Keeps the app's pending local notifications equal to TripCore's `notifications(for:now:)`.
/// Always uses the real clock for scheduling: the debug "pretend it is" clock is display-only.
@MainActor
@Observable
final class ReminderCoordinator {
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// Whether Time Sensitive notifications (leave-now reminders that break through Focus) are on.
    private(set) var timeSensitiveEnabled = false
    private(set) var scheduledCount = 0
    private(set) var next: [PlannedNotification] = []

    private let center = UNUserNotificationCenter.current()
    private var generation = 0

    var canSchedule: Bool {
        authorization == .authorized || authorization == .provisional || authorization == .ephemeral
    }

    var statusText: String {
        switch authorization {
        case .notDetermined: return "Not asked yet"
        case .denied: return "Off in iOS Settings"
        case .authorized, .provisional, .ephemeral: return "On"
        @unknown default: return "Unknown"
        }
    }

    func refreshStatus() async {
        let settings = await center.notificationSettings()
        authorization = settings.authorizationStatus
        timeSensitiveEnabled = settings.timeSensitiveSetting == .enabled
    }

    /// Shows the system permission prompt (only the first time), then reschedules.
    func requestPermission(trip: EffectiveTrip?) async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        await reschedule(trip: trip)
    }

    /// Replaces pending requests with the planned set (same ids are replaced in place).
    ///
    /// Called on launch, on return to the foreground and whenever the trip changes, which includes
    /// every journey being planned, re-planned (also the once-per-launch passes), edited, started
    /// or removed: a reminder's time is the step's leave-by (`ScheduledItem.leaveBy`, the planned
    /// journey's departure when there is one), so it moves with the journey. Ids are stable per
    /// item (`<itemId>.getReady`, `<itemId>.leaveNow`), so a moved reminder replaces the old one
    /// instead of adding a second; at most `NowOptions.notificationLimit` (40, under iOS's 64) are
    /// pending, and anything else pending is removed. Calls run one after another; one that a
    /// newer call overtook while it waited does nothing.
    func reschedule(trip: EffectiveTrip?) async {
        generation += 1
        let mine = generation
        let previous = running
        let task = Task { @MainActor in
            await previous?.value
            guard mine == generation else { return }
            await apply(trip: trip, generation: mine)
        }
        running = task
        await task.value
    }

    @ObservationIgnored private var running: Task<Void, Never>?

    private func apply(trip: EffectiveTrip?, generation mine: Int) async {
        await refreshStatus()
        // The optional "drop bags at Yamato" reminders (switched on per move in the luggage sheet).
        let planned = trip.map {
            (notifications(for: $0, now: Date())
                + LuggageMoves.reminders(for: $0, enabled: LuggageReminderSetting.enabled, now: Date()))
                .sorted { $0.fireAt < $1.fireAt }
        } ?? []
        next = Array(planned.prefix(3))
        guard canSchedule else {
            center.removeAllPendingNotificationRequests()
            scheduledCount = 0
            return
        }
        let wanted = Set(planned.map(\.id))
        let pending = await center.pendingNotificationRequests()
        guard mine == generation else { return }
        let stale = pending.map(\.identifier).filter { !wanted.contains($0) }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        for item in planned {
            guard mine == generation else { return }
            try? await center.add(Self.request(for: item))
        }
        scheduledCount = await center.pendingNotificationRequests().count
    }

    private static func request(for item: PlannedNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.body = item.body
        content.sound = .default
        content.interruptionLevel = item.kind == .checkInOpens ? .active : .timeSensitive
        var info: [String: String] = [:]
        if let id = item.itemId { info["itemId"] = id }
        if let id = item.bookingId { info["bookingId"] = id }
        content.userInfo = info
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireAt)
        parts.calendar = calendar
        parts.timeZone = calendar.timeZone
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        return UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
    }
}

/// Lets reminders show as banners while the app is open.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
