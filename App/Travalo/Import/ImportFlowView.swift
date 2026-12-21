import SwiftUI
import TripCore

/// The Docs tab's "Add booking" sheet. After onboarding there is no Confirm step: each document's
/// bookings go into the trip as soon as it is read (values to check are marked on the booking),
/// and reading carries on if the sheet is closed. Bookings that cannot be added as read (a value
/// is missing) wait here to be fixed.
struct ImportFlowView: View {
    @Environment(TripStore.self) private var store
    @Environment(ServerSettings.self) private var settings
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var session: ImportSession?
    @State private var fixing = false
    #if DEBUG
    /// Debug test hook: files to run through the real pipeline as soon as the sheet opens.
    var debugFiles: [URL] = []
    #endif

    var body: some View {
        NavigationStack {
            Group {
                if let session { content(session) } else { Color.clear }
            }
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle("Add booking")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .presentationBackground(Color.tvPage)
        .onAppear {
            if session == nil { session = ImportInbox.shared.current(store: store, settings: settings, account: account) }
        }
        .onDisappear { ImportInbox.shared.closeIfIdle() }
        #if DEBUG
        .task { await runDebugHook() }
        #endif
    }

    private func content(_ session: ImportSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bookings are added to your trip as soon as each document is read. Anything the reader was not sure of is marked \u{201C}needs a check\u{201D} on the booking.")
                    .tvSecondaryText()
                AddDocumentsContent(session: session)
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let error = session.commitError {
                    Text(error).font(.tvCaption).foregroundStyle(Color.tvWarning).multilineTextAlignment(.center)
                }
                let pending = session.pendingDrafts.count
                if pending > 0 {
                    Button(pending == 1 ? "Fix 1 booking to add it" : "Fix \(pending) bookings to add them") { fixing = true }
                        .buttonStyle(.tvPrimary)
                    Button("Done") { dismiss() }.buttonStyle(.tvSecondary)
                } else {
                    Button("Done") { dismiss() }.buttonStyle(.tvPrimary)
                }
                if session.isReading {
                    Text("Reading carries on if you close this.").tvSecondaryText()
                }
            }
            .padding(16)
            .background(Color.tvPage)
        }
        .navigationDestination(isPresented: $fixing) {
            ScrollView {
                ConfirmContent(session: session).padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let error = session.commitError {
                        Text(error).font(.tvCaption).foregroundStyle(Color.tvWarning)
                    }
                    Button("Add to my trip") {
                        if session.addPending() { fixing = false }
                    }
                    .buttonStyle(.tvPrimary)
                    .disabled(session.hasBlockingProblems || session.pendingDrafts.isEmpty)
                    if session.hasBlockingProblems {
                        Text("Fill in what is marked to add these bookings.").tvSecondaryText()
                    }
                }
                .padding(16)
                .background(Color.tvPage)
            }
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle("Check what was read")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    #if DEBUG
    /// Adds the files exactly like the picker does and waits for reading to finish.
    private func runDebugHook() async {
        guard !debugFiles.isEmpty else { return }
        let session = ImportInbox.shared.current(store: store, settings: settings, account: account)
        self.session = session
        for url in debugFiles { session.addFile(url) }
        while session.docs.count < debugFiles.count || session.isReading {
            try? await Task.sleep(for: .milliseconds(500))
        }
        if !session.pendingDrafts.isEmpty {
            try? await Task.sleep(for: .seconds(10))   // time to look at the finished documents list
            fixing = true
        }
    }
    #endif
}
