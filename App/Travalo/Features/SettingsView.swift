import AVFoundation
import SwiftUI
import TripCore

struct SettingsView: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ServerSettings.self) private var server
    @Environment(ReminderCoordinator.self) private var reminders
    @Environment(StepTracker.self) private var tracker
    @Environment(Account.self) private var account
    @State private var confirmReset = false
    @State private var showSignIn = false
    @State private var showARTest = false
    @State private var showAddDocuments = false
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    #if DEBUG
    @State private var pretending = false
    @State private var pretendDate = Date()
    #endif

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    AccountCard(showSignIn: $showSignIn)
                    tripCard
                    SyncCard()
                    permissionsCard
                    directionsCard
                    developerCard
                    resetCard
                }
                .padding(16)
            }
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $showSignIn) { SignInPage(again: account.needsSignInAgain) }
            .sheet(isPresented: $showARTest) { ARTestWalkSheet() }
            .sheet(isPresented: $showAddDocuments) { ImportFlowView() }
            .confirmationDialog("Reset the app?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Delete trip and start over", role: .destructive) {
                    store.resetAll()
                    dismiss()
                }
            } message: {
                Text("This removes the trip and all your edits from this phone.")
            }
            .task { await refreshPermissions() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await refreshPermissions() } }
            }
            #if DEBUG
            .onAppear {
                Task { await reminders.reschedule(trip: store.trip) }
                pretending = store.isPretending
                pretendDate = store.now()
            }
            .onChange(of: pretending) { _, on in
                store.setPretendNow(on ? pretendDate : nil)
            }
            .onChange(of: pretendDate) { _, date in
                if pretending { store.setPretendNow(date) }
            }
            #endif
        }
        .presentationBackground(Color.tvPage)
    }

    private func refreshPermissions() async {
        camera = AVCaptureDevice.authorizationStatus(for: .video)
        await reminders.refreshStatus()
    }
}

// MARK: - Trip

