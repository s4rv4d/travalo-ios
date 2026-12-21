import SwiftUI
import TripCore

/// The sheet's three heights. It is never dismissed.
enum SheetDetent: Int, CaseIterable, Comparable {
    case small, medium, large

    static func < (a: SheetDetent, b: SheetDetent) -> Bool { a.rawValue < b.rawValue }

    /// The height once the active step is stopped or done. Starting a step shrinks the sheet to
    /// `.small` (the step and the next one) under the guidance banner; with nothing active the
    /// day's whole list comes back, at the height from before the start and at least `.medium`.
    /// A height the person picked while the step ran (anything but `.small`) stays.
    static func afterActiveStep(current: SheetDetent, before: SheetDetent?) -> SheetDetent {
        guard current == .small else { return current }
        return max(before ?? .medium, .medium)
    }
}

/// A bottom sheet over the map with three detents, dragged by its header. It sits inside the
/// tab's safe area, so the tab bar stays reachable.
struct BottomSheet<Header: View, Content: View>: View {
    @Binding var detent: SheetDetent
    let heights: [SheetDetent: CGFloat]
    /// The part of the screen under the tab bar: the sheet runs down over it to the bottom edge,
    /// and its content scrolls clear of the floating tab bar.
    var bottomInset: CGFloat = 0
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    @GestureState private var drag: CGFloat = 0

    var body: some View {
        let base = heights[detent] ?? 300
        let low = heights[.small] ?? 150, high = heights[.large] ?? 600
        let height = min(max(base - drag, low - 30), high + 20)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Capsule().fill(Color.tvBorder).frame(width: 40, height: 5)
                    .padding(.top, 8).padding(.bottom, 6)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { cycle() }
                    .accessibilityLabel("Sheet size")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Makes the list taller or shorter")
                header()
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .updating($drag) { value, state, _ in state = value.translation.height }
                    .onEnded { value in settle(from: base - value.translation.height,
                                               velocity: value.predictedEndTranslation.height - value.translation.height) }
            )
            content()
                .safeAreaPadding(.bottom, bottomInset)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
        }
        .frame(height: height + bottomInset, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(Color.tvPage, in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
        .overlay(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                .strokeBorder(Color.tvBorder, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: -2)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: detent)
    }

    private func cycle() {
        detent = detent == .large ? .small : SheetDetent(rawValue: detent.rawValue + 1) ?? .medium
    }

    private func settle(from height: CGFloat, velocity: CGFloat) {
        let target = height - velocity * 0.4
        detent = SheetDetent.allCases.min { abs((heights[$0] ?? 0) - target) < abs((heights[$1] ?? 0) - target) } ?? .medium
    }
}

// MARK: - Header

