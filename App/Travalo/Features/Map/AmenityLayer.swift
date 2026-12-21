import ARKit
import CoreLocation
import MapKit
import SwiftUI
import TripCore

// The toilets and bins layer on the home map: compact markers and clusters, the chips (Toilets,
// Bins, Konbini), the note with the attribution, "Nearest toilet", and a place's details. Toilets
// and bins come from OpenStreetMap (docs/AMENITIES.md); konbini come from Apple Maps.

enum AmenityText {
    static let attribution = MapText.attribution
    static let caution = MapText.caution
    static let copyrightURL = MapText.copyrightURL
    static let konbiniHint = "Konbini usually have a toilet and a bin: buy something first."

    static func color(_ kind: AmenityKind) -> Color {
        switch kind {
        case .toilet: Color.tvKindTransit
        case .bin: Color.tvGreen
        case .konbini: Color.tvKindActivity
        }
    }
}

// MARK: - What the map draws

/// A toilet, bin or konbini as a point the map can cluster.
struct AmenityPin: MapSpot {
    let id: String
    let lat: Double
    let lon: Double
    let kind: AmenityKind
}

/// One marker: a single place (`count == 1`) or several close together.
struct AmenityMarkerItem: Identifiable, Equatable {
    let id: String
    let lat: Double
    let lon: Double
    let count: Int
    /// The kinds among the members (one for a single place).
    let kinds: Set<AmenityKind>
    let memberIds: [String]

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var kind: AmenityKind? { kinds.count == 1 ? kinds.first : nil }
}

/// A place the person picked: an OpenStreetMap toilet or bin, or a konbini.
enum AmenityTarget: Identifiable {
    case osm(Amenity)
    case konbini(KonbiniPlace)

    var id: String {
        switch self {
        case .osm(let a): a.id
        case .konbini(let k): k.id
        }
    }

    var kind: AmenityKind {
        switch self {
        case .osm(let a): a.kind
        case .konbini: .konbini
        }
    }

    var title: String {
        switch self {
        case .osm(let a): a.title
        case .konbini(let k): k.title
        }
    }

    var lat: Double {
        switch self {
        case .osm(let a): a.lat
        case .konbini(let k): k.lat
        }
    }

    var lon: Double {
        switch self {
        case .osm(let a): a.lon
        case .konbini(let k): k.lon
        }
    }

    var coordinate: JourneyCoordinate { JourneyCoordinate(lat: lat, lon: lon) }
}

// MARK: - Markers

struct AmenityMarker: View {
    let kinds: Set<AmenityKind>
    let count: Int
    var highlighted = false

    private var single: AmenityKind? { kinds.count == 1 ? kinds.first : nil }

    var body: some View {
        if count > 1 {
            HStack(spacing: 3) {
                if let single {
                    Image(systemName: single.symbol).font(.system(size: 12, weight: .bold))
                        .foregroundStyle(AmenityText.color(single))
                }
                Text("\(count)").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
            }
            .foregroundStyle(Color.tvText)
            .padding(.horizontal, 8).frame(minWidth: 28, minHeight: 24)
            .background(Color.tvRaised, in: Capsule())
            .overlay { Capsule().strokeBorder((single.map(AmenityText.color) ?? Color.tvSecondary).opacity(0.8), lineWidth: 1) }
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        } else if let kind = single {
            Image(systemName: kind.symbol)
                .font(.system(size: highlighted ? 15 : 12, weight: .bold))
                .foregroundStyle(highlighted ? Color.white : AmenityText.color(kind))
                .frame(width: highlighted ? 30 : 24, height: highlighted ? 30 : 24)
                .background(highlighted ? Color.tvAccent : Color.tvRaised, in: Circle())
                .overlay { Circle().strokeBorder(highlighted ? Color.white : AmenityText.color(kind).opacity(0.8), lineWidth: 1) }
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        }
    }
}

// MARK: - Chips and the note

