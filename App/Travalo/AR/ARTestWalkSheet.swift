import ARKit
import CoreLocation
import MapKit
import SwiftUI
import TripCore

/// Settings > Test AR walk: pick a start and an end, see Apple's walking route, and open the real
/// AR walking guidance on it. For trying AR on any street, before the trip.
struct ARTestWalkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var location
    @Environment(WalkingRoutes.self) private var routes

    private enum Side { case from, to }
    private enum GeoSupport { case checking, available, unavailable, unsupported }

    @State private var fromText = ""
    @State private var toText = ""
    @State private var from: ARTestWalk.End?
    @State private var to: ARTestWalk.End?
    @State private var fromResults: [PlaceMatch] = []
    @State private var toResults: [PlaceMatch] = []
    @State private var searching: Set<String> = []
    @State private var searchTasks: [String: Task<Void, Never>] = [:]
    @State private var waitingForGPS = false
    @State private var route: StoredWalkRoute?
    @State private var routeWorking = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var geo: GeoSupport = .checking
    @State private var started = false
    @State private var showAR = false
    @FocusState private var focusedSide: Side?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    intro
                    fromCard
                    toCard
                    previewCard
                    modeCard
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { startBar }
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle("Test AR walk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .task { await setUp() }
            .task(id: routeKey) { await computeRoute() }
            .onChange(of: fromText) { _, text in textChanged(.from, text) }
            .onChange(of: toText) { _, text in textChanged(.to, text) }
            .onChange(of: location.location) { _, _ in gotLocation() }
            .fullScreenCover(isPresented: $showAR) {
                if let from, let to {
                    let (step, context) = ARTestWalk.stepAndContext(from: from, to: to)
                    ARWalkView(step: step, context: context, isTest: true)
                }
            }
        }
        .presentationBackground(Color.tvPage)
    }

    // MARK: Pieces

    private var intro: some View {
        Text("Walk anywhere to try AR guidance: pick where you are and where you are going. This uses the same arrows, mini map and tracking as a walk in your journey.")
            .tvSecondaryText()
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fromCard: some View {
        SettingsCard(icon: "circle.dotted", title: "From") {
            field(.from, text: $fromText, end: from, prompt: "Search a place or address")
            SettingsAction(title: waitingForGPS ? "Finding you…" : "Use my location", symbol: "location.fill", busy: waitingForGPS) {
                Task { await useMyLocation() }
            }
            .disabled(from?.isMyLocation == true && !waitingForGPS)
            results(.from)
        }
    }

    private var toCard: some View {
        SettingsCard(icon: "mappin.circle.fill", title: "To", tint: .tvGreen) {
            field(.to, text: $toText, end: to, prompt: "Search a place or address")
            results(.to)
        }
    }

    private func field(_ side: Side, text: Binding<String>, end: ARTestWalk.End?, prompt: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: end == nil ? "magnifyingglass" : "checkmark.circle.fill")
                .foregroundStyle(end == nil ? Color.tvSecondary : Color.tvGreen)
            TextField("", text: text, prompt: tvPrompt(prompt))
                .font(.tvBody)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focusedSide, equals: side)
                .accessibilityLabel(side == .from ? "From" : "To")
            if searching.contains(key(side)) { ProgressView().controlSize(.small) }
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.tvSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .tvField(focused: focusedSide == side)
    }

    @ViewBuilder private func results(_ side: Side) -> some View {
        let list = side == .from ? fromResults : toResults
        let picked = side == .from ? from : to
        if picked == nil, !list.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, match in
                    if index > 0 { Divider().overlay(Color.tvHairline) }
                    Button { pick(match, side: side) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(match.name).font(.tvBody).foregroundStyle(Color.tvText).lineLimit(1)
                            if let address = match.formattedAddress {
                                Text(address).tvSecondaryText().lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if let picked, !picked.isMyLocation, let detail = picked.detail {
            Text(detail).tvSecondaryText().lineLimit(2)
        } else if picked == nil, !searching.contains(key(side)), !(side == .from ? fromText : toText).isEmpty,
                  list.isEmpty, searchTasks[key(side)] == nil {
            Text("Nothing found nearby. Try a more specific name or add the area.").tvSecondaryText()
        }
    }

    private var previewCard: some View {
        SettingsCard(icon: "point.topleft.down.to.point.bottomright.curvepath", title: "Route", tint: .tvKindWalk) {
            if let from, let to {
                Map(position: $camera, interactionModes: [.zoom, .pan]) {
                    if let route {
                        MapPolyline(coordinates: route.points.map { $0.cl })
                            .stroke(Color.tvAccent, lineWidth: 5)
                    } else {
                        MapPolyline(coordinates: [from.coordinate, to.coordinate])
                            .stroke(Color.tvSecondary, style: StrokeStyle(lineWidth: 3, dash: [6, 5]))
                    }
                    Marker(from.name, systemImage: from.isMyLocation ? "location.fill" : "figure.walk", coordinate: from.coordinate)
                        .tint(Color.tvAccent)
                    Marker(to.name, systemImage: "flag.fill", coordinate: to.coordinate).tint(Color.tvGreen)
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                summary
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.tvPage)
                    .frame(height: 120)
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.title2).foregroundStyle(Color.tvSecondary)
                            Text("Choose both places to see the walk").tvSecondaryText()
                        }
                    }
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if routeWorking {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working out the walking route…").tvSecondaryText() }
        } else if let route {
            HStack(spacing: 8) {
                Pill(text: Self.distance(route.meters), color: .tvAccentText, icon: "ruler")
                Pill(text: "\(route.minutes) min walk", color: .tvAccentText, icon: "figure.walk")
                Spacer(minLength: 0)
            }
        } else {
            Label("No walking route found. AR will point straight at the destination.", systemImage: "exclamationmark.triangle.fill")
                .font(.tvCaption).foregroundStyle(Color.tvAmber)
        }
    }

    private var modeCard: some View {
        SettingsCard(icon: "arkit", title: "AR mode here", pill: modePill) {
            Text(modeText).tvSecondaryText()
            Text("The AR screen always shows the running mode in the chip at the top.").tvSecondaryText()
        }
    }

    private var modePill: (text: String, color: Color, icon: String?) {
        switch geo {
        case .checking: return ("Checking", .tvSecondary, nil)
        case .available: return ("Geo tracking", .tvGreen, "building.2")
        case .unavailable, .unsupported: return ("Compass + GPS", .tvAccentText, "location.north.line")
        }
    }

    private var modeText: String {
        switch geo {
        case .checking: return "Checking whether Apple supports Geo tracking at your location…"
        case .available: return "Geo tracking is available here: arrows lock onto the buildings around you, so they are precise. Point the phone at building fronts for a few seconds."
        case .unavailable: return "Geo tracking is not available at this location, so AR falls back to compass and GPS mode: arrows can be off by several metres, so trust street signs over them."
        case .unsupported: return "This device cannot use Geo tracking, so AR uses compass and GPS mode: arrows can be off by several metres."
        }
    }

    private var startBar: some View {
        VStack(spacing: 6) {
            Button {
                startAR()
            } label: {
                Label("Start AR walk", systemImage: "arkit")
            }
            .buttonStyle(.tvPrimary)
            .disabled(from == nil || to == nil)
        }
        .padding(16)
        .background(Color.tvPage)
    }

    // MARK: Actions

    private func key(_ side: Side) -> String { side == .from ? "from" : "to" }

    private var routeKey: String {
        guard let from, let to else { return "-" }
        return "\(from.latitude),\(from.longitude)>\(to.latitude),\(to.longitude)"
    }

    private func setUp() async {
        // Where the person is, for the search region and "Use my location".
        await location.requestPermissionIfNeeded()
        location.refresh()
        Task { await checkGeo() }
        guard !started else { return }
        started = true
        let seedFrom = ARTestWalk.seedFrom, seedTo = ARTestWalk.seedTo
        if let saved = ARTestWalk.loadSaved(), saved.seedFrom == seedFrom, saved.seedTo == seedTo,
           saved.from != nil || saved.to != nil {
            if let end = saved.from { setEnd(.from, end) } else { fromText = saved.fromQuery }
            if let end = saved.to { setEnd(.to, end) } else { toText = saved.toQuery }
            if from?.isMyLocation == true { gotLocation(force: true) }
            return
        }
        // The prefill is searched near the phone: give the first position a few seconds to arrive.
        if !seedFrom.isEmpty || !seedTo.isEmpty {
            var waited = 0.0
            while location.location == nil, location.isAuthorized, waited < 5 {
                try? await Task.sleep(for: .milliseconds(250))
                waited += 0.25
            }
        }
        if !seedFrom.isEmpty { fromText = seedFrom; await search(.from, autoPick: true) }
        if !seedTo.isEmpty { toText = seedTo; await search(.to, autoPick: true) }
    }

    private func checkGeo() async {
        guard ARGeoTrackingConfiguration.isSupported else { geo = .unsupported; return }
        // Not `checkAvailability { … }` written here: that handler would be main-actor isolated, and
        // ARKit calls it on its own queue, which traps in Swift 6 (the sheet crashed on a device).
        let available = await GeoTrackingCheck.isAvailable(at: nil) ?? false
        geo = available ? .available : .unavailable
    }

    private func setEnd(_ side: Side, _ end: ARTestWalk.End?) {
        if end != nil {
            // A picked place ends any search still running for this side (and its spinner).
            searchTasks[key(side)]?.cancel()
            searchTasks[key(side)] = nil
            searching.remove(key(side))
        }
        switch side {
        case .from:
            from = end
            if let end { fromText = end.name; fromResults = [] }
        case .to:
            to = end
            if let end { toText = end.name; toResults = [] }
        }
    }

    private func textChanged(_ side: Side, _ text: String) {
        let current = side == .from ? from : to
        if let current, current.name == text { return }
        if current != nil { if side == .from { from = nil } else { to = nil } }
        waitingForGPS = side == .from ? false : waitingForGPS
        searchTasks[key(side)]?.cancel()
        searchTasks[key(side)] = nil
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            if side == .from { fromResults = [] } else { toResults = [] }
            searching.remove(key(side))
            return
        }
        searchTasks[key(side)] = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await search(side, autoPick: false)
        }
    }

    private func search(_ side: Side, autoPick: Bool) async {
        let text = side == .from ? fromText : toText
        searching.insert(key(side))
        let found = await PlaceLookup.searchNearby(text, near: location.location)
        guard (side == .from ? fromText : toText) == text else { return }
        searching.remove(key(side))
        searchTasks[key(side)] = nil
        if autoPick, let first = found.first {
            pick(first, side: side)
        } else if side == .from {
            fromResults = found
        } else {
            toResults = found
        }
    }

    private func pick(_ match: PlaceMatch, side: Side) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        setEnd(side, ARTestWalk.End(name: match.name, detail: match.formattedAddress,
                                    latitude: match.latitude, longitude: match.longitude))
    }

    private func useMyLocation() async {
        await location.requestPermissionIfNeeded()
        location.refresh()
        waitingForGPS = true
        gotLocation(force: true)
    }

    /// A position arrived: fill "My location" when it is chosen or being waited for.
    private func gotLocation(force: Bool = false) {
        guard let here = location.location, waitingForGPS || from?.isMyLocation == true else { return }
        if !force, from?.isMyLocation == true, !waitingForGPS { return }
        waitingForGPS = false
        setEnd(.from, ARTestWalk.End(name: "My location", detail: nil, latitude: here.coordinate.latitude,
                                     longitude: here.coordinate.longitude, isMyLocation: true))
    }

    private func computeRoute() async {
        route = nil
        guard let from, let to else { return }
        routeWorking = true
        defer { routeWorking = false }
        let leg = ARTestWalk.leg(from: from, to: to)
        await routes.refresh(leg, maxAge: 0)
        guard !Task.isCancelled else { return }
        route = routes.route(for: leg)
        fit(from: from, to: to)
        remember()
    }

    private func fit(from: ARTestWalk.End, to: ARTestWalk.End) {
        var rect = MKMapRect.null
        let points = route?.points.map { $0.cl } ?? [from.coordinate, to.coordinate]
        for point in points {
            let p = MKMapPoint(point)
            rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0.1, height: 0.1))
        }
        let pad = max(rect.width, rect.height) * 0.25 + 150
        camera = .rect(rect.insetBy(dx: -pad, dy: -pad))
    }

    private func remember() {
        ARTestWalk.save(.init(from: from, to: to, fromQuery: fromText, toQuery: toText,
                              seedFrom: ARTestWalk.seedFrom, seedTo: ARTestWalk.seedTo))
    }

    private func startAR() {
        guard from != nil, to != nil else { return }
        routes.clearLive(ARTestWalk.legId)
        remember()
        showAR = true
    }

    static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(Int((meters / 10).rounded()) * 10) m" : String(format: "%.1f km", meters / 1000)
    }
}
