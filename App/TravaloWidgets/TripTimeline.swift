import Foundation
import TripCore
import WidgetKit

/// One moment of the trip as the widgets show it.
struct TripEntry: TimelineEntry {
    /// When WidgetKit shows the entry (the real clock).
    var date: Date
    /// Nil when the app has no trip (or has not written a snapshot yet).
    var snapshot: WidgetSnapshot?
    /// The moment on the app's clock (the real one in release builds).
    var now: Date

    var moment: WidgetMoment? { snapshot?.moment(at: now) }
}

/// Reads the app's snapshot from the App Group and lays out entries at each moment something
/// shown changes (every minute for the next three hours, then each step boundary), so "next" and
/// "leave in N min" stay right without the app running.
struct TripProvider: TimelineProvider {
    func placeholder(in context: Context) -> TripEntry {
        WidgetSamples.entry
    }

    func getSnapshot(in context: Context, completion: @escaping (TripEntry) -> Void) {
        if context.isPreview, WidgetSnapshotFile.read() == nil {
            completion(WidgetSamples.entry)
            return
        }
        completion(Self.entries(from: Date(), limit: 1).first ?? WidgetSamples.entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TripEntry>) -> Void) {
        let entries = Self.entries(from: Date(), limit: 300)
        // The app reloads the timelines whenever the trip changes; past the last entry, read again.
        completion(Timeline(entries: entries, policy: entries.count > 1 ? .atEnd : .never))
    }

    static func entries(from real: Date, limit: Int) -> [TripEntry] {
        guard let snapshot = WidgetSnapshotFile.read() else {
            return [TripEntry(date: real, snapshot: nil, now: real)]
        }
        let offset = snapshot.clockOffset
        return snapshot.timelineDates(from: real.addingTimeInterval(offset), limit: limit).map { engine in
            TripEntry(date: engine.addingTimeInterval(-offset), snapshot: snapshot, now: engine)
        }
    }
}