/// The chips and, under them, the note: "12 toilets · 3 bins in view", the attribution and
/// "Nearest toilet".
struct AmenityLayerBar: View {
    let amenities: AmenityStore
    let konbini: KonbiniStore
    let toiletsInView: Int
    let binsInView: Int
    let konbiniInView: Int
    let tooFarOut: Bool
    let onNearest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(AmenityKind.allCases) { kind in chip(kind) }
                }
            }
            .contentMargins(.trailing, 28, for: .scrollContent)
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 24)
                }
            }
            note
        }
    }

    private func chip(_ kind: AmenityKind) -> some View {
        let selected = amenities.kinds.contains(kind)
        let color = AmenityText.color(kind)
        return Button { amenities.toggle(kind) } label: {
            Label(kind.chipTitle, systemImage: kind.symbol)
                .font(.system(.footnote).weight(.semibold))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 12).frame(height: 32)
                .foregroundStyle(selected ? Color.tvPage : Color.tvText)
                .background(selected ? color : Color.tvPage.opacity(0.92), in: Capsule())
                .overlay { Capsule().strokeBorder(selected ? color : Color.tvBorder, lineWidth: 1) }
                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                // The pill is 32 pt tall; the tap target is 44.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(kind.chipTitle)
        .accessibilityHint(selected ? "Shown on the map. Double tap to hide." : "Hidden. Double tap to show.")
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "toilet").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.tvAccentText)
                Text(headline).font(.system(.footnote).weight(.semibold)).foregroundStyle(Color.tvText)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 28)
            Text(detail).font(.caption2).foregroundStyle(Color.tvSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !amenities.amenities.isEmpty || !konbini.places.isEmpty {
                Button(action: onNearest) {
                    Label("Nearest toilet", systemImage: "figure.walk")
                        .font(.system(.footnote).weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background(Color.tvAccent, in: Capsule())
                        .foregroundStyle(.white)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityHint("Lists the closest public toilets with walking times")
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 12)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Color.tvPage.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
    }

    private var headline: String {
        if amenities.isFetching && amenities.cache == nil { return "Loading toilets and bins…" }
        if amenities.kinds.isEmpty { return "Pick Toilets, Bins or Konbini" }
        if tooFarOut { return "Toilets and bins: zoom in" }
        var parts: [String] = []
        if amenities.kinds.contains(.toilet) { parts.append(Self.count(toiletsInView, "toilet", "toilets")) }
        if amenities.kinds.contains(.bin) { parts.append(Self.count(binsInView, "bin", "bins")) }
        if amenities.kinds.contains(.konbini) { parts.append(Self.count(konbiniInView, "konbini", "konbini")) }
        return parts.joined(separator: " · ") + " in view"
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

    private var detail: String {
        var lines: [String] = []
        if amenities.kinds.contains(.konbini) {
            lines.append(konbini.isSearching ? "Looking for konbini… " + AmenityText.konbiniHint : AmenityText.konbiniHint)
        }
        if amenities.kinds.contains(.toilet) || amenities.kinds.contains(.bin) {
            if let cache = amenities.cache {
                var text = cache.ageText(now: Date())
                if amenities.isFetching { text += " · updating" }
                lines.append(text + " · " + AmenityText.attribution)
            } else {
                lines.append(amenities.lastFetchFailed
                             ? "The map servers are busy or there is no signal. Trying again later · \(AmenityText.attribution)"
                             : AmenityText.attribution)
            }
        } else {
            lines.append(AmenityText.attribution)
        }
        if amenities.kinds.contains(.bin) { lines.append("Bins are rare in Japan: carry rubbish with you.") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Nearest

struct AmenityNearestSheet: View {
    @Environment(\.dismiss) private var dismiss
    let toilets: [Amenities.Nearby<Amenity>]
    let konbini: [Amenities.Nearby<KonbiniPlace>]
    /// True when the distances are from the map's centre (no location yet).
    let fromMapCentre: Bool
    let onPick: (AmenityTarget) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Public toilets") {
                    if toilets.isEmpty {
                        Text("No public toilets are known near here yet.").tvSecondaryText()
                            .listRowBackground(Color.tvCard)
                    }
                    ForEach(toilets, id: \.spot.id) { near in
                        Button { onPick(.osm(near.spot)) } label: {
                            row(kind: .toilet, title: near.spot.title, facts: ["To the " + near.direction, near.spot.summary],
                                minutes: near.walkMinutes, meters: near.meters)
                        }
                        .listRowBackground(Color.tvCard)
                    }
                }
                if !konbini.isEmpty {
                    Section {
                        ForEach(konbini, id: \.spot.id) { near in
                            Button { onPick(.konbini(near.spot)) } label: {
                                row(kind: .konbini, title: near.spot.title, facts: ["To the " + near.direction, "Buy something first"],
                                    minutes: near.walkMinutes, meters: near.meters)
                            }
                            .listRowBackground(Color.tvCard)
                        }
                    } header: {
                        Text("Konbini")
                    } footer: {
                        Text(AmenityText.konbiniHint)
                    }
                }
                Section {
                    EmptyView()
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(fromMapCentre ? "Distances from the middle of the map (your location is not known yet)."
                                           : "Walking times are estimates from the straight-line distance.")
                        Text(AmenityText.caution)
                        Link(AmenityText.attribution, destination: AmenityText.copyrightURL)
                    }
                    .font(.caption).foregroundStyle(Color.tvSecondary)
                }
            }
            .tvForm()
            .navigationTitle("Nearest toilets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.tvPage)
    }

    private func row(kind: AmenityKind, title: String, facts: [String?], minutes: Int, meters: Double) -> some View {
        HStack(spacing: 12) {
            AmenityMarker(kinds: [kind], count: 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.tvBody).foregroundStyle(Color.tvText).lineLimit(1)
                Text(facts.compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(2)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(minutes) min").tvTimeStyle(.subheadline)
                Text(MapText.distance(meters)).font(.caption).foregroundStyle(Color.tvSecondary)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - A place's details

struct AmenitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var location
    let target: AmenityTarget
    let onDirections: (AmenityTarget) -> Void
    let onAR: (AmenityTarget) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    badges
                    actions
                    factsCard
                    footer
                }
                .padding(16)
            }
            .pageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.tvPage)
    }

    private var here: CLLocation? { location.isAuthorized ? location.location : nil }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            AmenityMarker(kinds: [target.kind], count: 1, highlighted: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(target.title).font(.tvTitle).foregroundStyle(Color.tvText)
                if let here {
                    let meters = JourneyCoordinate(here.coordinate).distance(to: target.coordinate)
                    Text("About \(JourneyRules.walkMinutes(meters: meters * 1.25)) min walk · \(MapText.distance(meters))")
                        .font(.tvBody).foregroundStyle(Color.tvAccentText)
                } else {
                    Text("Turn on location to see how far it is.").tvSecondaryText()
                }
            }
        }
    }

    /// Free or paid, accessible, hours: the three things asked first, as pills.
    @ViewBuilder private var badges: some View {
        if case .osm(let amenity) = target, amenity.kind == .toilet {
            HStack(spacing: 8) {
                pill(amenity.feeText ?? "Fee not mapped", icon: "yensign.circle",
                     tint: amenity.fee == false ? Color.tvGreen : (amenity.fee == true ? Color.tvAmber : Color.tvSecondary))
                pill(amenity.wheelchairText ?? "Access not mapped", icon: "figure.roll",
                     tint: amenity.wheelchair == .yes ? Color.tvGreen : (amenity.wheelchair == nil ? Color.tvSecondary : Color.tvAmber))
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if case .konbini = target {
            pill("Buy something first", icon: "cart", tint: Color.tvAmber)
        }
    }

    private func pill(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.system(.footnote).weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(tint.opacity(0.15), in: Capsule())
    }

    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    dismiss()
                    onDirections(target)
                } label: {
                    Label("Directions", systemImage: "figure.walk")
                }
                .buttonStyle(.tvPrimary)
                .disabled(here == nil)
                if MapText.arAvailable {
                    Button {
                        dismiss()
                        onAR(target)
                    } label: {
                        Label("AR walk", systemImage: "arkit").lineLimit(1).fixedSize()
                    }
                    .buttonStyle(.tvSecondaryCompact)
                    .disabled(here == nil)
                }
            }
            Button { openInAppleMaps() } label: {
                Label("Open in Apple Maps", systemImage: "map")
            }
            .buttonStyle(.tvSecondary)
        }
    }

    private var factsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch target {
            case .osm(let amenity):
                let facts = amenity.facts
                if facts.isEmpty && amenity.notes == nil {
                    Text("No details were mapped for this \(amenity.kind == .toilet ? "toilet" : "bin").").tvSecondaryText()
                }
                ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                    if index > 0 { Divider().overlay(Color.tvHairline) }
                    row(fact.label, fact.value)
                }
                if let notes = amenity.notes {
                    if !facts.isEmpty { Divider().overlay(Color.tvHairline) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Notes").tvOverline()
                        Text(notes).font(.tvBody).foregroundStyle(Color.tvText)
                    }
                }
            case .konbini(let place):
                row("Shop", place.name)
                if let address = place.address {
                    Divider().overlay(Color.tvHairline)
                    row("Address", address)
                }
                Divider().overlay(Color.tvHairline)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Toilet and bin").tvOverline()
                    Text(AmenityText.konbiniHint).font(.tvBody).foregroundStyle(Color.tvText)
                    Text("Ask the staff before using the toilet; some shops do not have one.").tvSecondaryText()
                }
            }
        }
        .card()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.tvSecondary)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(Color.tvText).multilineTextAlignment(.trailing)
        }
        .font(.tvBody)
    }

    @ViewBuilder private var footer: some View {
        if case .osm(let amenity) = target {
            VStack(alignment: .leading, spacing: 6) {
                Label(AmenityText.caution, systemImage: "exclamationmark.bubble")
                    .font(.footnote).foregroundStyle(Color.tvAmber)
                if let checked = amenity.checkDate {
                    Text("Last checked by a mapper: \(MapText.checkedText(checked))").tvSecondaryText()
                } else {
                    Text("No date when a mapper last checked it.").tvSecondaryText()
                }
                HStack(spacing: 14) {
                    Link(AmenityText.attribution, destination: AmenityText.copyrightURL)
                    if let osm = amenity.openStreetMapURL { Link("View on OpenStreetMap", destination: osm) }
                }
                .font(.caption)
            }
        } else {
            Text("Found with Apple Maps. Opening hours and facilities vary by shop.").tvSecondaryText()
        }
    }

    private func openInAppleMaps() {
        let item: MKMapItem
        if case .konbini(let place) = target, let found = place.item {
            item = found
        } else {
            item = MKMapItem(location: CLLocation(latitude: target.lat, longitude: target.lon), address: nil)
            item.name = target.title
        }
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}
