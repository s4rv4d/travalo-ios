import SwiftUI
import TripCore

// "Check this route": the small amber badge on a step or journey, the panel it opens, and the
// findings listed in a step's details. Findings come from TripCore's `RouteCheck`, stored with
// the journey; nothing here works anything out.

/// The amber badge. Shows nothing when the journey has no undismissed warning for what it covers:
/// one step (`legId`), or the whole journey (`legId` nil: every step's findings too).
struct RouteCheckBadge: View {
    @Environment(TripStore.self) private var store
    let itemId: String
    var legId: String?
    /// Opens the step to change it (the panel's "Edit this step").
    var onEdit: () -> Void = {}

    @State private var showing = false

    private var warnings: [RouteFinding] {
        guard let check = store.trip?.journeys[itemId]?.check else { return [] }
        return legId.map { check.activeWarnings(forLeg: $0) } ?? check.activeWarnings
    }

    var body: some View {
        if !warnings.isEmpty {
            Button { showing = true } label: {
                Label("Check this route", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.caption2).weight(.bold))
                    .foregroundStyle(Color.tvAmber)
                    .padding(.vertical, 4).padding(.horizontal, 8)
                    .background(Color.tvAmber.opacity(0.16), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.tvAmber.opacity(0.5), lineWidth: 1))
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Check this route")
            .accessibilityHint(warnings.count == 1 ? "One thing to look at" : "\(warnings.count) things to look at")
            .sheet(isPresented: $showing) {
                RouteCheckPanel(itemId: itemId, legId: legId, onEdit: onEdit)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

/// The findings in plain words, with what to do about them.
struct RouteCheckPanel: View {
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var coordinator
    @Environment(PlaceResolver.self) private var resolver
    @Environment(\.dismiss) private var dismiss
    let itemId: String
    var legId: String?
    let onEdit: () -> Void

    @State private var confirmReplan = false
    @State private var replanning = false
    @State private var pinPlace: Place?

    private var journey: Journey? { store.trip?.journeys[itemId] }

    /// The place whose pin a finding doubts ("Check this pin"): the destination, else the start.
    private var doubtedPlace: Place? {
        guard let journey, let trip = store.trip,
              findings.contains(where: { RouteFindingCode.pinCodes.contains($0.code) }) else { return nil }
        let start = findings.contains { RouteFindingCode.pinCodes.contains($0.code) && $0.message.contains("The start ") }
        let stop = start ? journey.origin : journey.destination
        return stop.placeId.flatMap { trip.places[$0] }
    }

    private var findings: [RouteFinding] {
        guard let check = journey?.check else { return [] }
        return legId.map { check.activeWarnings(forLeg: $0) } ?? check.activeWarnings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.tvAmber)
                    Text("Check this route").font(.tvTitle).foregroundStyle(Color.tvText)
                }
                Text("This may be wrong. Transit data is not perfect, so have a look before you set out.")
                    .tvSecondaryText()
                ForEach(findings) { finding in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(finding.message).font(.tvBody).foregroundStyle(Color.tvText).multilineTextAlignment(.leading)
                        Text(finding.fix).font(.tvCaption).foregroundStyle(Color.tvAmber).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 12)
                }
                if journey?.check?.retriedNoRoute == true {
                    Text("Transitous was asked twice, the second time with longer walking limits.").tvSecondaryText()
                }
                VStack(spacing: 8) {
                    if let place = doubtedPlace {
                        Button { pinPlace = place } label: {
                            Label("Check the pin", systemImage: "mappin.and.ellipse").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.tvPrimary)
                        .accessibilityHint("Move the pin to the exact spot, or say it is right")
                    }
                    Button { compareInAppleMaps() } label: {
                        Label("Compare in Apple Maps", systemImage: "map").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.tvPrimary)
                    HStack(spacing: 8) {
                        Button { replan() } label: {
                            Label(replanning ? "Planning…" : "Re-plan", systemImage: "arrow.triangle.2.circlepath")
                                .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.tvSecondary).disabled(replanning)
                        Button {
                            dismiss()
                            onEdit()
                        } label: {
                            Label("Edit this step", systemImage: "pencil").lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.tvSecondary)
                    }
                    Button("Looks right") {
                        store.dismissJourneyCheck(ofItem: itemId)
                        dismiss()
                    }
                    .font(.system(.subheadline).weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityHint("Hides this badge until the journey is planned again")
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .background(Color.tvPage)
        .sheet(item: $pinPlace) { PinEditorSheet(place: $0) }
        .confirmationDialog("Plan this journey again?", isPresented: $confirmReplan, titleVisibility: .visible) {
            Button("Plan again", role: .destructive) { startReplan() }
        } message: {
            Text("Your changes to the steps of this journey are replaced by a new suggestion.")
        }
    }

    /// Apple Maps by public transport for the same trip, start to end.
    private func compareInAppleMaps() {
        guard let journey, let to = journey.destination.clCoordinate else { return }
        Directions.openAppleMaps(from: journey.origin.clCoordinate, fromName: journey.origin.name, to: to,
                                 toName: journey.destination.name, mode: .transit)
    }

    private func replan() {
        if journey?.hasOwnerLegs == true { confirmReplan = true } else { startReplan() }
    }

    private func startReplan() {
        replanning = true
        Task {
            await coordinator.replan(itemId, store: store, resolver: resolver)
            replanning = false
            dismiss()
        }
    }
}

/// What the check found about one step or the whole route, listed in the step's details:
/// warnings and notes alike, in plain words.
struct RouteCheckFindingsList: View {
    @Environment(TripStore.self) private var store
    let itemId: String
    /// A step's id, or nil for the findings about the journey as a whole.
    var legId: String?

    private var findings: [RouteFinding] {
        guard let check = store.trip?.journeys[itemId]?.check else { return [] }
        return check.findings.filter { $0.legId == legId }
    }

    var body: some View {
        if !findings.isEmpty {
            let warns = findings.contains(where: \.isWarning)
            SettingsCard(icon: warns ? "exclamationmark.triangle.fill" : "info.circle",
                         title: legId == nil ? "About this route" : "Worth knowing",
                         tint: warns ? .tvAmber : .tvAccentText) {
                ForEach(findings) { finding in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: finding.isWarning ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle(finding.isWarning ? Color.tvAmber : Color.tvAccentText)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finding.message).font(.tvBody).foregroundStyle(Color.tvText).multilineTextAlignment(.leading)
                            Text(finding.fix).font(.tvCaption).foregroundStyle(Color.tvSecondary).multilineTextAlignment(.leading)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