extension SettingsView {
    @ViewBuilder var tripCard: some View {
        if let trip = store.trip {
            SettingsCard(icon: "suitcase.fill", title: "Trip", pill: store.isDemo ? ("Demo", .tvAmber, nil) : nil) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(trip.title).font(.tvTitle).foregroundStyle(Color.tvText)
                    if let first = trip.days.first?.date, let last = trip.days.last?.date {
                        Text(first == last ? first.displayText : "\(first.displayText) to \(last.displayText)")
                            .font(.tvBody).foregroundStyle(Color.tvSecondary)
                    }
                }
                HStack(spacing: 8) {
                    stat(String(trip.days.count), trip.days.count == 1 ? "day" : "days")
                    stat(String(trip.bookings.count), trip.bookings.count == 1 ? "booking" : "bookings")
                    stat(String(trip.documents.count), trip.documents.count == 1 ? "document" : "documents")
                }
                SettingsAction(title: "Add booking documents", symbol: "doc.badge.plus") { showAddDocuments = true }
            }
        } else {
            SettingsCard(icon: "suitcase.fill", title: "Trip", pill: ("No trip", .tvSecondary, nil)) {
                Text("There is no trip on this phone yet.").tvSecondaryText()
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).tvTimeStyle(.title3)
            Text(label).font(.caption).foregroundStyle(Color.tvSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Permissions

extension SettingsView {
    var permissionsCard: some View {
        SettingsCard(icon: "lock.shield.fill", title: "Permissions", pill: permissionsPill) {
            locationRows
            SettingsDivider()
            notificationRows
            SettingsDivider()
            cameraRows
        }
    }

    private var permissionsPill: (text: String, color: Color, icon: String?) {
        let good = tracker.isAlways && reminders.canSchedule && camera == .authorized
        return good ? ("All set", .tvGreen, "checkmark") : ("Check", .tvAmber, "exclamationmark.triangle")
    }

    @ViewBuilder private var locationRows: some View {
        @Bindable var tracker = tracker
        let (text, color): (String, Color) = {
            switch tracker.authorization {
            case .authorizedAlways: return ("Always", .tvGreen)
            case .authorizedWhenInUse: return ("While using", .tvAmber)
            case .denied, .restricted: return ("Denied", .tvWarning)
            default: return ("Not asked yet", .tvSecondary)
            }
        }()
        SettingsRow(title: "Location", symbol: "location.fill") { Pill(text: text, color: color) }
        Text(tracker.isAlways
             ? "Travalo can follow a journey with the screen off: it tells you when to get off and moves to the next step when you arrive."
             : "Always is needed to follow a journey with the screen off. Without it, Travalo only tracks while the app is open.")
            .tvSecondaryText()
        if tracker.authorization == .authorizedWhenInUse {
            SettingsAction(title: "Allow Always in iOS Settings", symbol: "gearshape") { SettingsLinks.openIOSSettings() }
        } else if tracker.authorization == .denied || tracker.authorization == .restricted {
            SettingsAction(title: "Open iOS Settings", symbol: "gearshape") { SettingsLinks.openIOSSettings() }
        } else if tracker.authorization == .notDetermined {
            Text("Travalo asks when you first start a step.").tvSecondaryText()
        }
        Toggle("Move on automatically", isOn: $tracker.autoAdvance)
            .font(.tvBody)
            .tint(Color.tvAccent)
    }

    @ViewBuilder private var notificationRows: some View {
        let (text, color): (String, Color) = {
            switch reminders.authorization {
            case .authorized, .provisional, .ephemeral:
                return reminders.timeSensitiveEnabled ? ("Time-sensitive allowed", .tvGreen) : ("Allowed", .tvAmber)
            case .denied: return ("Denied", .tvWarning)
            default: return ("Not asked yet", .tvSecondary)
            }
        }()
        SettingsRow(title: "Notifications", symbol: "bell.badge.fill") { Pill(text: text, color: color) }
        Text("Get-ready and leave-now reminders for flights and booked activities, scheduled on this phone only. Time-sensitive lets leave-now reminders through a Focus."
             + (reminders.canSchedule ? " \(reminders.scheduledCount) scheduled." : ""))
            .tvSecondaryText()
        if reminders.authorization == .notDetermined {
            SettingsAction(title: "Allow reminders", symbol: "bell") {
                Task { await reminders.requestPermission(trip: store.trip) }
            }
        } else if reminders.authorization == .denied || (reminders.canSchedule && !reminders.timeSensitiveEnabled) {
            SettingsAction(title: "Open iOS Settings", symbol: "gearshape") { SettingsLinks.openIOSSettings() }
        }
        ForEach(reminders.next, id: \.id) { item in
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.tvBody)
                Text(item.fireAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: "en_US")))).tvSecondaryText()
            }
        }
    }

    @ViewBuilder private var cameraRows: some View {
        let (text, color): (String, Color) = {
            switch camera {
            case .authorized: return ("Allowed", .tvGreen)
            case .denied, .restricted: return ("Denied", .tvWarning)
            default: return ("Not asked yet", .tvSecondary)
            }
        }()
        SettingsRow(title: "Camera", symbol: "camera.fill") { Pill(text: text, color: color) }
        Text("Only used while AR walking guidance is open, to show arrows over the street. Nothing is recorded.")
            .tvSecondaryText()
        if camera == .denied || camera == .restricted {
            SettingsAction(title: "Open iOS Settings", symbol: "gearshape") { SettingsLinks.openIOSSettings() }
        }
    }
}

// MARK: - Directions

extension SettingsView {
    var directionsCard: some View {
        SettingsCard(icon: "map.fill", title: "Directions",
                     pill: TransitousContact.isConfigured ? ("Transitous on", .tvGreen, "checkmark") : ("Apple Maps only", .tvSecondary, nil)) {
            Text(TransitousContact.isConfigured
                 ? "Train and bus steps are planned with Transitous, a free service run by volunteers, and checked against Apple Maps."
                 : "Transitous is not set up in this build, so journeys are planned with Apple Maps only.")
                .tvSecondaryText()
            Link(destination: TransitAttribution.sourcesURL) {
                creditRow("Transit data", "Transitous", detail: "Timetable sources: transitous.org/sources")
            }
            SettingsDivider()
            Link(destination: URL(string: "https://www.openstreetmap.org/copyright")!) {
                creditRow("Map data", "OpenStreetMap",
                          detail: "© OpenStreetMap contributors (ODbL), in Transitous routes and shapes and the toilets and bins layer")
            }
            SettingsDivider()
            creditRow("Maps and walking directions", "Apple Maps", detail: nil)
        }
    }

    private func creditRow(_ label: String, _ value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).foregroundStyle(Color.tvText)
                Spacer()
                Text(value).foregroundStyle(Color.tvAccentText)
                Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvAccentText)
                    .opacity(detail == nil ? 0 : 1)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(Color.tvSecondary)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.tvBody)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Developer and testing

