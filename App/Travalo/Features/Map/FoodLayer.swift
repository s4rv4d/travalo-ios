import CoreLocation
import MapKit
import SwiftUI
import TripCore

// The Food layer on the home map: compact pins, the filter chips with a "Search this area" pill,
// and a place's details. Places come from Apple MapKit's on-device search; the only Tabelog
// integration is a button that opens Tabelog's own search page for the name.

// MARK: - Pin

struct FoodMarker: View {
    var highlighted = false

    var body: some View {
        Image(systemName: "fork.knife")
            .font(.system(size: highlighted ? 14 : 11, weight: .bold))
            .foregroundStyle(Color.tvPage)
            .frame(width: highlighted ? 30 : 22, height: highlighted ? 30 : 22)
            .background(Color.tvAmber, in: Circle())
            .overlay { Circle().strokeBorder(highlighted ? Color.white : Color.tvPage.opacity(0.85), lineWidth: highlighted ? 2 : 1.5) }
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
    }
}

/// Several places close together on screen: an amber badge with the count.
struct FoodClusterBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
            .foregroundStyle(Color.tvPage)
            .frame(minWidth: 28, minHeight: 28)
            .padding(.horizontal, count > 9 ? 3 : 0)
            .background(Color.tvAmber, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.tvPage.opacity(0.85), lineWidth: 1.5) }
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
    }
}

// MARK: - Chips and status

/// The chips, and under them "Search this area" (or what is going on) while Food is on.
struct FoodLayerBar: View {
    let food: FoodStore
    let offerSearch: Bool
    let onSearchHere: () -> Void
    let onList: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(action: onList) {
                    Label("List", systemImage: "list.bullet")
                        .font(.system(.footnote).weight(.semibold))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).frame(height: 32)
                        .foregroundStyle(Color.tvText)
                        .background(Color.tvPage.opacity(0.92), in: Capsule())
                        .overlay { Capsule().strokeBorder(Color.tvBorder, lineWidth: 1) }
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                }
                .buttonStyle(.plain)
                .disabled(food.places.isEmpty)
                .opacity(food.places.isEmpty ? 0.5 : 1)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FoodFilter.allCases) { filter in chip(filter) }
                    }
                    .padding(.vertical, 4)
                }
                // The last chip scrolls fully into view, and the edge fades instead of cutting a chip.
                .contentMargins(.trailing, 28, for: .scrollContent)
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 24)
                    }
                }
            }
            status
        }
    }

    private func chip(_ filter: FoodFilter) -> some View {
        let selected = food.filter == filter
        return Button { food.filter = filter } label: {
            Text(filter.title)
                .font(.system(.footnote).weight(.semibold))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 12).frame(height: 32)
                .foregroundStyle(selected ? Color.tvPage : Color.tvText)
                .background(selected ? Color.tvAmber : Color.tvPage.opacity(0.92), in: Capsule())
                .overlay { Capsule().strokeBorder(selected ? Color.tvAmber : Color.tvBorder, lineWidth: 1) }
                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var status: some View {
        if food.isSearching {
            note { HStack(spacing: 6) { ProgressView().controlSize(.small).tint(Color.tvSecondary); Text("Looking for food…") } }
        } else if offerSearch {
            Button(action: onSearchHere) {
                Label("Search this area", systemImage: "magnifyingglass")
                    .font(.system(.footnote).weight(.semibold))
                    .padding(.horizontal, 12).frame(height: 32)
                    .foregroundStyle(.white)
                    .background(Color.tvAccent, in: Capsule())
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
            }
            .buttonStyle(.plain)
            .transition(.scale.combined(with: .opacity))
        } else if let message = food.message {
            note { Text(message) }
        }
    }

    private func note<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.system(.caption).weight(.medium)).foregroundStyle(Color.tvSecondary)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Color.tvPage.opacity(0.92), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.tvBorder, lineWidth: 1) }
    }
}

// MARK: - A place's details

