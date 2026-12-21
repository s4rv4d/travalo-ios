import SwiftUI
import TripCore

// A booked ride's own details, shown on its booking and on its step: the train, car, seat and
// platform (the person adds the platform from the departure board), "Collect tickets first" when
// the voucher has to be exchanged, and the boarding and arrival stations with "Change".

struct RideDetailsCard: View {
    @Environment(TripStore.self) private var store
    @Environment(JourneyCoordinator.self) private var coordinator
    @Environment(PlaceResolver.self) private var resolver
    let bookingId: String

    @State private var editingPlatform = false
    @State private var platformText = ""
    @State private var choice: StationChoice?
    @State private var editingTicket = false

    var body: some View {
        if let trip = store.trip, let booking = trip.bookings[bookingId], case .transport(let ride) = booking.details {
            content(ride, booking: booking, trip: trip)
                .sheet(item: $choice) { StationChooserSheet(choice: $0) }
                .sheet(isPresented: $editingTicket) { BookingReviewSheet(bookingId: bookingId, ticket: true) }
                .alert("Platform", isPresented: $editingPlatform) {
                    TextField("For example 9", text: $platformText)
                        .textInputAutocapitalization(.characters)
                    Button("Save") { store.setRidePlatform(platformText, ofBooking: bookingId) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Tickets rarely print it. Add it from the departure board at the station.")
                }
        }
    }

    private func content(_ ride: TransportDetails, booking: Booking, trip: EffectiveTrip) -> some View {
        let canEdit = trip.ownerBookingIds.contains(booking.id)
        return SettingsCard(icon: ride.mode.symbol, title: ride.isRail ? "Train" : "Ride", tint: .tvKindTransit) {
            if booking.isPlannedRide, canEdit { plannedCallout() }
            if ride.collectTickets { collectCallout(ride) }
            let facts: [(String, String)] = [
                ("Train", ride.trainNumber), ("Car", ride.car), ("Seat", ride.seat),
            ].compactMap { label, value in value?.nonEmpty.map { (label, $0) } }
            if !facts.isEmpty {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(facts, id: \.0) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.0).tvOverline()
                            Text(fact.1).font(.tvHeadline).foregroundStyle(Color.tvText).textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Spacer(minLength: 0)
                }
            }
            platformRow(ride, canEdit: canEdit)
            SettingsDivider()
            stationRow("Board at", placeId: ride.fromPlaceId, key: "from", trip: trip)
            SettingsDivider()
            stationRow("Get off at", placeId: ride.toPlaceId, key: "to", trip: trip)
            if canEdit, !booking.isPlannedRide {
                SettingsDivider()
                Button("Edit ticket details") { editingTicket = true }
                    .buttonStyle(.tvSecondaryCompact)
                    .frame(minHeight: 44)
            }
        }
    }

    /// A train planned but not bought yet: "Add ticket details" once it is.
    private func plannedCallout() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Not booked yet", systemImage: "ticket").font(.tvHeadline).foregroundStyle(Color.tvAmber)
            Text("Bought the ticket? Add its times, train, car and seat. The walks to and from the stations are planned again for them.")
                .font(.tvBody).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
            Button("Add ticket details") { editingTicket = true }
                .buttonStyle(.tvPrimary)
                .accessibilityHint("Opens a form for the ticket's times, stations, train, car and seat")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tvAmber.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.tvAmber.opacity(0.4), lineWidth: 1) }
    }

    private func collectCallout(_ ride: TransportDetails) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Collect tickets first", systemImage: "ticket.fill")
                .font(.tvHeadline).foregroundStyle(Color.tvAmber)
            Text(ride.ticketNote?.nonEmpty ?? "Exchange the voucher at a ticket machine or office before the gates.")
                .font(.tvBody).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
            Text("\(JourneyRules.ticketCollectionMinutes) more minutes are kept before the train for it.")
                .tvSecondaryText()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tvAmber.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.tvAmber.opacity(0.4), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }

    private func platformRow(_ ride: TransportDetails, canEdit: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Platform").tvOverline()
                Text(ride.platform?.nonEmpty ?? "Not known yet")
                    .font(ride.platform == nil ? .tvBody : .tvHeadline)
                    .foregroundStyle(ride.platform == nil ? Color.tvSecondary : Color.tvText)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if canEdit {
                Button(ride.platform == nil ? "Add" : "Edit") {
                    platformText = ride.platform ?? ""
                    editingPlatform = true
                }
                .buttonStyle(.tvSecondaryCompact)
                .frame(minHeight: 44)
                .accessibilityLabel(ride.platform == nil ? "Add the platform" : "Edit the platform")
            }
        }
    }

    private func stationRow(_ caption: String, placeId: String?, key: String, trip: EffectiveTrip) -> some View {
        let place = placeId.flatMap { trip.places[$0] }
        return HStack(spacing: 10) {
            Image(systemName: "tram.fill").font(.footnote).foregroundStyle(Color.tvKindTransit).frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(caption).tvOverline()
                Text(place.map { DisplayText.titled($0.name) } ?? "Not set").font(.tvBody).foregroundStyle(Color.tvText)
                if let place, !place.hasCoordinates {
                    Text("Not on the map yet").font(.tvCaption).foregroundStyle(Color.tvWarning)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            // Only a place of the trip itself can take the person's pin.
            if let place, store.base?.places.contains(where: { $0.id == place.id }) == true {
                Button("Change") { open(place, caption: caption, key: key) }
                    .buttonStyle(.tvSecondaryCompact)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Change the station to \(caption.lowercased())")
            }
        }
    }

    /// The station list; the pick becomes the place's pin (the person's, so no lookup moves it)
    /// and the journeys to and from it are planned again.
    private func open(_ place: Place, caption: String, key: String) {
        let current = place.coordinate.map { JourneyStop(name: place.name, lat: $0.lat, lon: $0.lon, isStation: true) }
        choice = StationChoice(
            rideStation: key, title: key == "from" ? "Boarding station" : "Arrival station", current: current,
            anchor: place.coordinate ?? TrainStations.pin(for: place.name)?.coordinate,
            query: TrainStations.searchName(place.name)) { stop in
                guard let lat = stop.lat, let lon = stop.lon else { return }
                let moved = place.coordinate.map { $0.distance(to: JourneyCoordinate(lat: lat, lon: lon)) > 30 } ?? true
                store.setOwnerPin(PlacePin(lat: lat, lon: lon, label: stop.name), forPlace: place.id)
                Task {
                    store.dropStaleRideJourneys()
                    await coordinator.placePinChanged(place.id, moved: moved, store: store, resolver: resolver)
                }
            }
    }
}
