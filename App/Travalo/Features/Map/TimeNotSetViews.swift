import SwiftUI
import TripCore

// Plans with a day but no time yet (a train booked later): on the step list they show an amber
// "Time not set" pill instead of a time and a dashed node, and the pill opens an editor for the
// time and its zone. Saving goes through the Edits overlay (`Edits.setTime(ofUntimedPlan:)`),
// so it syncs and survives pack refreshes; the plan is then an ordinary timed step.

/// The amber "Time not set" pill. Tapping it opens the time editor.
struct TimeNotSetPill: View {
    let itemId: String
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "clock.badge.questionmark").imageScale(.small)
                Text("Time not set")
                Text("· Set time").foregroundStyle(Color.tvAmber.opacity(0.8))
            }
            .font(.system(.caption).weight(.semibold))
            .foregroundStyle(Color.tvAmber)
            .padding(.vertical, 5).padding(.horizontal, 10)
            .background(Color.tvAmber.opacity(0.14), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.tvAmber.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Time not set")
        .accessibilityHint("Opens an editor to set the time and time zone")
        .sheet(isPresented: $editing) { SetPlanTimeSheet(itemId: itemId) }
    }
}

/// The timeline node of a plan whose time is not set: dashed amber ring around the kind symbol.
struct TimeNotSetNode: View {
    let symbol: String

    var body: some View {
        ZStack {
            Circle().fill(Color.tvCard)
            Circle().strokeBorder(Color.tvAmber, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.tvAmber)
        }
        .frame(width: 32, height: 32)
    }
}

/// Sets the time and time zone of a plan whose time is not set. The date is the plan's day.
struct SetPlanTimeSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemId: String

    @State private var text = ""
    @State private var zone = ""
    @State private var loaded = false
    @State private var problem: String?

    var body: some View {
        FormSheet(title: "Set the time", confirmDisabled: DraftTime.parse(text)?.hour == nil || zone.isEmpty, onConfirm: save) {
            if let trip = store.trip, let item = trip.items[itemId] {
                let day = trip.day(containing: itemId)
                FormContextHeader(symbol: item.kind.symbol, tint: item.kind.tint, title: item.title,
                                  subtitle: day.map { $0.date.displayText + ($0.city.isEmpty ? "" : ", " + $0.city) })
                SettingsCard(icon: "clock", title: item.kind == .transport || item.kind == .flight ? "Departs" : "Starts") {
                    WallClockPicker(label: "Starts", text: $text, required: true, defaultDay: day?.date, defaultTime: (12, 0))
                    ZonePickerRow(title: "Time zone", zone: $zone)
                    FormNote(symbol: "info.circle", text: footer(for: item, in: trip))
                }
                if let problem { FormProblem(text: problem) }
            } else {
                Text("This plan no longer exists.").tvSecondaryText()
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear(perform: load)
    }

    private func footer(for item: PlanItem, in trip: EffectiveTrip) -> String {
        if trip.booking(for: item) != nil {
            return "The booking gets this time too. After that it is a timed step with its reminders."
        }
        return "After that it is a timed step with its reminders."
    }

    private func load() {
        guard !loaded, let trip = store.trip, let item = trip.items[itemId] else { return }
        loaded = true
        let day = trip.day(containing: itemId)
        if let date = day?.date { text = DraftTime.format(date: date, hour: 12, minute: 0) }
        zone = Self.defaultZone(for: item, in: trip) ?? day?.zone ?? TimeZone.current.identifier
    }

    /// Where the plan starts from: its booking's departure place, else its own place.
    static func defaultZone(for item: PlanItem, in trip: EffectiveTrip) -> String? {
        if case .transport(let transport)? = trip.booking(for: item)?.details,
           let from = transport.fromPlaceId.flatMap({ trip.places[$0] }) {
            return from.zone
        }
        return trip.place(for: item)?.zone
    }

    private func save() {
        guard let parsed = DraftTime.parse(text), let hour = parsed.hour, let minute = parsed.minute,
              let start = LocalTime(day: parsed.date, hour: hour, minute: minute, zone: zone) else {
            problem = "Choose a time and a time zone."
            return
        }
        if store.setTime(ofUntimedPlan: itemId, start: start) {
            dismiss()
        } else {
            problem = store.lastError ?? "The time could not be saved."
        }
    }
}
