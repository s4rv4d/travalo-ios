import CoreLocation
import MapKit
import SwiftUI
import TripCore
import UIKit

/// Opens directions to a place in Apple Maps (public transport, from where you are), or in
/// Google Maps when it is installed and chosen.
@MainActor
enum Directions {
    static let googleScheme = "comgooglemaps://"

    static var googleMapsInstalled: Bool {
        guard let url = URL(string: googleScheme) else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    static func openAppleMaps(to coordinate: CLLocationCoordinate2D, name: String) {
        let destination = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), address: nil)
        destination.name = name
        destination.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeTransit])
    }

    enum Mode { case walking, transit

        var apple: String { self == .walking ? MKLaunchOptionsDirectionsModeWalking : MKLaunchOptionsDirectionsModeTransit }
        var google: String { self == .walking ? "walking" : "transit" }
    }

    /// Apple Maps from one point (or from where you are) to another, walking or by public transport.
    static func openAppleMaps(from: CLLocationCoordinate2D?, fromName: String?, to: CLLocationCoordinate2D, toName: String, mode: Mode) {
        let destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        destination.name = toName
        var items = [destination]
        if let from {
            let source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
            source.name = fromName
            items.insert(source, at: 0)
        }
        MKMapItem.openMaps(with: items, launchOptions: [MKLaunchOptionsDirectionsModeKey: mode.apple])
    }

    /// Google Maps (the app when installed, else the web) with Google's documented directions URL.
    static func openGoogleMaps(from: CLLocationCoordinate2D?, to: CLLocationCoordinate2D, mode: Mode) {
        var components = URLComponents(string: "https://www.google.com/maps/dir/")!
        var query = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "destination", value: String(format: "%.6f,%.6f", to.latitude, to.longitude)),
            URLQueryItem(name: "travelmode", value: mode.google),
        ]
        if let from {
            query.append(URLQueryItem(name: "origin", value: String(format: "%.6f,%.6f", from.latitude, from.longitude)))
        }
        components.queryItems = query
        if let url = components.url { UIApplication.shared.open(url) }
    }

    /// Google's documented URL scheme: `comgooglemaps://?daddr=lat,lon&directionsmode=transit`.
    static func openGoogleMaps(to coordinate: CLLocationCoordinate2D) {
        var components = URLComponents()
        components.scheme = "comgooglemaps"
        components.host = ""
        components.queryItems = [
            URLQueryItem(name: "daddr", value: String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude)),
            URLQueryItem(name: "directionsmode", value: "transit"),
        ]
        if let url = components.url { UIApplication.shared.open(url) }
    }
}

/// Where to send someone for an item: the place and the name to show in Maps.
struct DirectionsTarget: Equatable {
    var placeId: String
    var name: String
    var coordinate: CLLocationCoordinate2D
    var isApproximate: Bool

    static func == (a: DirectionsTarget, b: DirectionsTarget) -> Bool {
        a.placeId == b.placeId && a.name == b.name && a.isApproximate == b.isApproximate
            && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }

    init(placeId: String, name: String, coordinate: CLLocationCoordinate2D, isApproximate: Bool) {
        self.placeId = placeId
        self.name = name
        self.coordinate = coordinate
        self.isApproximate = isApproximate
    }

    /// The place-bearing items: stay steps (the stay's place) and anything with a located place,
    /// including an activity's meeting place and a booked ride's boarding station.
    init?(item: PlanItem, in trip: EffectiveTrip) {
        guard let place = Self.place(for: item, in: trip), let lat = place.lat, let lon = place.lon else { return nil }
        var name = place.name
        if case .stay(let stay)? = trip.booking(for: item)?.details { name = stay.name }
        self.init(placeId: place.id, name: name, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                  isApproximate: place.isApproximate)
    }

    static func place(for item: PlanItem, in trip: EffectiveTrip) -> Place? {
        trip.destinationPlace(of: item)
    }
}

/// Hand-off to Apple Maps with public transport (secondary: in-app journeys are the main way). When Google Maps is installed, a long press
/// (or the menu) offers it too. The first tap asks for location permission, then opens Maps.
struct DirectionsButton: View {
    enum Style { case primary, compact, secondary }

    @Environment(LocationService.self) private var location
    let target: DirectionsTarget
    var style: Style = .primary

    var body: some View {
        Group {
            if Directions.googleMapsInstalled {
                Menu {
                    Button("Apple Maps", systemImage: "map") { openApple() }
                    Button("Google Maps", systemImage: "globe") { Directions.openGoogleMaps(to: target.coordinate) }
                } label: {
                    label
                } primaryAction: {
                    openApple()
                }
                .menuStyle(.button)
            } else {
                Button(action: openApple) { label }
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Directions to \(target.name)")
    }

    @ViewBuilder private var label: some View {
        let text = Label(style == .secondary ? "Open in Apple Maps" : "Directions",
                         systemImage: style == .secondary ? "map" : "arrow.triangle.turn.up.right.diamond.fill")
        switch style {
        case .secondary:
            text.font(.tvHeadline)
                .foregroundStyle(Color.tvAccentText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(Color.tvRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        case .primary:
            text.font(.tvHeadline)
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .background(Color.tvAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .compact:
            text.font(.system(.footnote).weight(.semibold))
                .foregroundStyle(Color.tvAccentText)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(Color.tvAccentSurface, in: Capsule())
        }
    }

    private func openApple() {
        Task {
            await location.requestPermissionIfNeeded()
            Directions.openAppleMaps(to: target.coordinate, name: target.name)
        }
    }
}
