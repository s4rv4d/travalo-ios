import SwiftUI
import TripCore

/// "Stations on the map" on a ride's Confirm card: the boarding and arrival stations as the map
/// found them (`TrainStationLookup`), each with "Change" to pick another from the station list.
/// What is shown here is stored on the station places when the booking is added, so the journey
/// to the train leads to the right station from the start. A station not found stays unpinned
/// and is looked up again later; it is never put at the city centre.
struct DraftStationSection: View {
    @Bindable var session: ImportSession
    @Bindable var draft: DraftBooking
    @State private var finding: Set<String> = []
    @State private var choice: StationChoice?

    private var ends: [(key: String, caption: String)] {
        [("from", "Board at"), ("to", "Get off at")].filter { !draft.text($0.0).isEmpty }
    }

    private var lookupKey: String {
        [draft.text("from"), draft.text("to"), draft.text("depart"), draft.text("arrive")].joined(separator: "|")
    }

    var body: some View {
        if !ends.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Stations on the map").tvOverline()
                VStack(spacing: 0) {
                    ForEach(Array(ends.enumerated()), id: \.element.key) { index, end in
                        if index > 0 { Divider().overlay(Color.tvBorder) }
                        row(end.key, caption: end.caption)
                    }
                }
                Text("The journey before the train goes to the boarding station; the one after it starts where you get off.")
                    .tvSecondaryText().fixedSize(horizontal: false, vertical: true)
            }
            .task(id: lookupKey) { await lookUp() }
            .sheet(item: $choice) { StationChooserSheet(choice: $0) }
        }
    }

    private func row(_ key: String, caption: String) -> some View {
        let printed = draft.text(key)
        let match = draft.stationMatches[key]
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "tram.fill").font(.footnote).foregroundStyle(Color.tvKindTransit).frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(caption).tvOverline()
                if let match {
                    Text(match.name).font(.tvBody).foregroundStyle(Color.tvText)
                    if TrainStations.key(match.name) != TrainStations.key(printed) || match.pickedByPerson == true {
                        Text(match.pickedByPerson == true ? "Picked by you · ticket says \(printed)" : "Ticket says \(printed)")
                            .tvSecondaryText()
                    }
                } else if finding.contains(key) || draft.stationLookupNames[key] != printed {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Finding \(printed)…").tvSecondaryText() }
                } else {
                    Text(printed).font(.tvBody).foregroundStyle(Color.tvText)
                    Label("Not found on the map. Pick it, or it is looked up again later.", systemImage: "mappin.slash")
                        .font(.tvCaption).foregroundStyle(Color.tvWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button(match == nil ? "Pick" : "Change") { open(key, caption: caption) }
                .buttonStyle(.tvSecondaryCompact)
                .frame(minHeight: 44)
                .accessibilityLabel("\(match == nil ? "Pick" : "Change") the station to \(caption.lowercased()) \(printed)")
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private func open(_ key: String, caption: String) {
        let match = draft.stationMatches[key]
        let current = match.map { JourneyStop(name: $0.name, lat: $0.latitude, lon: $0.longitude, isStation: true) }
        let anchor = match.map { JourneyCoordinate(lat: $0.latitude, lon: $0.longitude) }
            ?? session.stationAnchors(on: date(for: key)).first
            ?? TrainStations.pin(for: draft.text(key))?.coordinate
        choice = StationChoice(
            rideStation: key, title: key == "from" ? "Boarding station" : "Arrival station", current: current, anchor: anchor,
            query: TrainStations.searchName(draft.text(key))) { stop in
                guard let picked = TrainStationLookup.match(for: stop, query: draft.text(key)) else { return }
                draft.stationMatches[key] = picked
                draft.stationsPickedByPerson.insert(key)
                draft.stationLookupNames[key] = draft.text(key)
            }
    }

    private func date(for key: String) -> CalendarDate? {
        let text = key == "to" ? (draft.text("arrive").nonEmpty ?? draft.text("depart")) : draft.text("depart")
        return DraftTime.parse(text)?.date
    }

    /// Finds each station that is not found yet for its current name (after typing settles).
    private func lookUp() async {
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        for end in ends {
            let name = draft.text(end.key)
            // Done for this name (found, not found, or picked by the person).
            guard draft.stationLookupNames[end.key] != name else { continue }
            // A changed name voids the person's earlier pick for the old one.
            draft.stationsPickedByPerson.remove(end.key)
            finding.insert(end.key)
            let match = await TrainStationLookup.find(name, near: session.stationAnchors(on: date(for: end.key)))
            finding.remove(end.key)
            guard !Task.isCancelled, draft.text(end.key) == name, !draft.stationsPickedByPerson.contains(end.key) else { continue }
            draft.stationMatches[end.key] = match
            draft.stationLookupNames[end.key] = name
        }
    }
}
