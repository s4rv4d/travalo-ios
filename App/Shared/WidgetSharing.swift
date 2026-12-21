import Foundation
import TripCore

// Compiled into both the app and the TravaloWidgets extension.

/// The widget snapshot in the App Group container: the app writes it, the widgets read it.
enum WidgetSnapshotFile {
    static let appGroup = "group.com.sarvad.travalo"
    static let widgetKinds = (next: "TravaloNext", tonight: "TravaloTonight", today: "TravaloToday")

    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("widget-snapshot.json")
    }

    static func read() -> WidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              snapshot.schema == WidgetSnapshot.schemaVersion else { return nil }
        return snapshot
    }

    static func write(_ snapshot: WidgetSnapshot) throws {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Readable by the widget while the phone is locked after the first unlock.
        try encoder.encode(snapshot).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Links from the widgets and the Live Activity into the app: `travalo://step?day=<id>&id=<id>`
/// opens the map on that step, `travalo://today` the map on today.
enum TravaloLink: Equatable {
    case step(dayId: String?, stepId: String)
    case today

    static let scheme = "travalo"

    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        switch self {
        case .today:
            parts.host = "today"
        case .step(let dayId, let stepId):
            parts.host = "step"
            parts.queryItems = [URLQueryItem(name: "id", value: stepId)] + (dayId.map { [URLQueryItem(name: "day", value: $0)] } ?? [])
        }
        return parts.url ?? URL(string: "travalo://today")!
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.host {
        case "today":
            self = .today
        case "step":
            let items = parts.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
            self = .step(dayId: items.first { $0.name == "day" }?.value, stepId: id)
        default:
            return nil
        }
    }
}
