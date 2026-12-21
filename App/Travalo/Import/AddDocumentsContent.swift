import PhotosUI
import SwiftUI
import TripCore
import UniformTypeIdentifiers

/// The "Add documents" screen body. Hosted by onboarding step 3 and by the Docs tab's import sheet.
struct AddDocumentsContent: View {
    @Bindable var session: ImportSession
    @Environment(ServerSettings.self) private var settings
    @Environment(Account.self) private var account
    @State private var showImporter = false
    @State private var showPaste = false
    @State private var showManual = false
    @State private var photoSelection: [PhotosPickerItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 10) {
                Button { showImporter = true } label: { SourceLabel(symbol: "doc.fill", title: "PDF or file") }
                    .buttonStyle(.tvSecondary)
                PhotosPicker(selection: $photoSelection, matching: .images) { SourceLabel(symbol: "photo.fill", title: "Photo or screenshot") }
                    .buttonStyle(.tvSecondary)
                Button { showPaste = true } label: { SourceLabel(symbol: "text.alignleft", title: "Paste text") }
                    .buttonStyle(.tvSecondary)
            }

            if !settings.isConfigured || !account.isSignedIn {
                Label {
                    Text(settings.isConfigured
                         ? "Sign in to have documents read automatically. You can still add every booking by hand."
                         : "No server is set up on this phone, so documents cannot be read automatically. You can still add every booking by hand.")
                        .font(.tvCaption)
                } icon: {
                    Image(systemName: "info.circle.fill").foregroundStyle(Color.tvAccentText)
                }
                .foregroundStyle(Color.tvSecondary)
                .card(fill: .tvAccentSurface, border: .tvBorder)
            }

            if !session.docs.isEmpty || !manualDrafts.isEmpty || !session.addedByHand.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Added").tvOverline()
                    ForEach(session.docs) { doc in DocRow(session: session, doc: doc) }
                    ForEach(Array(session.addedByHand.enumerated()), id: \.offset) { _, title in
                        HStack(spacing: 12) {
                            KindBadge(symbol: "square.and.pencil")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title).font(.tvHeadline)
                                Pill(text: "Added to your trip", color: .tvGreen, icon: "checkmark.circle.fill")
                            }
                            Spacer(minLength: 0)
                        }
                        .card()
                    }
                    ForEach(manualDrafts) { draft in
                        HStack(spacing: 12) {
                            KindBadge(symbol: draft.kind.symbol)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(draft.title).font(.tvHeadline)
                                Text("Added by hand").tvSecondaryText()
                            }
                            Spacer(minLength: 0)
                            Button { session.drafts.removeAll { $0.id == draft.id } } label: { Image(systemName: "xmark.circle.fill") }
                                .foregroundStyle(Color.tvSecondary)
                                .accessibilityLabel("Remove \(draft.title)")
                        }
                        .card()
                    }
                }
            }

            Button { showManual = true } label: { SourceLabel(symbol: "square.and.pencil", title: "Add a booking by hand") }
                .buttonStyle(.tvSecondary)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): urls.forEach { session.addFile($0) }
            case .failure(let error): session.commitError = error.localizedDescription
            }
        }
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            let picked = items
            photoSelection = []
            for item in picked {
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) { session.addPhoto(data) }
                }
            }
        }
        .sheet(isPresented: $showPaste) { PasteTextSheet(session: session) }
        .sheet(isPresented: $showManual) { ManualBookingForm(session: session) }
    }

    private var manualDrafts: [DraftBooking] { session.drafts.filter { $0.sourceDocId == nil } }
}

private struct SourceLabel: View {
    let symbol: String
    let title: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
        }
    }
}

