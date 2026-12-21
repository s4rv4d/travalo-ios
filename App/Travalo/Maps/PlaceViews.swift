import CoreLocation
import MapKit
import SwiftUI
import TripCore

// MARK: - Map snippet

/// A small, non-interactive map with one pin.
struct MapSnippet: View {
    let coordinate: CLLocationCoordinate2D
    let title: String
    var isApproximate = false
    var height: CGFloat = 150

    var body: some View {
        let span = isApproximate ? 0.04 : 0.008
        Map(initialPosition: .region(MKCoordinateRegion(
            center: coordinate, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span))),
            interactionModes: []) {
            if isApproximate {
                MapCircle(center: coordinate, radius: 900)
                    .foregroundStyle(Color.tvAccent.opacity(0.18))
                    .stroke(Color.tvAccentText.opacity(0.6), lineWidth: 1)
            }
            Marker(title, systemImage: "mappin", coordinate: coordinate).tint(Color.tvAccent)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .id("\(coordinate.latitude),\(coordinate.longitude)")
        .accessibilityLabel("Map showing \(title)")
    }
}

struct ApproximatePill: View {
    var body: some View {
        Pill(text: "Approximate location", color: .tvWarning, icon: "scope")
    }
}

// MARK: - Place card for detail screens

/// Map, name, address and an "Open in Apple Maps" hand-off for an item's place.
struct PlaceCard: View {
    @Environment(PlaceResolver.self) private var resolver
    let place: Place
    let target: DirectionsTarget?
    var title: String?
    /// The day's city, for the pin check.
    var city: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where").tvOverline()
            if let target {
                MapSnippet(coordinate: target.coordinate, title: target.name, isApproximate: place.isApproximate)
            } else if resolver.isWorking {
                // Being looked up: a placeholder in the map's shape.
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.tvRaised)
                    .frame(height: 140)
                    .overlay { Image(systemName: "mappin.and.ellipse").font(.title2).foregroundStyle(Color.tvSecondary) }
                    .skeleton()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title ?? place.name).font(.tvHeadline)
                if let address = place.address { Text(address).tvSecondaryText().textSelection(.enabled) }
                if !place.isOwnerSet, let match = resolver.matches[place.id], match.name != (title ?? place.name) {
                    Text("On the map: " + PlaceLookup.withoutRepeats(
                        [match.name, match.formattedAddress].compactMap { $0 }.joined(separator: ", ")))
                        .tvSecondaryText()
                }
                if place.isApproximate { ApproximatePill().padding(.top, 2) }
            }
            // "Check this pin", "Move pin", "This pin is right".
            PinCheckRow(place: place, city: city)
            if let target {
                DirectionsButton(target: target, style: .secondary)
            } else if resolver.isWorking {
                Text("Finding this place on the map").font(.tvCaption).skeleton()
            } else {
                Label("Not found on the map yet.", systemImage: "mappin.slash")
                    .font(.tvCaption).foregroundStyle(Color.tvSecondary)
            }
        }
        .card()
    }
}

// MARK: - Travel estimate

/// Where a step's travel time is measured from: here (when it is the next step and location is
/// allowed), else where the item before it left you, else the airport you landed at.
@MainActor
func travelOrigin(
    for origin: StepOrigin?, in trip: EffectiveTrip, location: LocationService, resolver: PlaceResolver, useHere: Bool
) -> TravelOrigin? {
    if useHere, let here = location.freshLocation { return .here(here) }
    switch origin {
    case .place(let id)?:
        guard let place = trip.places[id], let lat = place.lat, let lon = place.lon else { return nil }
        return TravelOrigin(key: id, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), label: "from \(place.name)")
    case .airport(let airport)?:
        guard let match = resolver.airport(airport) else { return nil }
        let name = airport.iata.isEmpty ? airport.city.capitalized : airport.iata
        return TravelOrigin(key: PlaceResolver.airportKey(airport), coordinate: match.coordinate, label: "from \(name) airport")
    case nil:
        return nil
    }
}