/// "Sat 21 Nov · Day 4", the time left and arrival for the journey under way, and the day switcher.
struct SheetHeader: View {
    @Environment(TripStore.self) private var store
    @Environment(WalkingRoutes.self) private var routes
    let context: DayContext
    let canGoBack: Bool
    let canGoForward: Bool
    let onDay: (Int) -> Void
    let onToday: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                dayButton(-1, symbol: "chevron.left", enabled: canGoBack, label: "Previous day")
                VStack(alignment: .leading, spacing: 1) {
                    Text(context.title).font(.system(.title3).weight(.bold)).foregroundStyle(Color.tvText)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text(subtitle).font(.tvCaption).foregroundStyle(Color.tvSecondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let onToday {
                    Button("Today", action: onToday)
                        .font(.system(.caption).weight(.semibold))
                        .padding(.vertical, 5).padding(.horizontal, 10)
                        .background(Color.tvAccentSurface, in: Capsule())
                }
                dayButton(1, symbol: "chevron.right", enabled: canGoForward, label: "Next day")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func dayButton(_ delta: Int, symbol: String, enabled: Bool, label: String) -> some View {
        Button { onDay(delta) } label: {
            Image(systemName: symbol).font(.system(.subheadline).weight(.bold))
                .frame(width: 34, height: 34)
                .background(Color.tvRaised, in: Circle())
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }

    /// "1 h 16 min · arrive 13:46 at Airbnb", or what the day holds.
    private var subtitle: String {
        if let (itemId, journey) = context.currentJourney,
           let timing = JourneyRules.timing(
               of: journey.legs, now: context.isToday ? context.now : nil,
               arriveBy: context.plan.entries.first { $0.item.id == itemId }
                   .flatMap { JourneyRules.planTime(for: $0, in: context.trip).arrivalTarget },
               minutes: { $0.kind == .walk ? StepText.walkMinutes($0, routes: routes) : nil }),
           let arrive = LocalTime(instant: timing.arrival, zone: context.day.zone) {
            var text = "\(durationText(minutes: timing.minutes)) · arrive \(arrive.timeText)"
            if let entry = context.plan.entries.first(where: { $0.item.id == itemId }) {
                text += " at " + StepText.destinationName(entry, in: context.trip)
            }
            return text
        }
        let items = context.plan.entries.filter { !$0.isCancelled }
        if items.isEmpty { return context.day.city.isEmpty ? "Nothing planned" : context.day.city.capitalized + " · nothing planned" }
        let city = context.day.city.isEmpty ? "" : context.day.city.capitalized + " · "
        return city + (items.count == 1 ? "1 thing planned" : "\(items.count) things planned")
    }

}

// MARK: - Lists

/// All the day's steps on the line, or the empty day.
struct StepList: View {
    /// A leg scrolls its journey's "Go to" row to the top, so the group reads whole.
    private func scrollTarget(_ id: String) -> String {
        guard let step = context.step(id: id), step.leg != nil, let itemId = step.itemId else { return id }
        return "arrival:" + itemId
    }

    let context: DayContext
    let selectedId: String?
    let expanded: (DayStepGroup) -> Bool
    let onToggle: (DayStepGroup) -> Void
    let onOpen: (DayStep) -> Void
    let onStart: (DayStep) -> Void
    let onAdd: () -> Void
    /// Journeys of this day being planned: their legs show as shimmering placeholder rows.
    var planning = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if planning > 0 {
                    StepRowsSkeleton(rows: min(2 + planning, 4),
                                     title: planning == 1 ? "Planning a journey" : "Planning \(planning) journeys")
                        .padding(.top, 4).padding(.bottom, 8)
                }
                if context.steps.isEmpty && planning == 0 {
                    EmptyDaySteps(onAdd: onAdd)
                } else if !context.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        StepRail(groups: DaySteps.groups(context.steps), context: context, selectedId: selectedId,
                                 expanded: expanded, onToggle: onToggle, onOpen: onOpen, onStart: onStart)
                        if context.steps.contains(where: { $0.leg?.source == .router }) {
                            TransitAttribution().padding(.leading, StepGrid.topContent).padding(.top, 16)
                        }
                        Button(action: onAdd) {
                            Label("Add something", systemImage: "plus").font(.system(.footnote).weight(.semibold))
                                .frame(minHeight: 44)
                        }
                        .padding(.leading, StepGrid.topContent).padding(.top, 8)
                    }
                    .padding(.bottom, 24)
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: selectedId) { _, id in
                if let id { withAnimation { proxy.scrollTo(scrollTarget(id), anchor: .top) } }
            }
            .onAppear {
                if let id = selectedId { proxy.scrollTo(scrollTarget(id), anchor: .top) }
            }
        }
    }
}

/// The small sheet. Under way: the active step and the one after it. Otherwise up to four
/// upcoming rows from the step last under way (when not done), else the day's first: a journey
/// is one row for the item it leads to, with its legs on one line under it.
struct CompactSteps: View {
    @Environment(WalkingRoutes.self) private var routes
    let context: DayContext
    let activeId: String?
    /// The step that was active last (stopped or finished), so the list stays at that point.
    var lastActiveId: String?
    let onOpen: (DayStep) -> Void
    let onStart: (DayStep) -> Void
    var planning = 0

    var body: some View {
        let anchor = activeId ?? lastActiveId
        let shown: [UpNextRow] = activeId != nil
            ? DaySteps.upNext(in: context.steps, trip: context.trip, anchorId: anchor).map { UpNextRow(step: $0) }
            : DaySteps.upNextRows(
                in: context.steps, trip: context.trip, anchorId: anchor,
                now: context.isToday ? context.now : nil,
                minutes: { $0.kind == .walk ? StepText.walkMinutes($0, routes: routes) : nil })
        if planning > 0 && activeId == nil {
            StepRowsSkeleton(rows: 2, title: planning == 1 ? "Planning a journey" : "Planning \(planning) journeys")
                .padding(.top, 2)
        } else if shown.isEmpty {
            Text(context.steps.isEmpty ? "Nothing planned this day." : "Every step of this day is done.")
                .tvSecondaryText().padding(.horizontal, 16).padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView {
                StepRail(groups: shown.map { DayStepGroup(parent: $0.step) }, context: context, selectedId: nil,
                         folded: Dictionary(shown.filter { !$0.legs.isEmpty }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                         onOpen: onOpen, onStart: onStart)
                    .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
        }
    }
}

struct EmptyDaySteps: View {
    let onAdd: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "sun.max").font(.system(size: 34)).foregroundStyle(Color.tvAccentText).accessibilityHidden(true)
            Text("Nothing planned this day").font(.tvHeadline).foregroundStyle(Color.tvText)
            Text("Add a plan, a meal or a note and it shows up here and on the map.")
                .tvSecondaryText().multilineTextAlignment(.center)
            Button("Add something", action: onAdd).buttonStyle(.tvPrimary).padding(.horizontal, 40).padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
