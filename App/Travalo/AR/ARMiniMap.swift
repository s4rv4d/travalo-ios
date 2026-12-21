import MapKit
import SwiftUI
import TripCore

/// A small map in the corner of the AR view: the route, the destination and where you are.
struct ARMiniMap: View {
    let route: [JourneyCoordinate]
    let destination: JourneyCoordinate?
    let position: JourneyCoordinate?

    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        Map(position: $camera, interactionModes: []) {
            if route.count >= 2 {
                MapPolyline(coordinates: route.map(\.cl)).stroke(Color.tvAccent, lineWidth: 4)
            }
            if let destination {
                Annotation("Destination", coordinate: destination.cl) {
                    Image(systemName: "mappin.circle.fill").font(.title3).foregroundStyle(Color.tvGreen)
                        .background(Circle().fill(Color.tvPage))
                }
                .annotationTitles(.hidden)
            }
            if let position {
                Annotation("You", coordinate: position.cl) {
                    Circle().fill(Color.tvAccentText).frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .environment(\.colorScheme, .dark)
        .onAppear { follow(position) }
        .onChange(of: position) { _, value in follow(value) }
        .accessibilityLabel("Map of the walk")
    }

    private func follow(_ position: JourneyCoordinate?) {
        guard let center = position ?? route.first else { return }
        camera = .region(MKCoordinateRegion(center: center.cl, latitudinalMeters: 280, longitudinalMeters: 280))
    }
}