private struct DocRow: View {
    @Bindable var session: ImportSession
    let doc: ImportSession.SourceDoc

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                KindBadge(symbol: symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.title).font(.tvHeadline).lineLimit(1)
                    stateView
                }
                Spacer(minLength: 0)
                Button { session.remove(doc.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(Color.tvSecondary)
                    .accessibilityLabel("Remove \(doc.title)")
            }
            if case .attention(let reason) = doc.state {
                Text(reason).font(.tvCaption).foregroundStyle(Color.tvWarning).fixedSize(horizontal: false, vertical: true)
                if doc.prepared != nil {
                    Button("Try again") { session.retry(doc.id) }.buttonStyle(.tvSecondaryCompact)
                }
            }
        }
        .card()
    }

    private var symbol: String {
        switch doc.kind {
        case .pdf: return "doc.fill"
        case .image: return "photo.fill"
        default: return "text.alignleft"
        }
    }

    @ViewBuilder private var stateView: some View {
        switch doc.state {
        case .waiting:
            Pill(text: "Waiting", color: .tvSecondary, icon: "clock")
        case .preparing(let message):
            HStack(spacing: 6) { PulsingDot(size: 6); Text(message).tvSecondaryText() }
        case .reading:
            HStack(spacing: 6) {
                PulsingDot(size: 6)
                Text("Reading").tvSecondaryText()
                SkeletonBar(width: 90, height: 8).skeleton()
            }
        case .read(let bookings, let days):
            if session.autoAdd, let outcome = session.outcomes[doc.id] {
                outcomeView(outcome, days: days)
            } else {
                Pill(text: readText(bookings, days), color: .tvGreen, icon: "checkmark.circle.fill")
            }
        case .attention:
            Pill(text: "Needs attention", color: .tvWarning, icon: "exclamationmark.triangle.fill")
        }
    }

    /// What went into the trip from this document.
    @ViewBuilder
    private func outcomeView(_ outcome: ImportSession.DocOutcome, days: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let failure = outcome.failure {
                Pill(text: "Not added", color: .tvWarning, icon: "exclamationmark.triangle.fill")
                Text(failure).font(.tvCaption).foregroundStyle(Color.tvWarning)
            } else if outcome.added + outcome.updated > 0 || days > 0 {
                Pill(text: addedText(outcome, days: days), color: .tvGreen, icon: "checkmark.circle.fill")
            }
            if outcome.alreadyInTrip > 0 {
                Pill(text: outcome.alreadyInTrip == 1 ? "1 booking already in your trip" : "\(outcome.alreadyInTrip) bookings already in your trip",
                     color: .tvSecondary, icon: "doc.on.doc")
            }
            if outcome.needDetails > 0 {
                Pill(text: outcome.needDetails == 1 ? "1 booking needs details" : "\(outcome.needDetails) bookings need details",
                     color: .tvAmber, icon: "exclamationmark.circle.fill")
            }
        }
    }

    private func addedText(_ outcome: ImportSession.DocOutcome, days: Int) -> String {
        var parts: [String] = []
        if outcome.added > 0 { parts.append(outcome.added == 1 ? "Added 1 booking" : "Added \(outcome.added) bookings") }
        if outcome.updated > 0 { parts.append(outcome.updated == 1 ? "updated 1" : "updated \(outcome.updated)") }
        if days > 0 { parts.append(days == 1 ? "1 itinerary day" : "\(days) itinerary days") }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func readText(_ bookings: Int, _ days: Int) -> String {
        var parts: [String] = []
        parts.append(bookings == 1 ? "Read: 1 booking found" : "Read: \(bookings) bookings found")
        if days > 0 { parts.append(days == 1 ? "1 itinerary day" : "\(days) itinerary days") }
        return parts.joined(separator: ", ")
    }
}

struct PasteTextSheet: View {
    @Bindable var session: ImportSession
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Paste a booking email or confirmation. Only this text is read.").tvSecondaryText()
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder) }
                    .accessibilityLabel("Pasted text")
            }
            .padding(16)
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle("Paste text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { session.addText(text); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationBackground(Color.tvPage)
    }
}