/// "About 1 h 10 by train · from where you are", worked out and cached as needed.
struct TravelEstimateLine: View {
    @Environment(TravelTimes.self) private var travelTimes
    @Environment(PlaceResolver.self) private var resolver
    let origin: TravelOrigin?
    let place: Place
    /// The step's origin, to look the arrival airport up when it is not known yet.
    var stepOrigin: StepOrigin?
    var inJapan = true

    var body: some View {
        let estimate = origin.flatMap { travelTimes.estimate(from: $0, toPlaceId: place.id) }
        Group {
            if let estimate, let origin {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: estimate.symbol).foregroundStyle(Color.tvAccentText).accessibilityHidden(true)
                    Text(estimate.text).font(.tvHeadline).foregroundStyle(Color.tvText)
                    if estimate.isStale { Pill(text: "Estimate", color: .tvSecondary) }
                }
                Text(origin.label.prefix(1).uppercased() + origin.label.dropFirst()).tvSecondaryText()
            } else if !place.hasCoordinates {
                Label("Looking for it on the map…", systemImage: "mappin.and.ellipse").tvSecondaryText()
            } else if origin == nil {
                Label("Travel time shows once we know where you are.", systemImage: "location").tvSecondaryText()
            } else {
                Label("Working out the travel time…", systemImage: "clock").tvSecondaryText()
            }
        }
        .task(id: taskKey) {
            if case .airport(let airport)? = stepOrigin, resolver.airport(airport) == nil {
                await resolver.resolveAirport(airport, inJapan: inJapan)
            }
            if let origin { await travelTimes.refresh(from: origin, to: place) }
        }
    }

    private var taskKey: String {
        [origin?.key ?? "-", place.id, place.lat.map { String($0) } ?? "-"].joined(separator: "|")
    }
}

// MARK: - Search again

/// "Wrong place? Search again": a search field and Apple's results; picking one returns it.
struct PlaceSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let initialQuery: String
    let inJapan: Bool
    let onPick: (PlaceMatch) -> Void

    @State private var query = ""
    @State private var results: [PlaceMatch] = []
    @State private var searching = false

    @FocusState private var searchFocused: Bool

    var body: some View {
        FormSheet(title: "Find the place", confirmTitle: "Search", onConfirm: { Task { await run() } }) {
            SettingsCard(icon: "magnifyingglass", title: "Search") {
                FormField(label: "Address or place name",
                          hint: inJapan ? "Results are limited to Japan." : "Type an address or the name of the place.") {
                    HStack(spacing: 8) {
                        TextField("", text: $query, prompt: tvPrompt("Address or place name"))
                            .font(.tvBody)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($searchFocused)
                            .onSubmit { Task { await run() } }
                            .accessibilityLabel("Address or place name")
                        if searching { ProgressView().controlSize(.small) }
                    }
                    .tvField(focused: searchFocused)
                }
            }
            if !results.isEmpty {
                SettingsCard(icon: "mappin.and.ellipse", title: "Results", pill: ("\(results.count)", .tvSecondary, nil)) {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, match in
                            if index > 0 { SettingsDivider() }
                            resultRow(match)
                        }
                    }
                }
            } else if !searching && !query.isEmpty {
                FormNote(symbol: "mappin.slash", text: "Nothing found. Try the address as written on the booking, or a nearby station.")
                    .padding(.horizontal, 4)
            }
        }
        .onAppear {
            query = initialQuery
            Task { await run() }
        }
    }

    private func resultRow(_ match: PlaceMatch) -> some View {
        Button {
            onPick(PlaceMatch(
                name: match.name, formattedAddress: match.formattedAddress, latitude: match.latitude,
                longitude: match.longitude,
                // A result that is itself only an area (no block or house number).
                isApproximate: PlaceLookup.isVague(match.formattedAddress ?? match.name),
                query: query))
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill").foregroundStyle(Color.tvAccentText).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.name).font(.tvBody).foregroundStyle(Color.tvText)
                    if let address = match.formattedAddress { Text(address).tvSecondaryText() }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            }
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func run() async {
        searching = true
        results = await PlaceLookup.search(query, kind: nil, inJapan: inJapan, limit: 8)
        searching = false
    }
}
