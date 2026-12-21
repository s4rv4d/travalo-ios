import ARKit
import CoreLocation
import SwiftUI
import TripCore

// Shared by the toilets, bins and konbini layer (AmenityLayer.swift) and the home map: wording for
// distances and dates, and the walk to a place drawn on the map.

enum MapText {
    static let attribution = "© OpenStreetMap contributors"
    static let caution = "Mapped by volunteers; signs on site take priority."
    static let copyrightURL = URL(string: "https://www.openstreetmap.org/copyright")!

    static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(max(10, Int((meters / 10).rounded()) * 10)) m" : String(format: "%.1f km", meters / 1000)
    }

    /// "2 Mar 2026" from `2026-03-02` (or the tag as written when it is not a full date).
    static func checkedText(_ raw: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: raw) else { return raw }
        let out = DateFormatter()
        out.timeZone = TimeZone(identifier: "UTC")
        out.dateFormat = "d MMM yyyy"
        return out.string(from: date)
    }

    static var arAvailable: Bool { ARWorldTrackingConfiguration.isSupported }
}

// MARK: - Walking to a place

/// A walk to a toilet, bin or konbini, shown on the home map like a walk step: an ad-hoc walking
/// leg (the same wrapping as the AR test walk), its Apple Maps route from where the person is.
struct MapWalk: Equatable {
    static let legId = "map-walk"
    /// The place's id (its marker is highlighted) and the name the banner shows.
    var targetId: String
    var title: String
    var start: ARTestWalk.End
    var destination: ARTestWalk.End

    init(amenity target: AmenityTarget, from here: CLLocationCoordinate2D) {
        targetId = target.id
        title = target.title
        start = ARTestWalk.End(name: "My location", detail: nil, latitude: here.latitude, longitude: here.longitude,
                               isMyLocation: true)
        destination = ARTestWalk.End(name: target.title, detail: nil, latitude: target.lat, longitude: target.lon)
    }

    var leg: JourneyLeg { ARTestWalk.leg(from: start, to: destination, id: Self.legId) }

    var stepAndContext: (DayStep, DayContext) {
        ARTestWalk.stepAndContext(from: start, to: destination, legId: Self.legId)
    }
}

/// "Walk to Shibuya Station toilet · 4 min" with AR and close, at the top of the map.
struct MapWalkBanner: View {
    @Environment(WalkingRoutes.self) private var routes
    let walk: MapWalk
    let onAR: () -> Void
    let onClose: () -> Void

    var body: some View {
        let route = routes.shownRoute(for: walk.leg)
        HStack(spacing: 10) {
            Image(systemName: "figure.walk").font(.system(.title3).weight(.semibold)).foregroundStyle(Color.tvAccentText)
            VStack(alignment: .leading, spacing: 2) {
                Text("Walk to \(walk.title)").font(.system(.subheadline).weight(.semibold))
                    .foregroundStyle(Color.tvText).lineLimit(1)
                Group {
                    if let route {
                        Text("\(route.minutes) min · \(MapText.distance(route.meters)) · \(MapText.attribution)")
                    } else {
                        Text("Finding a walking route… · \(MapText.attribution)")
                    }
                }
                .font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if MapText.arAvailable {
                Button(action: onAR) { Image(systemName: "arkit").frame(width: 36, height: 36).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("AR walk")
            }
            Button(action: onClose) { Image(systemName: "xmark").frame(width: 36, height: 36).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Stop walking to this place")
        }
        .font(.system(.body).weight(.semibold))
        .foregroundStyle(Color.tvAccentText)
        .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 6)
        .background(Color.tvPage.opacity(0.94), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
    }
}
