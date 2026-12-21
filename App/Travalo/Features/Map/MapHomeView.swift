import CoreLocation
import MapKit
import SwiftUI
import TripCore

/// Home: the whole map with where you are and the day's journey drawn on it, the day's steps in
/// a sheet over it (start and stop a step right there), and guidance for the active step in a
/// banner at the top.
struct MapHomeView: View {
    @Environment(TripStore.self) private var store
    @Environment(WalkingRoutes.self) private var routes
    @Environment(PlaceResolver.self) private var resolver
    @Environment(LocationService.self) private var location
    @Environment(JourneyCoordinator.self) private var journeys
    @Environment(AppNavigation.self) private var navigation

    @State private var selectedDayId: String?
    @State private var detent: SheetDetent = .medium
    /// The step whose details fill the sheet.
    @State private var detailId: String?
    /// The journey a leg's details were opened from: back returns there.
    @State private var detailBackId: String?
    /// The step picked in the list (highlighted, framed on the map).
    @State private var selectedId: String?
    @State private var camera: MapCameraPosition = .automatic
    @Environment(StepTracker.self) private var tracker
    @State private var offer: OfferedStep?
    @State private var showSettings = false
    @State private var addTarget: AddTarget?
    @State private var lastRecompute = Date.distantPast
    @State private var layout = MapLayout()
    /// Journeys the person folded or unfolded, by group id; the rest follow the default.
    @State private var expandedOverrides: [String: Bool] = [:]
    /// The sheet's height before a step was started (it shrinks to small while one is active).
    @State private var detentBeforeActive: SheetDetent?
    /// The step that was active last, stopped or finished: the small sheet stays at it.
    @State private var lastActiveId: String?
    /// The part of the map on screen, as MapKit last reported it.
    @State private var visibleRegion: MKCoordinateRegion?
    /// A walk to a toilet, bin or konbini drawn on the map (Directions in a place's details).
    @State private var mapWalk: MapWalk?
    @State private var showWalkAR = false
    /// The toilets and bins layer (off by default): OpenStreetMap toilets and bins, and konbini from Apple Maps.
    @State private var amenities = AmenityStore()
    @State private var konbini = KonbiniStore()
    @State private var amenityDetail: AmenityTarget?
    @State private var showAmenityNearest = false
    /// A place picked in "Nearest toilet": its details open once that list has closed.
    @State private var pendingAmenity: AmenityTarget?
    /// The food layer (off by default): places from Apple Maps around the map's centre.
    @State private var food = FoodStore()
    @State private var foodDetail: FoodPlace?
    @State private var showFoodList = false
    /// When set, the list shows only these places (a cluster too tight to zoom apart).
    @State private var foodListIds: Set<String>?
    /// A place picked in the list: its details open once the list has closed.
    @State private var pendingFood: FoodPlace?
    /// The person panned or zoomed the map since it was last framed here: new geometry then
    /// leaves it alone until the selection changes.
    @State private var userMovedMap = false
    /// The general map is following the person (nothing picked or under way).
    @State private var followingHere = false
    @State private var followedCentre: CLLocationCoordinate2D?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                GeometryReader { geo in
                    if let trip = store.trip, !trip.days.isEmpty {
                        let now = store.now(at: timeline.date)
                        let context = DayContext(trip: trip, day: day(in: trip, now: now), now: now)
                        let active = DayContext.activeStep(in: trip, now: now)
                        screen(context: context, active: active, geo: geo)
                    } else {
                        Text("This trip has no days yet.").tvSecondaryText()
                            .frame(maxWidth: .infinity, maxHeight: .infinity).pageBackground()
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .tripDestinations()
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(item: $addTarget) { AddItemSheet(target: $0) }
            .sheet(isPresented: Binding(get: { tracker.showsAlwaysExplainer },
                                        set: { if !$0 && tracker.showsAlwaysExplainer { tracker.declineAlways() } })) {
                AlwaysLocationExplainer()
            }
            .sheet(item: $foodDetail) { place in
                let origin = foodOrigin()
                FoodPlaceSheet(place: place, origin: origin.coordinate, originIsYou: origin.isYou)
            }
            .sheet(item: $amenityDetail) { target in
                AmenitySheet(target: target, onDirections: { walk(toAmenity: $0) }, onAR: { walk(toAmenity: $0, inAR: true) })
            }
            .sheet(isPresented: $showAmenityNearest, onDismiss: {
                if let target = pendingAmenity { pendingAmenity = nil; amenityDetail = target }
            }) {
                let near = nearestAmenities()
                AmenityNearestSheet(toilets: near.toilets, konbini: near.konbini, fromMapCentre: near.fromMapCentre) { target in
                    pendingAmenity = target
                    showAmenityNearest = false
                }
            }
            .sheet(isPresented: $showFoodList, onDismiss: {
                foodListIds = nil
                if let place = pendingFood { pendingFood = nil; foodDetail = place }
            }) {
                let origin = foodOrigin()
                let shown = food.places.filter { foodListIds?.contains($0.id) ?? true }
                FoodListSheet(places: shown, filter: food.filter, origin: origin.coordinate, originIsYou: origin.isYou) { place in
                    pendingFood = place
                    showFoodList = false
                }
            }
            .fullScreenCover(isPresented: $showWalkAR) {
                if let mapWalk {
                    let (step, context) = mapWalk.stepAndContext
                    ARWalkView(step: step, context: context, isTest: true, standaloneDoneTitle: "End walk")
                }
            }
        }
        .task { await location.requestPermissionIfNeeded() }
        // Food: a search when the layer is switched on or a chip is picked (never on every move).
        .task(id: food.isOn ? "on|" + food.filter.rawValue : "off") {
            guard food.isOn else { return }
            await searchFood()
        }
        // Konbini: a search when the layer and its chip are on, and when the map has moved to a new area.
        .task(id: konbiniTaskKey()) {
            guard amenities.isOn, amenities.kinds.contains(.konbini), let region = visibleRegion else { return }
            #if DEBUG
            if DebugScreenshot.current?.isAmenity == true { return }
            #endif
            await konbini.search(around: region.center, radius: FoodRules.radius(latitudeSpan: region.span.latitudeDelta))
        }
        #if DEBUG
        // Test hook: `-TravaloScreenshot toiletMap | toiletNearest | toiletDetail` turns the layer on
        // around Shibuya with hand-made places (no network).
        .task {
            guard let shot = DebugScreenshot.current, shot.isAmenity else { return }
            let shibuya = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35.6595, longitude: 139.7005),
                                             latitudinalMeters: 1_100, longitudinalMeters: 1_100)
            try? await Task.sleep(for: .milliseconds(2500))
            userMovedMap = true
            followingHere = false
            camera = .region(shibuya)
            visibleRegion = shibuya
            amenities.loadDemo(DemoAmenities.amenities)
            konbini.loadDemo(DemoAmenities.konbini)
            amenities.kinds = Set(AmenityKind.allCases)
            amenities.isOn = true
            try? await Task.sleep(for: .milliseconds(800))
            if shot == .toiletNearest { showAmenityNearest = true }
            if shot == .toiletDetail { amenityDetail = .osm(DemoAmenities.amenities[0]) }
        }
        // Test hook: `-TravaloScreenshot foodMap | foodRamen | foodDetail` turns Food on around Shibuya.
        .task {
            guard let shot = DebugScreenshot.current, shot.isFood else { return }
            let shibuya = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35.6595, longitude: 139.7005),
                                             latitudinalMeters: 1_800, longitudinalMeters: 1_800)
            try? await Task.sleep(for: .milliseconds(2500))
            userMovedMap = true
            followingHere = false
            camera = .region(shibuya)
            visibleRegion = shibuya
            food.filter = shot == .foodRamen ? .ramen : .all
            food.isOn = true
            if shot == .foodDetail {
                for _ in 0..<60 where food.places.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
                try? await Task.sleep(for: .milliseconds(800))
                foodDetail = food.places.first
            }
            if shot == .foodList {
                for _ in 0..<60 where food.places.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
                try? await Task.sleep(for: .milliseconds(800))
                showFoodList = true
            }
        }
        #endif
    }

    // MARK: Layout

    private func screen(context: DayContext, active: (context: DayContext, step: DayStep)?, geo: GeometryProxy) -> some View {
        let activeNow = active.map { $0.context.day.id == context.day.id } ?? false
        let heights: [SheetDetent: CGFloat] = [
            // Under way: the active step and the next. Otherwise room for three or four rows.
            .small: activeNow ? 286 : 392,
            .medium: max(300, geo.size.height * 0.56),
            .large: geo.size.height - 8,
        ]
        let activeHere = active.flatMap { $0.context.day.id == context.day.id ? $0.step : nil }
        let banner = active.map { Guidance.content(for: $0.step, context: $0.context, routes: routes, location: tracker.location) }
        let newLayout = MapLayout(
            size: CGSize(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom),
            top: geo.safeAreaInsets.top + (banner != nil || offer != nil ? 120 : 56) + (mapWalk != nil ? 64 : 0),
            bottom: geo.safeAreaInsets.bottom + min(heights[detent] ?? 300, heights[.medium] ?? 300))
        let amenityView = amenityMarkers()
        let walkLine = mapWalk.map { JourneyGeometry.geometry(for: $0.leg, routes: routes).drawable } ?? []
        let base = ZStack(alignment: .top) {
            JourneyMap(context: context, focusId: selectedId ?? activeHere?.id, dimOthers: activeHere != nil || selectedId != nil,
                       camera: $camera,
                       extraWalk: walkLine,
                       amenityMarkers: amenityView.items, highlightedAmenityId: amenityHighlightId(),
                       onAmenityTap: { tappedAmenity($0) },
                       foodClusters: foodClusters(), highlightedFoodId: foodDetail?.id,
                       onFoodTap: { tappedFood($0) },
                       onRegion: { visibleRegion = $0 },
                       onUserGesture: {
                           userMovedMap = true
                           followingHere = false
                       })
                // The camera frames what it shows between the banner and the sheet.
                .safeAreaPadding(EdgeInsets(top: layout.top, leading: 16, bottom: layout.bottom, trailing: 16))
                .ignoresSafeArea()

            VStack(alignment: .trailing, spacing: 10) {
                if let mapWalk {
                    MapWalkBanner(walk: mapWalk, onAR: { showWalkAR = true },
                                  onClose: { withAnimation { self.mapWalk = nil } })
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let offer {
                    NextStepOffer(title: offer.title, onStart: { startOffered(offer) }, onDismiss: { withAnimation { self.offer = nil } })
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if let active, let banner {
                    GuidanceBanner(content: banner, onDone: { done(active.step, in: active.context) },
                                   onTap: { open(active.step, dayId: active.context.day.id) })
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        if store.isPretending, let local = LocalTime(instant: context.now, zone: context.day.zone) {
                            Pill(text: "Test clock: \(local.dateText), \(local.timeText)", color: .tvWarning,
                                 icon: "wrench.and.screwdriver.fill")
                                .background(Color.tvPage.opacity(0.85), in: Capsule())
                        }
                        if resolver.isWorking {
                            FindingPlacesChip()
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        // During a walk to a place its banner carries the attribution; the map needs the room.
                        foodBar
                        if amenities.isOn, mapWalk == nil {
                            AmenityLayerBar(amenities: amenities, konbini: konbini,
                                            toiletsInView: amenityView.toilets, binsInView: amenityView.bins,
                                            konbiniInView: amenityView.konbini, tooFarOut: amenityView.tooFarOut,
                                            onNearest: { showAmenityNearest = true })
                                .padding(.trailing, 64)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    Spacer(minLength: 0).layoutPriority(-1)
                    controls(context: context)
                }
                .animation(.snappy, value: resolver.isWorking)
                .animation(.snappy, value: amenities.isOn)
                .animation(.snappy, value: food.isOn)
                .animation(.snappy, value: food.isSearching)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .animation(.snappy, value: mapWalk?.targetId)

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                sheet(context: context, activeHere: activeHere, heights: heights, bottomInset: geo.safeAreaInsets.bottom)
            }
            // The sheet runs to the bottom edge; the floating tab bar sits over its foot.
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .onAppear { layout = newLayout; takeFocus(); refit(context: context, active: activeHere, animated: false) }
        .onChange(of: newLayout) { old, value in
            layout = value
            // The first real size (the view starts at zero), or a turn of the phone: frame again.
            if old.size != value.size { refit(context: context, active: activeHere, animated: false, in: value, force: false) }
        }
        // Permission answered: the general map can follow you now (or must fall back to the day).
        .onChange(of: location.isAuthorized) { _, _ in refit(context: context, active: activeHere, force: false) }
        // The first position arrived: start following at neighbourhood zoom (if nothing is picked).
        .onChange(of: location.location != nil) { _, _ in refit(context: context, active: activeHere, force: false) }
        // While the general map follows you: live positions keep it centred (stops with the map).
        .task(id: followingHere) {
            guard followingHere else { return }
            do {
                for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                    guard followingHere else { break }
                    if let here = update.location?.coordinate { followed(to: here) }
                }
            } catch {}
        }
        .onChange(of: mapWalk?.targetId) { _, _ in refit(context: context, active: activeHere) }
        let second = base
        // Toilets and bins for the trip's cities: fetched once and kept, only while the layer is on (server first).
        .task(id: amenityTaskKey(context.trip)) {
            await amenities.refreshIfNeeded(for: context.trip)
        }
        .onChange(of: navigation.focus) { _, _ in takeFocus() }
        .onChange(of: context.day.id) { _, _ in refit(context: context, active: activeHere) }
        .onChange(of: active?.step.id) { old, id in
            if let active, active.context.day.id != context.day.id { selectedDayId = active.context.day.id }
            refit(context: active?.context ?? context, active: active?.step)
            if id != nil {
                // Started here, from Days or by the tracker moving on: remember the height to return to.
                if old == nil, detentBeforeActive == nil { detentBeforeActive = detent }
                withAnimation { detent = .small }
            } else if let old {
                // Stopped or done: the day's whole list comes back, the step in its place.
                lastActiveId = old
                withAnimation { detent = SheetDetent.afterActiveStep(current: detent, before: detentBeforeActive) }
                detentBeforeActive = nil
            }
        }
        let focused = second
        .onChange(of: selectedId) { _, _ in refit(context: context, active: activeHere) }
        // New geometry (a route worked out, a place found): frame again, unless the person has
        // moved the map since.
        .onChange(of: StepGeometry.all(context, routes: routes, resolver: resolver).count + walkLine.count) { _, _ in
            refit(context: context, active: activeHere, force: false)
        }
        #if DEBUG
        // Test hook: `-TravaloScreenshot <step detail>` opens one step's details at full height.
        .task {
            guard let shot = DebugScreenshot.current, shot.isStepDetail else { return }
            if [.journeyDetail, .rideDetail, .walkDetail].contains(shot) {
                await DebugScreenshot.planAllJourneys(store: store, journeys: journeys, resolver: resolver)
            }
            // A travel day: the day's list of steps, no step opened.
            if shot == .travelDay {
                for _ in 0..<80 {
                    if let trip = store.trip, let dayId = DebugScreenshot.plannedTrainDay(in: trip) {
                        selectedDayId = dayId
                        detent = .large
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                return
            }
            for _ in 0..<80 {
                if let trip = store.trip, let found = shot.target(in: trip, now: store.now()) {
                    selectedDayId = found.dayId
                    try? await Task.sleep(for: .milliseconds(600))
                    open(found.step, dayId: found.dayId)
                    detent = .large
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        #endif
        return focused
        // Plan each step of the day that leads somewhere new, and keep its walks on the phone.
        .task(id: context.day.id + "|" + context.plan.entries.map(\.item.id).joined(separator: ",")) {
            for entry in context.plan.entries where journeys.needsAttention(entry, in: context.trip) {
                await journeys.ensureJourney(for: entry.item.id, store: store, resolver: resolver)
            }
            for step in context.steps { if let leg = step.leg, leg.kind == .walk { await routes.refresh(leg) } }
        }
        // The walking route for an active walk (the tracker follows the live location).
        .task(id: active.flatMap { $0.step.leg?.kind == .walk ? $0.step.id : nil }) {
            guard let leg = active?.step.leg, leg.kind == .walk else { return }
            if WalkingRoutes.key(for: leg) != nil {
                await routes.refresh(leg, maxAge: 6 * 3600)
            } else if let here = tracker.location?.coordinate ?? location.freshLocation?.coordinate {
                await routes.recompute(leg, from: here)
            }
        }
        .onChange(of: tracker.location) { _, here in
            guard let here, let leg = active?.step.leg, leg.kind == .walk else { return }
            considerRecompute(leg: leg, at: here)
            // Navigation view: keep following you along the walk (unless another step is picked).
            if selectedId == nil, mapWalk == nil, let follow = walkCamera(leg, at: here.coordinate) {
                withAnimation(.easeInOut(duration: 0.8)) { camera = follow }
            }
        }
    }

    private func controls(context: DayContext) -> some View {
        VStack(spacing: 0) {
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Settings")
            Divider().frame(width: 30).overlay(Color.tvBorder)
            Button { showSettings = true } label: {
                SyncCloudIcon().frame(width: 44, height: 44)
            }
            Divider().frame(width: 30).overlay(Color.tvBorder)
            Button {
                selectedId = nil
                let active = store.trip.flatMap { DayContext.activeStep(in: $0, now: store.now()) }
                if let active { selectedDayId = active.context.day.id }
                if active == nil, mapWalk == nil, location.isAuthorized {
                    // Nothing under way: follow where you are, whichever day the sheet shows.
                    follow(fallback: dayOverview(context))
                } else {
                    refit(context: active?.context ?? context, active: active?.step)
                }
            } label: {
                Image(systemName: followingHere ? "location.fill" : "location").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Re-centre the map")
            Divider().frame(width: 30).overlay(Color.tvBorder)
            Button {
                amenities.isOn.toggle()
                if !amenities.isOn { amenityDetail = nil }
            } label: {
                Image(systemName: "toilet")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(amenities.isOn ? Color.tvKindTransit : Color.tvSecondary)
                    .frame(width: 44, height: 44)
                    .background(amenities.isOn ? Color.tvKindTransit.opacity(0.18) : .clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel(amenities.isOn ? "Hide toilets and bins" : "Show toilets and bins")
            Divider().frame(width: 30).overlay(Color.tvBorder)
            Button {
                food.isOn.toggle()
                if !food.isOn { foodDetail = nil }
            } label: {
                Image(systemName: "fork.knife")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(food.isOn ? Color.tvAmber : Color.tvSecondary)
                    .frame(width: 44, height: 44)
                    .background(food.isOn ? Color.tvAmber.opacity(0.18) : .clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel(food.isOn ? "Hide food nearby" : "Show food nearby")
        }
        .font(.system(.body).weight(.semibold))
        .foregroundStyle(Color.tvAccentText)
        .background(Color.tvPage.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
    }

    @ViewBuilder
    private func sheet(context: DayContext, activeHere: DayStep?, heights: [SheetDetent: CGFloat], bottomInset: CGFloat) -> some View {
        let detailStep = detailId.flatMap { context.step(id: $0) }
        let planning = context.plan.entries.filter { journeys.planning.contains($0.item.id) }.count
        BottomSheet(detent: $detent, heights: heights, bottomInset: bottomInset) {
            if let detailStep {
                StepDetailHeader(step: detailStep, context: context,
                                 backLabel: detailBackId == nil ? "Back to the steps" : "Back to the journey") { closeDetail() }
            } else {
                SheetHeader(
                    context: context,
                    canGoBack: context.index > 0, canGoForward: context.index < context.trip.days.count - 1,
                    onDay: { delta in moveDay(delta, in: context) },
                    onToday: todayAction(context))
            }
        } content: {
            if let detailStep {
                StepDetailBody(step: detailStep, context: context, onStart: { start($0) }, onClose: { closeDetail() },
                               onOpenStep: { openFromDetail($0) })
            } else if detent == .small {
                CompactSteps(context: context, activeId: activeHere?.id, lastActiveId: lastActiveId,
                             onOpen: { open($0, dayId: context.day.id) },
                             onStart: { start($0) }, planning: planning)
            } else {
                StepList(context: context, selectedId: selectedId ?? activeHere?.id,
                         expanded: { isExpanded($0, in: context) },
                         onToggle: { group in
                             let now = isExpanded(group, in: context)
                             withAnimation(.snappy) { expandedOverrides[group.id] = !now }
                         },
                         onOpen: { open($0, dayId: context.day.id) }, onStart: { start($0) },
                         onAdd: { addTarget = AddTarget(dayId: context.day.id) },
                         planning: planning)
            }
        }
    }

    /// A journey's legs show unless it is finished (or the person folded it); the one under way
    /// always shows when nobody chose otherwise.
    private func isExpanded(_ group: DayStepGroup, in context: DayContext) -> Bool {
        if let chosen = expandedOverrides[group.id] { return chosen }
        if group.legs.contains(where: \.isActive) { return true }
        if group.parent.status(in: context.trip) == .done { return false }
        return true
    }

    // MARK: Days

    /// The chosen day, else the day of the active step, else today, else the next day of the
    /// trip (or its last).
    private func day(in trip: EffectiveTrip, now: Date) -> Day {
        if let id = selectedDayId, let day = trip.day(id: id) { return day }
        if let id = trip.activeLeg?.leg.id ?? trip.activeStepId, let dayId = DayContext.dayId(containingStep: id, in: trip),
           let day = trip.day(id: dayId) { return day }
        return Self.today(in: trip, now: now)
    }

    static func today(in trip: EffectiveTrip, now: Date) -> Day {
        if let today = trip.days.first(where: { LocalTime(instant: now, zone: $0.zone)?.day == $0.date }) { return today }
        if let next = trip.days.first(where: { day in LocalTime(instant: now, zone: day.zone).map { $0.day < day.date } ?? false }) {
            return next
        }
        return trip.days[trip.days.count - 1]
    }

    private func moveDay(_ delta: Int, in context: DayContext) {
        let index = context.index + delta
        guard context.trip.days.indices.contains(index) else { return }
        selectedId = nil
        detailId = nil
        selectedDayId = context.trip.days[index].id
    }

    private func todayAction(_ context: DayContext) -> (() -> Void)? {
        let today = Self.today(in: context.trip, now: context.now)
        guard today.id != context.day.id else { return nil }
        return {
            selectedId = nil
            detailId = nil
            selectedDayId = today.id
        }
    }

    // MARK: Steps

    private func open(_ step: DayStep, dayId: String) {
        if case .free = step.kind { return }
        if case .transfer = step.kind { return }
        selectedDayId = dayId
        selectedId = step.id
        detailId = step.id
        detailBackId = nil
        if detent == .small { withAnimation { detent = .medium } }
    }

    /// A leg opened from its journey's details; back returns to the journey.
    private func openFromDetail(_ step: DayStep) {
        detailBackId = detailId
        selectedId = step.id
        detailId = step.id
    }

    private func closeDetail() {
        if let back = detailBackId {
            detailBackId = nil
            detailId = back
            selectedId = back
            return
        }
        detailId = nil
        // Back to guiding the active step, if there is one.
        if store.trip?.activeLeg != nil || store.trip?.activeStepId != nil { selectedId = nil }
    }

    /// Starts a step from the sheet or its details; the map then guides it.
    private func start(_ step: DayStep) {
        let heightBefore = detent
        let wasIdle = store.trip.map { $0.activeLeg == nil && $0.activeStepId == nil } ?? true
        guard store.start(step) else { return }
        if wasIdle { detentBeforeActive = heightBefore }
        // Location is asked for when a step is first started, never at launch.
        if step.leg != nil {
            Task {
                await tracker.prepareForTracking()
                tracker.sync(store: store)
            }
        }
        offer = nil
        detailId = nil
        selectedId = nil
        withAnimation { detent = .small }
    }

    private func done(_ step: DayStep, in context: DayContext) {
        guard store.markDone(step), let trip = store.trip else { return }
        let updated = DayContext(trip: trip, day: context.day, now: context.now)
        if let next = DaySteps.nextStartable(after: step.id, in: updated.steps, trip: trip) {
            withAnimation { offer = OfferedStep(stepId: next.id, dayId: context.day.id, title: StepText.title(next, in: trip)) }
        }
    }

    private func startOffered(_ offered: OfferedStep) {
        guard let trip = store.trip, let day = trip.day(id: offered.dayId),
              let step = DayContext(trip: trip, day: day, now: store.now()).step(id: offered.stepId) else {
            offer = nil
            return
        }
        start(step)
    }

    /// A step asked for by Days or an item's details.
    private func takeFocus() {
        guard let focus = navigation.focus, let trip = store.trip else { return }
        navigation.focus = nil
        selectedDayId = focus.dayId ?? DayContext.dayId(containingStep: focus.stepId, in: trip)
        selectedId = focus.stepId
        detailId = nil
        if detent == .small { detent = .medium }
    }

    // MARK: Food

    /// Where to search: you while the map follows you (and a position is known), else the middle
    /// of the map; without either, the day's last known region.
    private func foodCentre() -> CLLocationCoordinate2D? {
        if followingHere, let here = tracker.location?.coordinate ?? location.freshLocation?.coordinate { return here }
        return visibleRegion?.center
    }

    /// One pin per 44 pt square of screen (the open place always stays a pin of its own). Recomputed
    /// when the map comes to rest, as `visibleRegion` only changes then. MapKit reports the region of
    /// the part between the banner and the sheet (the map's safe area), so that is the size used.
    private func foodClusters() -> [FoodClustering.Cluster] {
        guard food.isOn else { return [] }
        let open = foodDetail?.id
        let points = food.places.filter { $0.id != open }
            .map { FoodClustering.Point(id: $0.id, lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
        var clusters: [FoodClustering.Cluster]
        if let region = visibleRegion {
            clusters = FoodClustering.group(points, centreLat: region.center.latitude, centreLon: region.center.longitude,
                                            latSpan: region.span.latitudeDelta, lonSpan: region.span.longitudeDelta,
                                            width: layout.band.width, height: layout.band.height)
        } else {
            clusters = FoodClustering.group(points, centreLat: 0, centreLon: 0, latSpan: 0, lonSpan: 0, width: 0, height: 0)
        }
        if let place = foodDetail, food.isOn {
            clusters.append(.init(id: place.id, memberIds: [place.id], lat: place.coordinate.latitude,
                                  lon: place.coordinate.longitude, spreadMeters: 0))
        }
        return clusters
    }

    /// A place opens its details. A cluster zooms in on its places, or, when they are too close
    /// to come apart, lists them.
    private func tappedFood(_ cluster: FoodClustering.Cluster) {
        if cluster.count == 1, let place = food.place(id: cluster.memberIds[0]) {
            foodDetail = place
            return
        }
        if cluster.spreadMeters < 40 || (visibleRegion?.span.latitudeDelta ?? 1) < 0.0012 {
            foodListIds = Set(cluster.memberIds)
            showFoodList = true
            return
        }
        let coordinates = cluster.memberIds.compactMap { food.place(id: $0)?.coordinate }
        if let rect = MapFraming.rect(coordinates, size: layout.band, topInset: 0, bottomInset: 0, minimumMeters: 120) {
            userMovedMap = true
            followingHere = false
            withAnimation(.easeInOut(duration: 0.5)) { camera = .rect(rect) }
        }
    }

    @ViewBuilder private var foodBar: some View {
        if food.isOn {
            FoodLayerBar(food: food, offerSearch: offersFoodSearch(), onSearchHere: { searchFoodHere() },
                         onList: { foodListIds = nil; showFoodList = true })
                .frame(maxWidth: .infinity, alignment: .leading)
                // Clear of the control rail, so the last visible chip fades out before it.
                .padding(.trailing, 64)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func foodRadius() -> Double {
        FoodRules.radius(latitudeSpan: visibleRegion?.span.latitudeDelta ?? 0.01)
    }

    private func searchFood() async {
        // The first region can arrive a moment after the layer is switched on.
        for _ in 0..<20 where foodCentre() == nil { try? await Task.sleep(for: .milliseconds(150)) }
        guard let centre = foodCentre() else { return }
        await food.search(around: centre, radius: foodRadius())
    }

    private func searchFoodHere() {
        guard let centre = visibleRegion?.center else { return }
        let radius = foodRadius()
        Task { await food.search(around: centre, radius: radius) }
    }

    /// "Search this area": the map has moved or zoomed well away from the last search.
    private func offersFoodSearch() -> Bool {
        guard food.isOn, let region = visibleRegion, let last = food.lastCentre else { return false }
        return FoodRules.shouldOfferSearch(
            lastCentre: JourneyCoordinate(last), lastRadius: food.lastRadius,
            centre: JourneyCoordinate(region.center), radius: foodRadius())
    }

    /// Distances in a place's details start from you, else the middle of the map.
    private func foodOrigin() -> (coordinate: CLLocationCoordinate2D?, isYou: Bool) {
        if let here = tracker.location?.coordinate ?? (location.isAuthorized ? location.location?.coordinate : nil) {
            return (here, true)
        }
        return (visibleRegion?.center, false)
    }

    // MARK: Toilets and bins

    /// Changes when the layer is switched or the trip's regions change (a new city).
    private func amenityTaskKey(_ trip: EffectiveTrip) -> String {
        guard amenities.isOn else { return "off" }
        return AmenityStore.regions(for: trip).map(\.overpassText).joined(separator: ";")
    }

    /// Changes when the layer and Konbini are on and the map has settled over a new area (about
    /// 350 m cells), so a search runs only then; MapKit answers repeat areas from the cache.
    private func konbiniTaskKey() -> String {
        guard amenities.isOn, amenities.kinds.contains(.konbini), let region = visibleRegion else { return "off" }
        return KonbiniStore.cacheKey(region.center, radius: FoodRules.radius(latitudeSpan: region.span.latitudeDelta))
    }

    /// The markers for the part of the map on screen (toilets, bins and konbini the chips show),
    /// clustered on a 7-cell-wide grid (at most 70), plus the counts for the note; nothing when
    /// zoomed out past about 200 km.
    private func amenityMarkers() -> (items: [AmenityMarkerItem], toilets: Int, bins: Int, konbini: Int, tooFarOut: Bool) {
        guard amenities.isOn, let region = visibleRegion else { return ([], 0, 0, 0, false) }
        let half = (lat: region.span.latitudeDelta / 2, lon: region.span.longitudeDelta / 2)
        let box = GeoBox(south: region.center.latitude - half.lat, west: region.center.longitude - half.lon,
                         north: region.center.latitude + half.lat, east: region.center.longitude + half.lon)
        guard region.span.latitudeDelta <= 2 else { return ([], 0, 0, 0, true) }
        var pins: [AmenityPin] = []
        var counts: [AmenityKind: Int] = [:]
        for amenity in amenities.shown where box.contains(amenity.coordinate) {
            pins.append(AmenityPin(id: amenity.id, lat: amenity.lat, lon: amenity.lon, kind: amenity.kind))
            counts[amenity.kind, default: 0] += 1
        }
        if amenities.kinds.contains(.konbini) {
            for place in konbini.places where box.contains(place.coordinate) {
                pins.append(AmenityPin(id: place.id, lat: place.lat, lon: place.lon, kind: .konbini))
                counts[.konbini, default: 0] += 1
            }
        }
        let byId = Dictionary(pins.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        var items = MapSpots.clusters(pins, in: box.padded(meters: 300), cellsAcross: 7, limit: 70).map { cluster in
            AmenityMarkerItem(id: cluster.id, lat: cluster.center.lat, lon: cluster.center.lon, count: cluster.count,
                              kinds: Set(cluster.spotIds.compactMap { byId[$0] }), memberIds: cluster.spotIds)
        }
        // The place whose details are open or that a walk leads to stays a marker of its own.
        if let open = amenityHighlightId(), !items.contains(where: { $0.id == open }),
           let target = amenityTarget(id: open) {
            items.removeAll { $0.count == 1 && $0.id == open }
            items.append(AmenityMarkerItem(id: open, lat: target.lat, lon: target.lon, count: 1, kinds: [target.kind], memberIds: [open]))
        }
        return (items, counts[.toilet] ?? 0, counts[.bin] ?? 0, counts[.konbini] ?? 0, false)
    }

    private func amenityTarget(id: String) -> AmenityTarget? {
        if let amenity = amenities.amenity(id: id) { return .osm(amenity) }
        if let place = konbini.place(id: id) { return .konbini(place) }
        if let target = amenityDetail, target.id == id { return target }
        return nil
    }

    /// The place whose details are open, else the one a walk leads to.
    private func amenityHighlightId() -> String? {
        if let open = amenityDetail?.id { return open }
        if let walk = mapWalk { return walk.targetId }
        return nil
    }

    /// A place opens its details; a cluster zooms in on its places.
    private func tappedAmenity(_ item: AmenityMarkerItem) {
        if item.count == 1, let id = item.memberIds.first {
            amenityDetail = amenityTarget(id: id)
            return
        }
        let coordinates = item.memberIds.compactMap { amenityTarget(id: $0)?.coordinate.cl }
        if let rect = MapFraming.rect(coordinates, size: layout.band, topInset: 0, bottomInset: 0, minimumMeters: 150) {
            userMovedMap = true
            followingHere = false
            withAnimation(.easeInOut(duration: 0.5)) { camera = .rect(rect) }
        }
    }

    /// The five closest public toilets to where you are (else to the middle of the map), and the
    /// three closest konbini when that chip is on.
    private func nearestAmenities() -> (toilets: [Amenities.Nearby<Amenity>], konbini: [Amenities.Nearby<KonbiniPlace>], fromMapCentre: Bool) {
        let here = tracker.location?.coordinate ?? (location.isAuthorized ? location.location?.coordinate : nil)
        let centre = here ?? visibleRegion?.center ?? CLLocationCoordinate2D(latitude: 35.6905, longitude: 139.7003)
        let point = JourneyCoordinate(centre)
        let toilets = Amenities.nearest(Amenities.filter(amenities.amenities, kinds: [.toilet]), to: point, limit: 5)
        let shops = amenities.kinds.contains(.konbini) ? Amenities.nearest(konbini.places, to: point, limit: 3) : []
        return (toilets, shops, here == nil)
    }

    /// Draws Apple's walking route from where you are to a toilet, bin or konbini (and opens AR on it).
    private func walk(toAmenity target: AmenityTarget, inAR: Bool = false) {
        guard let here = tracker.location?.coordinate ?? location.location?.coordinate else { return }
        let walk = MapWalk(amenity: target, from: here)
        selectedId = nil
        detailId = nil
        routes.clearLive(MapWalk.legId)
        withAnimation { mapWalk = walk }
        Task {
            await routes.recompute(walk.leg, from: here)
            if inAR { showWalkAR = true }
        }
    }

    // MARK: Camera

    /// Frames the picked step, else a walk to a place, else the active step (a walk follows
    /// you with your heading; a ride shows its line). With nothing picked or under way it is the
    /// general map: it follows where you are at neighbourhood zoom, with the day's places pinned;
    /// without location permission, or on another day the person moved to, it frames the day.
    /// `force: false` (new geometry, a size or permission change) leaves a map the person has
    /// moved by hand alone, and leaves the map following you when it already does.
    private func refit(context: DayContext, active: DayStep?, animated: Bool = true, in frame: MapLayout? = nil,
                       force: Bool = true) {
        let layout = frame ?? self.layout
        guard layout.size.width > 0, layout.size.height > 0 else { return }
        // MapKit marks positions it writes back as `positionedByUser` even when it only applied a
        // fallback, so a pan or pinch is tracked by hand (`userMovedMap`).
        if !force && userMovedMap { return }
        userMovedMap = false
        let wasFollowing = followingHere
        followingHere = false
        let trip = context.trip
        var position: MapCameraPosition?
        // A step the person picked (in the list or on Days) comes first, then the active one.
        if let id = selectedId, let step = context.step(id: id),
           let rect = MapFraming.rect(StepGeometry.coordinates(step, trip: trip, routes: routes, resolver: resolver),
                                      size: layout.band, topInset: 0, bottomInset: 0) {
            position = .rect(rect)
        } else if let walk = mapWalk {
            var coordinates = JourneyGeometry.geometry(for: walk.leg, routes: routes).drawable
            coordinates.append(walk.destination.coordinate)
            position = MapFraming.rect(coordinates, size: layout.band, topInset: 0, bottomInset: 0, minimumMeters: 250)
                .map { .rect($0) }
        } else if let active {
            let coordinates = StepGeometry.coordinates(active, trip: trip, routes: routes, resolver: resolver)
            let rect = MapFraming.rect(coordinates, size: layout.band, topInset: 0, bottomInset: 0)
            if let leg = active.leg, leg.kind == .walk,
               let here = tracker.location?.coordinate ?? location.location?.coordinate,
               let follow = walkCamera(leg, at: here) {
                position = follow
            } else if let rect {
                position = .rect(rect)
            }
        }
        if position == nil {
            let overview = dayOverview(context, in: layout)
            if location.isAuthorized, context.day.id == Self.today(in: trip, now: context.now).id {
                if !force && wasFollowing {
                    followingHere = true
                    return
                }
                follow(fallback: overview, animated: animated)
                return
            }
            position = overview
        }
        guard let position else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.6)) { camera = position }
        } else {
            camera = position
        }
    }

    /// The whole day with where you are (today, or a day with nothing to show).
    private func dayOverview(_ context: DayContext, in frame: MapLayout? = nil) -> MapCameraPosition {
        let layout = frame ?? self.layout
        var coordinates = StepGeometry.all(context, routes: routes, resolver: resolver)
        if context.isToday || coordinates.isEmpty, let here = location.location?.coordinate { coordinates.append(here) }
        return MapFraming.rect(coordinates, size: layout.band, topInset: 0, bottomInset: 0)
            .map { .rect($0) } ?? .userLocation(fallback: .automatic)
    }

    /// What the general map shows around the person: a neighbourhood, about 2.4 km each way
    /// (a region, not a camera distance: the realistic-elevation map's narrow field of view makes
    /// a 3.5 km camera distance show only about 600 m).
    static let neighbourhoodMeters: CLLocationDistance = 2_400

    /// The general map: centred on where the person is at neighbourhood zoom, north up so the day's
    /// pins stay where they are expected, and kept centred as they move (`followingHere`, see the
    /// live-updates task). MapKit's own `.userLocation` following is not used: it always zooms to
    /// street level. With no position yet, `fallback` (the day) shows until the first one arrives.
    private func follow(fallback: MapCameraPosition, animated: Bool = true) {
        userMovedMap = false
        guard let here = tracker.location?.coordinate ?? location.location?.coordinate else {
            followingHere = false
            camera = fallback
            return
        }
        followingHere = true
        centre(on: here, animated: animated)
    }

    private func centre(on here: CLLocationCoordinate2D, animated: Bool) {
        let region = MKCoordinateRegion(center: here, latitudinalMeters: Self.neighbourhoodMeters,
                                        longitudinalMeters: Self.neighbourhoodMeters)
        let position = MapCameraPosition.region(region)
        followedCentre = here
        // Until MapKit reports the region it settled on, the map layers use this one.
        if visibleRegion == nil || visibleRegion!.span.latitudeDelta > 2 { visibleRegion = region }
        if animated {
            withAnimation(.easeInOut(duration: 0.6)) { camera = position }
        } else {
            camera = position
        }
    }

    /// While the general map follows: a new position more than 30 m from the centre moves it.
    private func followed(to here: CLLocationCoordinate2D) {
        guard followingHere, !userMovedMap else { return }
        if let last = followedCentre,
           JourneyCoordinate(last).distance(to: JourneyCoordinate(here)) < 30 { return }
        centre(on: here, animated: true)
    }

    /// Following you on an active walk, looking along the route; nil when you are not near it.
    private func walkCamera(_ leg: JourneyLeg, at here: CLLocationCoordinate2D) -> MapCameraPosition? {
        guard let route = Guidance.walkRoute(leg, routes: routes) else { return nil }
        let progress = WalkGuidance.progress(at: JourneyCoordinate(here), route: route.points, steps: route.steps)
        guard !WalkGuidance.isFarAway(progress) else { return nil }
        let heading = Guidance.heading(along: route, from: here) ?? 0
        return .camera(MapCamera(centerCoordinate: here, distance: 650, heading: heading, pitch: 45))
    }

    private func considerRecompute(leg: JourneyLeg, at here: CLLocation) {
        guard let route = routes.shownRoute(for: leg), Date().timeIntervalSince(lastRecompute) > 15 else { return }
        let progress = WalkGuidance.progress(at: JourneyCoordinate(here.coordinate), route: route.points, steps: route.steps)
        guard WalkGuidance.shouldRecalculate(progress) else { return }
        lastRecompute = Date()
        Task { await routes.recompute(leg, from: here.coordinate) }
    }
}

/// The map's size and the parts of it covered by the banner and the sheet.
/// Shown over the map while places are looked up: shimmering pins where the places will appear.
struct FindingPlacesChip: View {
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: -6) {
                ForEach(0..<3, id: \.self) { _ in
                    Image(systemName: "mappin.circle.fill").font(.system(size: 20)).foregroundStyle(Color.tvRaised)
                }
            }
            .skeleton()
            VStack(alignment: .leading, spacing: 3) {
                Text("Finding places").font(.system(.caption).weight(.semibold)).foregroundStyle(Color.tvText)
                SkeletonBar(width: 70, height: 6, radius: 3).skeleton()
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(Color.tvPage.opacity(0.92), in: Capsule())
        .overlay { Capsule().strokeBorder(Color.tvBorder, lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finding places on the map")
    }
}

struct MapLayout: Equatable {
    var size: CGSize = CGSize(width: 390, height: 844)
    var top: CGFloat = 100
    var bottom: CGFloat = 400

    /// The part of the map between the banner and the sheet (the map's safe area).
    var band: CGSize { CGSize(width: max(size.width - 32, 1), height: max(size.height - top - bottom, 120)) }
}

struct OfferedStep: Equatable {
    var stepId: String
    var dayId: String
    var title: String
}

// MARK: - The map

/// The day drawn on the map: rides in their line colour, walks dotted, stations where you board
/// and get off, the places the day leads to, and you.
struct JourneyMap: View {
    @Environment(WalkingRoutes.self) private var routes
    @Environment(PlaceResolver.self) private var resolver
    let context: DayContext
    /// The active (or picked) step: its line is drawn on top and thicker.
    let focusId: String?
    /// While a step is active the rest of the day is dimmed.
    let dimOthers: Bool
    @Binding var camera: MapCameraPosition
    /// A walk outside the day's steps (to a toilet, bin or konbini), drawn like a picked walk.
    var extraWalk: [CLLocationCoordinate2D] = []
    /// The toilets, bins and konbini layer: single places and clusters, and the one whose details are open.
    var amenityMarkers: [AmenityMarkerItem] = []
    var highlightedAmenityId: String?
    var onAmenityTap: (AmenityMarkerItem) -> Void = { _ in }
    /// The food layer's places, and the one whose details are open.
    var foodClusters: [FoodClustering.Cluster] = []
    var highlightedFoodId: String?
    var onFoodTap: (FoodClustering.Cluster) -> Void = { _ in }
    /// The region on screen after each move of the map.
    var onRegion: (MKCoordinateRegion) -> Void = { _ in }
    /// The person dragged or pinched the map.
    var onUserGesture: () -> Void = {}

    var body: some View {
        let lines = self.lines
        let stations = self.stations
        let places = self.places
        Map(position: $camera) {
            ForEach(amenityMarkers) { item in
                Annotation("", coordinate: item.coordinate, anchor: .center) {
                    Button { onAmenityTap(item) } label: {
                        AmenityMarker(kinds: item.kinds, count: item.count, highlighted: item.id == highlightedAmenityId)
                            // The pin is small; the tap target is 44 pt.
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.amenityLabel(item))
                }
                .annotationTitles(.hidden)
            }
            ForEach(foodClusters) { cluster in
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: cluster.lat, longitude: cluster.lon), anchor: .center) {
                    Button { onFoodTap(cluster) } label: {
                        if cluster.count > 1 {
                            FoodClusterBadge(count: cluster.count)
                        } else {
                            FoodMarker(highlighted: cluster.id == highlightedFoodId)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(cluster.count > 1 ? "\(cluster.count) places to eat" : "Place to eat")
                }
                .annotationTitles(.hidden)
            }
            if extraWalk.count >= 2 {
                MapPolyline(coordinates: extraWalk)
                    .stroke(Color.tvAccentText, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round, dash: [0.5, 10]))
            }
            ForEach(lines) { line in
                if line.casing {
                    MapPolyline(coordinates: line.coordinates)
                        .stroke(Color.black.opacity(line.opacity * 0.55),
                                style: StrokeStyle(lineWidth: line.width + 3, lineCap: .round, lineJoin: .round))
                }
                MapPolyline(coordinates: line.coordinates)
                    .stroke(line.color.opacity(line.opacity),
                            style: StrokeStyle(lineWidth: line.width, lineCap: .round, lineJoin: .round, dash: line.dash))
            }
            ForEach(stations) { station in
                Annotation(station.name, coordinate: station.coordinate, anchor: .center) {
                    Circle().fill(Color.white).frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(station.color, lineWidth: 4))
                        .opacity(station.opacity)
                }
            }
            ForEach(places) { place in
                Marker(place.name, systemImage: place.symbol, coordinate: place.coordinate)
                    .tint(place.tint)
            }
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .including([.publicTransport, .airport])))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { onRegion($0.region) }
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in onUserGesture() })
        .simultaneousGesture(MagnifyGesture().onChanged { _ in onUserGesture() })
    }

    private static func amenityLabel(_ item: AmenityMarkerItem) -> String {
        if item.count > 1 { return "\(item.count) toilets, bins and konbini" }
        switch item.kind {
        case .toilet?: return "Public toilet"
        case .bin?: return "Bin"
        case .konbini?: return "Konbini"
        case nil: return "Toilet or bin"
        }
    }

    struct Line: Identifiable {
        var id: String
        var coordinates: [CLLocationCoordinate2D]
        var color: Color
        var width: CGFloat
        var dash: [CGFloat] = []
        var opacity: Double = 1
        var casing = false
    }

    struct Station: Identifiable {
        var id: String
        var name: String
        var coordinate: CLLocationCoordinate2D
        var color: Color
        var opacity: Double
    }

    struct PlaceMark: Identifiable {
        var id: String
        var name: String
        var symbol: String
        var coordinate: CLLocationCoordinate2D
        var tint: Color
    }

    private func isFocused(_ step: DayStep) -> Bool { step.id == focusId }

    private func opacity(_ step: DayStep) -> Double {
        if isFocused(step) { return 1 }
        if dimOthers { return 0.3 }
        return step.status(in: context.trip) == .done ? 0.45 : 1
    }

    /// Unfocused lines first, the focused one last (on top).
    private var lines: [Line] {
        var result: [Line] = []
        for step in context.steps {
            guard let leg = step.leg else { continue }
            let geometry = JourneyGeometry.geometry(for: leg, routes: routes)
            let coordinates = geometry.drawable
            guard coordinates.count >= 2 else { continue }
            let focused = isFocused(step)
            switch leg.kind {
            case .ride:
                result.append(Line(id: leg.id, coordinates: coordinates, color: Color(hexString: leg.lineColor) ?? .tvAccent,
                                   width: focused ? 8 : 6, opacity: opacity(step), casing: true))
            case .walk:
                result.append(Line(id: leg.id, coordinates: coordinates, color: focused ? .tvAccentText : .white,
                                   width: focused ? 6 : 4.5, dash: [0.5, focused ? 10 : 9], opacity: opacity(step)))
            default:
                result.append(Line(id: leg.id, coordinates: coordinates, color: .tvSecondary, width: 3,
                                   dash: [6, 6], opacity: opacity(step)))
            }
        }
        return result.sorted { a, b in (a.id == focusId ? 1 : 0) < (b.id == focusId ? 1 : 0) }
    }

    /// Where each ride boards and where you get off.
    private var stations: [Station] {
        var result: [Station] = []
        for step in context.steps {
            guard let leg = step.leg, leg.kind == .ride else { continue }
            let color = Color(hexString: leg.lineColor) ?? .tvAccent
            for (end, stop) in [("from", leg.from), ("to", leg.to)] {
                guard let stop, let c = stop.clCoordinate else { continue }
                result.append(Station(id: leg.id + end, name: stop.name, coordinate: c, color: color, opacity: opacity(step)))
            }
        }
        return result
    }

    /// The landing airport, the places journeys lead to and the day's other places.
    private var places: [PlaceMark] {
        var result: [PlaceMark] = []
        var seen: Set<String> = []
        for step in context.steps {
            switch step.kind {
            case .landing:
                if let c = StepGeometry.landingCoordinate(step, trip: context.trip, resolver: resolver) {
                    let name: String = {
                        if let id = step.entry?.landingBookingId, case .flight(let f)? = context.trip.bookings[id]?.details { return f.to.label }
                        return "Airport"
                    }()
                    result.append(PlaceMark(id: step.id, name: name, symbol: "airplane", coordinate: c, tint: .tvAccent))
                }
            case .item, .arrival:
                guard let entry = step.entry, let place = context.trip.destinationPlace(of: entry.item),
                      let lat = place.lat, let lon = place.lon, !seen.contains(place.id) else { continue }
                seen.insert(place.id)
                let name: String = {
                    if case .stay(let stay)? = context.trip.booking(for: entry.item)?.details { return stay.name }
                    return place.name
                }()
                result.append(PlaceMark(
                    id: step.id, name: name, symbol: StepText.symbol(step, in: context.trip),
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                    tint: step.status(in: context.trip) == .done ? .tvSecondary : (step.kind == .arrival ? .tvGreen.opacity(0.9) : .tvWarning)))
            default:
                continue
            }
        }
        return result
    }
}