struct FoodPlaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let place: FoodPlace
    /// Where distances are measured from: you, else the middle of the map.
    let origin: CLLocationCoordinate2D?
    let originIsYou: Bool

    @State private var walk: Walk?

    private struct Walk { var minutes: Int; var meters: Double; var exact: Bool }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    walkRow
                    actions
                    if hasFacts { facts }
                }
                .padding(16)
            }
            .pageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.tvPage)
        .task(id: place.id) { await loadWalk() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            FoodMarker(highlighted: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name).font(.tvTitle).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
                if let category = place.category {
                    Text(category).font(.tvBody).foregroundStyle(Color.tvSecondary)
                }
            }
        }
    }

    @ViewBuilder private var walkRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "figure.walk").foregroundStyle(Color.tvAccentText)
            if let walk {
                Text("\(walk.exact ? "" : "About ")\(walk.minutes) min walk · \(FoodRules.distanceText(walk.meters))")
                    .foregroundStyle(Color.tvAccentText)
                Text(originIsYou ? "from you" : "from the map centre").foregroundStyle(Color.tvSecondary)
            } else if origin == nil {
                Text("Turn on location to see how far it is.").foregroundStyle(Color.tvSecondary)
            } else {
                Text("Working out the walk…").foregroundStyle(Color.tvSecondary)
            }
        }
        .font(.tvBody)
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button { place.item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking]) } label: {
                Label("Directions", systemImage: "figure.walk")
            }
            .buttonStyle(.tvPrimary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { tabelogButton(single: true); appleMapsButton(single: true) }
                VStack(spacing: 10) { tabelogButton(single: false); appleMapsButton(single: false) }
            }
        }
    }

    private func tabelogButton(single: Bool) -> some View {
        Button {
            if let url = FoodRules.tabelogURL(name: place.name) { openURL(url) }
        } label: {
            Label("Open in Tabelog", systemImage: "arrow.up.right.square").lineLimit(single ? 1 : 2)
        }
        .buttonStyle(.tvSecondary)
    }

    private func appleMapsButton(single: Bool) -> some View {
        Button { place.item.openInMaps() } label: {
            Label("Apple Maps", systemImage: "map").lineLimit(single ? 1 : 2)
        }
        .buttonStyle(.tvSecondary)
        .accessibilityLabel("Open in Apple Maps")
    }

    private var hasFacts: Bool { place.address != nil || place.phone != nil || place.website != nil }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let address = place.address {
                fact("Address") { Text(address).foregroundStyle(Color.tvText) }
            }
            if let phone = place.phone {
                if place.address != nil { Divider().overlay(Color.tvHairline) }
                fact("Phone") {
                    if let url = URL(string: "tel:" + phone.filter { "+0123456789".contains($0) }) {
                        Link(phone, destination: url).foregroundStyle(Color.tvAccentText)
                    } else {
                        Text(phone).foregroundStyle(Color.tvText)
                    }
                }
            }
            if let site = place.website {
                if place.address != nil || place.phone != nil { Divider().overlay(Color.tvHairline) }
                fact("Website") {
                    Link(site.host(percentEncoded: false)?.replacingOccurrences(of: "www.", with: "") ?? site.absoluteString,
                         destination: site)
                        .foregroundStyle(Color.tvAccentText).lineLimit(1)
                }
            }
        }
        .card()
    }

    private func fact<Value: View>(_ label: String, @ViewBuilder _ value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.tvSecondary)
            Spacer(minLength: 12)
            value().multilineTextAlignment(.trailing)
        }
        .font(.tvBody)
    }

    /// Apple's walking time when online, else the straight line at 80 m a minute (marked "about").
    private func loadWalk() async {
        guard let origin else { return }
        let from = JourneyCoordinate(lat: origin.latitude, lon: origin.longitude)
        let meters = from.distance(to: JourneyCoordinate(lat: place.coordinate.latitude, lon: place.coordinate.longitude))
        walk = Walk(minutes: FoodRules.fallbackWalkMinutes(meters: meters), meters: meters, exact: false)
        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: origin.latitude, longitude: origin.longitude), address: nil)
        request.destination = place.item
        request.transportType = .walking
        if let eta = try? await MKDirections(request: request).calculateETA() {
            walk = Walk(minutes: max(1, Int((eta.expectedTravelTime / 60).rounded())), meters: eta.distance, exact: true)
        }
    }
}


// MARK: - The list

/// The places on the map, nearest first. A row opens the place's details.
struct FoodListSheet: View {
    @Environment(\.dismiss) private var dismiss
    let places: [FoodPlace]
    let filter: FoodFilter
    /// Distances are from you, else from the middle of the map.
    let origin: CLLocationCoordinate2D?
    let originIsYou: Bool
    let onPick: (FoodPlace) -> Void

    private struct Row: Identifiable {
        var place: FoodPlace
        var meters: Double?
        var id: String { place.id }
    }

    private var rows: [Row] {
        let list = places.map { place in
            Row(place: place, meters: origin.map {
                JourneyCoordinate(lat: $0.latitude, lon: $0.longitude)
                    .distance(to: JourneyCoordinate(lat: place.coordinate.latitude, lon: place.coordinate.longitude))
            })
        }
        return list.sorted { ($0.meters ?? .infinity) < ($1.meters ?? .infinity) }
    }

    private var title: String {
        let what = filter == .all ? "Food" : filter.title
        return "\(what) \(originIsYou ? "near you" : "here") · \(places.count)"
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(rows) { row in
                    Button { onPick(row.place) } label: { rowView(row) }
                        .listRowBackground(Color.tvCard)
                }
            }
            .tvForm()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.tvPage)
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 12) {
            FoodMarker()
            VStack(alignment: .leading, spacing: 2) {
                Text(row.place.name).font(.tvBody).foregroundStyle(Color.tvText).lineLimit(2)
                if let category = row.place.category {
                    Text(category).font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let meters = row.meters {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(FoodRules.fallbackWalkMinutes(meters: meters)) min").font(.subheadline).foregroundStyle(Color.tvSecondary)
                        .lineLimit(1).fixedSize()
                    Text(FoodRules.distanceText(meters)).font(.caption).foregroundStyle(Color.tvSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
