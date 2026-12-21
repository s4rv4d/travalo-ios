import CoreLocation
import MapKit
import SwiftUI
import TripCore

// "Move pin" and "This pin is right": the owner puts a place's pin on the exact spot (dragging
// the map under it, or picking a search result) or confirms it. The pin goes into the overlay
// (`Edits.placePins`), so no later lookup replaces it and the route check stops asking about it;
// the journeys to and from the place are planned again when it moved.

extension TripStore {
    /// Saves the owner's pin for a place (moved or confirmed), or removes it (nil).
    @discardableResult
    func setOwnerPin(_ pin: PlacePin?, forPlace placeId: String) -> Bool {
        commit { edits, base in try edits.setPlacePin(pin, forPlace: placeId, base: base) }
    }
}

extension JourneyCoordinator {
    /// After the owner moved or confirmed a pin: a journey to or from the place is planned again
    /// when the pin moved (one with steps the owner changed is only checked again, so their
    /// changes stay), and checked again when the pin was only confirmed.
    func placePinChanged(_ placeId: String, moved: Bool, store: TripStore, resolver: PlaceResolver) async {
        for itemId in store.trip?.journeyItemIds(touching: placeId) ?? [] {
            if moved, store.trip?.journeys[itemId]?.hasOwnerLegs != true {
                await replan(itemId, store: store, resolver: resolver)
            } else {
                await recheck(itemId, store: store, resolver: resolver)
            }
        }
    }
}

/// The pin's state on a place card: "Check this pin" with what is wrong, "Pin set by you", and
/// the "Move pin" / "This pin is right" actions.
struct PinCheckRow: View {
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var coordinator
    @Environment(PlaceResolver.self) private var resolver
    let place: Place
    var city: String?

    @State private var editing = false

    private var problems: [RouteFinding] {
        RouteCheck.pinFindings(resolver.pinCheck(for: place, label: "place", city: city)).filter(\.isWarning)
    }

    var body: some View {
        if place.hasCoordinates {
            VStack(alignment: .leading, spacing: 8) {
                if let problem = problems.first {
                    Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.tvCaption).foregroundStyle(Color.tvAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button { editing = true } label: { Label("Move pin", systemImage: "mappin.and.ellipse") }
                        .buttonStyle(.tvSecondaryCompact)
                        .accessibilityHint("Put the pin on the exact spot by moving the map or searching")
                    if !problems.isEmpty || (!place.isOwnerSet && place.isApproximate) {
                        Button("This pin is right") { confirm() }.buttonStyle(.tvSecondaryCompact)
                    }
                    if place.isOwnerSet { Pill(text: "Pin set by you", color: .tvGreen, icon: "checkmark") }
                }
            }
            .sheet(isPresented: $editing) { PinEditorSheet(place: place) }
        }
    }

    private func confirm() {
        guard let lat = place.lat, let lon = place.lon,
              store.setOwnerPin(PlacePin(lat: lat, lon: lon), forPlace: place.id) else { return }
        Task { await coordinator.placePinChanged(place.id, moved: false, store: store, resolver: resolver) }
    }
}

/// Puts a place's pin on the exact spot: the map moves under a pin fixed in the middle, or a
/// search result moves it there.
struct PinEditorSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var coordinator
    @Environment(PlaceResolver.self) private var resolver
    @Environment(\.dismiss) private var dismiss
    let place: Place

    @State private var position: MapCameraPosition
    @State private var center: CLLocationCoordinate2D
    @State private var label: String?
    @State private var showSearch = false
    private let original: CLLocationCoordinate2D?

    init(place: Place) {
        self.place = place
        let start = place.lat.flatMap { lat in place.lon.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
        original = start
        let center = start ?? CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)
        _center = State(initialValue: center)
        _position = State(initialValue: .region(MKCoordinateRegion(
            center: center, latitudinalMeters: 700, longitudinalMeters: 700)))
    }

    /// The map was moved more than a few metres from where the pin was.
    private var moved: Bool {
        guard let original else { return true }
        return CLLocation(latitude: original.latitude, longitude: original.longitude)
            .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude)) > 10
    }

    private var keepsOwnerSteps: Bool {
        store.trip.map { trip in trip.journeyItemIds(touching: place.id).contains { trip.journeys[$0]?.hasOwnerLegs == true } }
            ?? false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Map(position: $position) {
                        if moved, let original {
                            Marker("Was here", systemImage: "mappin", coordinate: original).tint(Color.tvSecondary)
                        }
                    }
                    .mapStyle(.standard(pointsOfInterest: .including([.publicTransport, .university, .park])))
                    .onMapCameraChange(frequency: .continuous) { context in center = context.region.center }
                    // The pin stays in the middle; the map moves under it.
                    Image(systemName: "mappin")
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(Color.tvAccent)
                        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                        .offset(y: -18)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 12) {
                    FormContextHeader(symbol: "mappin.and.ellipse", title: label ?? place.name,
                                      subtitle: "Move the map to put the pin on the exact spot, or search for it.")
                        .padding(.horizontal, -4)
                    if keepsOwnerSteps {
                        Text("A journey whose steps you changed keeps them; re-plan it from its card if the pin moved far.")
                            .font(.tvCaption).foregroundStyle(Color.tvSecondary)
                    }
                    HStack(spacing: 10) {
                        Button { showSearch = true } label: {
                            Label("Search", systemImage: "magnifyingglass").lineLimit(1)
                        }
                        .buttonStyle(.tvSecondaryCompact)
                        .fixedSize()
                        .accessibilityLabel("Search for the place")
                        Button { save() } label: {
                            Text(moved ? "Save this pin" : "This pin is right").lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(.tvPrimary)
                    }
                    .accessibilityHint(moved ? "Saves the pin here and plans the journeys to it again" : "Keeps the pin where it is")
                    if store.edits.placePins[place.id] != nil {
                        Button("Let the app find it again") { clear() }
                            .font(.tvCaption).foregroundStyle(Color.tvAccentText)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .padding(16)
            }
            .background(Color.tvPage)
            .navigationTitle("Move pin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .sheet(isPresented: $showSearch) {
                PlaceSearchSheet(initialQuery: place.address ?? place.name, inJapan: PlaceLookup.isJapan(zone: place.zone)) { match in
                    label = match.name
                    center = match.coordinate
                    position = .region(MKCoordinateRegion(center: match.coordinate, latitudinalMeters: 500, longitudinalMeters: 500))
                }
            }
        }
        .presentationBackground(Color.tvPage)
    }

    private func save() {
        let didMove = moved
        let pin = PlacePin(lat: center.latitude, lon: center.longitude, label: label)
        guard store.setOwnerPin(pin, forPlace: place.id) else { return }
        dismiss()
        Task { await coordinator.placePinChanged(place.id, moved: didMove, store: store, resolver: resolver) }
    }

    /// Removes the owner's pin: the looked-up one shows again.
    private func clear() {
        guard store.setOwnerPin(nil, forPlace: place.id) else { return }
        dismiss()
        Task { await coordinator.placePinChanged(place.id, moved: true, store: store, resolver: resolver) }
    }
}
