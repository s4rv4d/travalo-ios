import SwiftUI
import TripCore

// Bookings added straight from a document carry a "needs a check" marker for the values the
// reader was not sure of. The marker shows on the booking's rows; it opens the same review card as
// "Check what was read", and saving updates the booking through the overlay (or removes it).

/// The amber "Needs a check" pill. Tapping it opens the review for the booking.
struct NeedsCheckPill: View {
    let bookingId: String
    var count: Int?
    @State private var reviewing = false

    var body: some View {
        Button { reviewing = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill").imageScale(.small)
                Text(count.map { $0 == 1 ? "1 value to check" : "\($0) values to check" } ?? "Needs a check")
            }
            .font(.system(.caption).weight(.semibold))
            .foregroundStyle(Color.tvAmber)
            .padding(.vertical, 5).padding(.horizontal, 10)
            .background(Color.tvAmber.opacity(0.14), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.tvAmber.opacity(0.5), lineWidth: 1) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Needs a check")
        .accessibilityHint("Opens what was read for this booking")
        .sheet(isPresented: $reviewing) { BookingReviewSheet(bookingId: bookingId) }
    }
}

/// "Check what was read" for one booking already in the trip, or (`ticket`) "Ticket details" for
/// a train: the same card, opened to add what a bought ticket says (times, stations, train, car,
/// seat, platform, tickets to collect). Saving goes through the import's update path, so the step
/// takes the new time, moves into clock order, and its station walks are planned again.
struct BookingReviewSheet: View {
    @Environment(TripStore.self) private var store
    @Environment(ServerSettings.self) private var settings
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    let bookingId: String
    var ticket = false

    @State private var session = ImportSession()
    @State private var draft: DraftBooking?
    @State private var confirmRemove = false
    @State private var failure: String?

    static let collectText = "Collect or exchange the tickets at a ticket machine or office before the gates."

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let draft {
                        if ticket {
                            FormNote(symbol: "ticket",
                                     text: "Bought the ticket? Add its times and stations, and the train, car and seat if you have them. The walks to and from the stations are planned again.")
                                .padding(.horizontal, 4)
                            FormToggle(title: "Collect or exchange tickets first", isOn: Binding(
                                get: { TransportDetails.ticketCollectionIsNeeded(draft.text("ticketCollection")) },
                                set: { draft.setText("ticketCollection", $0 ? Self.collectText : "No") }))
                        } else {
                            FormNote(symbol: "doc.text.magnifyingglass",
                                     text: "These values were read from your document. Change anything that is wrong, or tap \u{201C}Looks right\u{201D}.")
                                .padding(.horizontal, 4)
                        }
                        BookingDraftCard(session: session, draft: draft, checkingTripBooking: true)
                        if let error = failure { FormProblem(text: error) }
                    } else if store.trip?.bookings[bookingId] == nil {
                        Text("This booking is no longer in your trip.").tvSecondaryText()
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle(ticket ? "Ticket details" : "Check what was read")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if draft?.accepted == false { confirmRemove = true } else { save() } }
                        .disabled(draft == nil || (draft?.accepted == true && !session.problems(for: draft!).isEmpty))
                }
            }
            .confirmationDialog("Discard this booking from your trip?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { save() }
            } message: {
                Text("Its plans on your days go too.")
            }
        }
        .presentationBackground(Color.tvPage)
        .onAppear(perform: load)
    }

    private func load() {
        guard draft == nil, let trip = store.trip, let booking = trip.bookings[bookingId] else { return }
        session.bind(store: store, settings: settings, account: account)
        draft = DraftFactory.draft(from: booking, in: trip)
    }

    private func save() {
        guard let draft else { return }
        let documentId = store.trip?.bookings[bookingId]?.review?.documentId
        if session.saveReview(draft, documentId: documentId) {
            dismiss()
        } else {
            failure = session.commitError ?? store.lastError ?? "This could not be saved."
        }
    }
}

/// The import that is under way after onboarding. It outlives the "Add booking" sheet, so
/// documents keep being read (and added) after the sheet is closed, and their cards (with
/// "Try again") can be reopened from the Docs tab.
@MainActor
@Observable
final class ImportInbox {
    static let shared = ImportInbox()
    private(set) var session: ImportSession?

    /// The current import, started if there is none.
    func current(store: TripStore, settings: ServerSettings, account: Account) -> ImportSession {
        if let session { return session }
        let session = ImportSession()
        session.bind(store: store, settings: settings, account: account)
        session.autoAdd = store.trip != nil
        self.session = session
        return session
    }

    /// Ends the import when nothing is reading, failed or waiting for details.
    func closeIfIdle() {
        guard let session, session.isIdle else { return }
        session.finish()
        self.session = nil
    }

    /// Ends the import whatever its state (documents not added are dropped).
    func discard() {
        session?.finish()
        session = nil
    }
}