extension SettingsView {
    var developerCard: some View {
        SettingsCard(icon: "hammer.fill", title: "Developer and testing", tint: .tvAmber) {
            SettingsAction(title: "Test AR walk", symbol: "arkit") { showARTest = true }
            Text("Try AR guidance on any street, not only on a trip step: pick a start and an end, then walk it.")
                .tvSecondaryText()
            SettingsDivider()
            serverRows
            SettingsDivider()
            SettingsRow(title: "Version", symbol: "app.badge") { SettingsValue(Self.versionText) }
            if let trip = store.trip {
                SettingsRow(title: "Trip data version", symbol: "number") { SettingsValue(String(trip.packVersion)) }
            }
            #if DEBUG
            SettingsDivider()
            Toggle("Pretend it is…", isOn: $pretending).font(.tvBody).tint(Color.tvAccent)
            if pretending {
                DatePicker("Date and time", selection: $pretendDate).font(.tvBody)
                    .environment(\.locale, Locale(identifier: "en_US"))
            }
            Text("Debug builds only. Overrides \"now\" for the Now screen and its countdown. Times are read in this phone's time zone.")
                .tvSecondaryText()
            #endif
        }
    }

    @ViewBuilder private var serverRows: some View {
        SettingsRow(title: "Server", symbol: "server.rack") {
            Pill(text: server.isConfigured ? "Configured" : "Not set",
                 color: server.isConfigured ? .tvGreen : .tvSecondary)
        }
        Text(server.baseURL?.absoluteString ?? (server.urlText.isEmpty ? "No server address" : server.urlText))
            .font(.tvCaption).foregroundStyle(Color.tvSecondary)
            .textSelection(.enabled).lineLimit(2)
        if server.isOverridden {
            Text("Set for this run by a launch argument (debug build).").tvSecondaryText()
        }
        SettingsAction(title: "Test connection", symbol: "bolt.horizontal", busy: testing) { test() }
            .disabled(server.baseURL == nil || testing)
        if let testResult {
            Label(testResult.text, systemImage: testResult.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.tvCaption)
                .foregroundStyle(testResult.ok ? Color.tvGreen : Color.tvWarning)
        }
        NavigationLink {
            ServerEditorView(testResult: $testResult)
        } label: {
            HStack {
                Label("Edit server address and key", systemImage: "pencil").font(.tvBody)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            }
            .foregroundStyle(Color.tvAccentText)
        }
    }

    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var resetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsAction(title: "Reset app", symbol: "arrow.counterclockwise", role: .destructive) { confirmReset = true }
            Text("Deletes the trip and every edit from this phone and returns to the first screen.")
                .tvSecondaryText().padding(.horizontal, 4)
        }
    }

    func test() {
        guard let url = server.baseURL else { return }
        testing = true
        testResult = nil
        Task {
            do {
                let info = try await BackendClient.health(baseURL: url)
                testResult = (true, "Connected" + (info.version.isEmpty ? "" : ", server version \(info.version)"))
            } catch {
                testResult = (false, (error as? BackendError)?.description ?? error.localizedDescription)
            }
            testing = false
        }
    }
}

/// The editable server address and app key (the same fields Settings always had).
struct ServerEditorView: View {
    @Environment(ServerSettings.self) private var server
    @Binding var testResult: (ok: Bool, text: String)?

    var body: some View {
        @Bindable var server = server
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard(icon: "server.rack", title: "Server") {
                    TextField("Server address", text: $server.urlText,
                              prompt: Text("https://your-server.example").foregroundStyle(Color.tvSecondary))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .onChange(of: server.urlText) { _, _ in server.save(); testResult = nil }
                        .tvField()
                    SecureField("App key", text: $server.tokenText, prompt: Text("App key").foregroundStyle(Color.tvSecondary))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: server.tokenText) { _, _ in server.save(); testResult = nil }
                        .tvField()
                    Text(server.isOverridden
                         ? "Set for this run by a launch argument (debug build)."
                         : "The server that reads documents and keeps your account. Every request carries this app's key.")
                        .tvSecondaryText()
                }
            }
            .padding(16)
        }
        .foregroundStyle(Color.tvText)
        .pageBackground()
        .navigationTitle("Server")
        .navigationBarTitleDisplayMode(.inline)
    }
}
