import ARKit
import AVFoundation
import CoreLocation
import RealityKit
import SwiftUI
import TripCore

/// The AR button of a step: opens AR walking guidance full screen for a walk; for anything else it
/// looks disabled and says why when tapped.
struct ARWalkButton: View {
    let step: DayStep
    let context: DayContext

    @State private var showAR = false
    @State private var showReason = false

    var body: some View {
        let reason = ARWalkAvailability.disabledReason(for: step)
        Button {
            if reason == nil { showAR = true } else { showReason = true }
        } label: {
            Label("AR", systemImage: "arkit").lineLimit(1).fixedSize()
        }
        .buttonStyle(.tvSecondary)
        .opacity(reason == nil ? 1 : 0.45)
        .accessibilityLabel("AR guidance")
        .accessibilityHint(reason ?? "Arrows over the camera view along this walk")
        .alert("AR guidance", isPresented: $showReason) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(reason ?? "")
        }
        .fullScreenCover(isPresented: $showAR) {
            ARWalkView(step: step, context: context)
        }
    }
}

/// AR walking guidance for one walk leg: camera permission, then the camera view with arrows
/// along the route and the overlay (instruction, accuracy, mini map, Done, close).
struct ARWalkView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(TripStore.self) private var store
    @Environment(WalkingRoutes.self) private var routes
    @Environment(LocationService.self) private var locationService
    let step: DayStep
    let context: DayContext
    /// A test walk from Settings: its step is not part of the trip, so "Done" only closes the view.
    var isTest = false
    /// The finish button's words for a walk outside the trip (`isTest`).
    var standaloneDoneTitle = "End test walk"

    private enum Gate { case checking, explainCamera, cameraDenied, locationDenied, ready }

    @State private var gate: Gate = .checking
    @State private var session: ARWalkSession?
    @State private var indoorNoteDismissed = false
    @State private var lastRecompute = Date.distantPast
    /// The stage-by-stage status list, open by default so a screenshot shows where AR stopped.
    @AppStorage("TravaloARStatusExpanded") private var statusExpanded = true

    private var leg: JourneyLeg? { step.leg }
    private var route: ARWalkRoute? { leg.flatMap { ARWalkRoute.make(for: $0, routes: routes, here: nil) } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch gate {
            case .checking:
                ProgressView().tint(.white)
            case .explainCamera:
                messageCard(
                    symbol: "camera.viewfinder", title: "Arrows over the street",
                    message: "AR guidance shows arrows over the camera view, along this walk. Travalo uses the camera only while this screen is open; nothing is recorded or leaves this phone.",
                    primary: ("Continue", { Task { await askForCamera() } }))
            case .cameraDenied:
                messageCard(
                    symbol: "video.slash", title: "Camera access is off",
                    message: "AR guidance needs the camera. Turn it on in Settings, under Travalo, then Camera. Or follow the walk on the map.",
                    primary: ("Open Settings", openSettings))
            case .locationDenied:
                messageCard(
                    symbol: "location.slash", title: "Location is off",
                    message: "AR guidance needs to know where you are to place the arrows. Turn on location for Travalo in Settings, or follow the walk on the map.",
                    primary: ("Open Settings", openSettings))
            case .ready:
                if let session {
                    if session.mode == .unsupported {
                        messageCard(
                            symbol: "arkit", title: "AR is not available here",
                            message: "This device cannot run AR guidance. Follow the walk on the map instead.", primary: nil)
                            .overlay(alignment: .bottom) {
                                ARWalkStatusPanel(status: session.status, expanded: $statusExpanded).padding(12)
                            }
                    } else {
                        guidance(session)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await checkGate() }
        .onDisappear { session?.stop() }
        .onChange(of: route) { _, value in session?.setRoute(value) }
    }

    // MARK: Permissions

    private func checkGate() async {
        guard gate == .checking else { return }
        if let leg { Task { await routes.refresh(leg, maxAge: 6 * 3600) } }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: await startAR()
        case .notDetermined: gate = .explainCamera
        default: gate = .cameraDenied
        }
    }

    private func askForCamera() async {
        if await AVCaptureDevice.requestAccess(for: .video) {
            await startAR()
        } else {
            gate = .cameraDenied
        }
    }

    private func startAR() async {
        await locationService.requestPermissionIfNeeded()
        guard locationService.isAuthorized else {
            gate = .locationDenied
            return
        }
        let session = ARWalkSession()
        self.session = session
        gate = .ready
        await session.start(route: route)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    // MARK: Guidance

    private func guidance(_ session: ARWalkSession) -> some View {
        ZStack {
            ARViewContainer(session: session).ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(alignment: .center) {
                    roundButton("xmark", label: "Back to the map") { dismiss() }
                    Spacer(minLength: 8)
                    accuracyChip(session)
                }
                instructionCard(session)
                notices(session)
                Spacer(minLength: 0)
                if session.showsLowerPrompt { lowerPrompt(session) }
                ARWalkStatusPanel(status: session.status, expanded: $statusExpanded,
                                  canRealign: session.mode == .compass) { session.restart() }
                HStack(alignment: .bottom, spacing: 12) {
                    ARMiniMap(route: session.route?.points ?? [], destination: session.route?.destination,
                              position: session.position)
                        .frame(width: 128, height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
                    Spacer(minLength: 0)
                    Button {
                        if !isTest { store.markDone(step) }
                        dismiss()
                    } label: {
                        Label(isTest ? standaloneDoneTitle : "Done with this step", systemImage: "checkmark")
                            .font(.system(.subheadline).weight(.bold))
                            .foregroundStyle(Color.tvPage)
                            .padding(.vertical, 12).padding(.horizontal, 14)
                            .background(Color.tvGreen, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .onChange(of: session.position) { _, position in recomputeIfOffRoute(position, session: session) }
    }

    /// The same words as the banner over the map.
    private func instructionCard(_ session: ARWalkSession) -> some View {
        let location = session.position.map { CLLocation(latitude: $0.lat, longitude: $0.lon) }
        let content = Guidance.content(for: step, context: context, routes: routes, location: location)
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: content.symbol).font(.system(size: 26, weight: .bold))
                .frame(width: 48, height: 48)
                .background(Color.tvAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 4) {
                Text(content.headline).font(.system(.title3).weight(.bold)).foregroundStyle(Color.tvText)
                    .lineLimit(3).minimumScaleFactor(0.75)
                if let detail = content.detail {
                    Text(detail).font(.tvCaption).foregroundStyle(Color.tvSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.tvPage.opacity(0.9), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func accuracyChip(_ session: ARWalkSession) -> some View {
        let (text, color, icon) = Self.chip(for: session)
        return Button {
            if session.mode == .compass, session.geoAvailableHere { session.retryGeo() }
        } label: {
            Pill(text: text, color: color, icon: icon)
                .background(Color.tvPage.opacity(0.85), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityHint(session.mode == .compass && session.geoAvailableHere ? "Tries Geo AR again" : "")
    }

    static func chip(for session: ARWalkSession) -> (String, Color, String) {
        switch session.mode {
        case .starting:
            return ("Starting AR…", .tvSecondary, "arkit")
        case .geoLocalizing:
            return ("Geo AR · finding you", .tvAccentText, "building.2")
        case .geo:
            if session.localizingSince != nil { return ("Geo AR · finding you again", .tvWarning, "building.2") }
            switch session.geoAccuracy {
            case .high: return ("Geo AR · high", .tvGreen, "checkmark.seal.fill")
            case .medium: return ("Geo AR · medium", .tvGreen, "checkmark.seal")
            case .low: return ("Geo AR · low", .tvWarning, "exclamationmark.triangle")
            default: return ("Geo AR", .tvAccentText, "building.2")
            }
        case .compass:
            if let error = session.sessionError { return ("AR stopped · \(error)", .tvWarning, "exclamationmark.octagon") }
            guard let accuracy = session.positionAccuracy ?? session.gpsAccuracy else {
                return ("Compass mode · waiting for GPS", .tvWarning, "location.slash")
            }
            let meters = max(5, Int((accuracy / 5).rounded()) * 5)
            let weakCompass = (session.headingAccuracy ?? -1) < 0 || (session.headingAccuracy ?? 0) > 25
            return ("Compass mode · ±\(meters) m" + (weakCompass ? " · compass weak" : ""),
                    meters > 20 || weakCompass ? .tvWarning : .tvAccentText, "location.north.line")
        case .unsupported:
            return ("No AR", .tvWarning, "xmark.circle")
        }
    }

    @ViewBuilder
    private func notices(_ session: ARWalkSession) -> some View {
        if let error = session.sessionError {
            notice(symbol: "exclamationmark.octagon", title: "AR stopped",
                   message: "ARKit reported: \(error). Restart AR, or follow the walk on the map.",
                   button: ("Restart AR", { session.restart() }), secondary: ("Back to the map", { dismiss() }))
        } else if session.tracking == .interrupted {
            notice(symbol: "pause.circle", title: "AR paused",
                   message: "The camera was interrupted. It restarts by itself; if it does not, restart AR.",
                   button: ("Restart AR", { session.restart() }))
        } else if let leg, let note = ARWalkAvailability.indoorNote(for: leg), !indoorNoteDismissed {
            notice(symbol: "building.columns", title: "AR works best outside", message: note,
                   button: ("OK", { indoorNoteDismissed = true }))
        } else if session.mode == .starting {
            notice(symbol: "location", title: "Finding where you are…", message: "Hold the phone up, facing the way you will walk.")
        } else if session.mode == .geoLocalizing || (session.mode == .geo && session.localizingSince != nil) {
            notice(symbol: "building.2", title: "Point your phone at the buildings around you",
                   message: Self.localizingHint(session.geoStateReason),
                   button: ("Use compass mode", { session.useCompassNow() }))
        } else if session.mode == .compass, session.showsCompassNotice, let reason = session.compassReason {
            notice(symbol: "location.north.line", title: "Compass mode", message: Self.compassText(reason))
        } else if session.mode == .compass, !session.hasCompassOrigin {
            notice(symbol: "location", title: "Waiting for GPS…", message: "Arrows appear once your position is known. Stay outside, away from tall walls if you can.")
        } else if let note = session.trackingNote {
            notice(symbol: "camera.metering.unknown", title: note, message: nil)
        } else if session.route?.source == .straightLine {
            notice(symbol: "arrow.up.forward", title: "No walking route yet",
                   message: "The arrows point straight at \(session.route?.destinationName ?? "the destination"). Watch for roads and buildings in the way.")
        }
    }

    static func localizingHint(_ reason: ARGeoTrackingStatus.StateReason) -> String {
        switch reason {
        case .devicePointedTooLow: return "Raise the phone a little: AR needs to see building fronts, not the ground."
        case .waitingForLocation: return "Waiting for a good GPS fix. Stay outside."
        case .geoDataNotLoaded: return "Loading map data for this area…"
        case .worldTrackingUnstable: return "Hold the phone steady and move it slowly."
        case .visualLocalizationFailed: return "Not recognised yet. Turn slowly to face other buildings."
        default: return "Hold it up and look around slowly. This takes a few seconds."
        }
    }

    static func compassText(_ reason: ARWalkSession.CompassReason) -> String {
        let base = "Arrows come from GPS and the compass and may be off by several metres; trust the street signs over them."
        switch reason {
        case .checking: return "Checking whether Geo AR works here. " + base
        case .deviceUnsupported: return "This iPhone cannot use Geo AR. " + base
        case .unavailableHere: return "Apple does not offer Geo AR at this location (it covers some cities only; not India). " + base
        case .noLocation: return "No GPS fix yet. " + base
        case .notLocalized: return "Geo AR could not recognise the buildings. " + base + " Tap the accuracy chip to try Geo AR again."
        case .geoLost: return "Geo AR lost track of the buildings. " + base
        case .geoFailed: return "Geo AR stopped with an error. " + base
        case .chosen: return base
        }
    }

    private func lowerPrompt(_ session: ARWalkSession) -> some View {
        notice(symbol: "figure.walk", title: "Lower your phone while you walk",
               message: "Look where you are going. Raise the phone again when you need the arrows.",
               button: ("Back to the map", { dismiss() }), secondary: ("OK", { session.dismissLowerPrompt() }))
    }

    /// Works the route out again from here when the person has left it (like the map does).
    private func recomputeIfOffRoute(_ position: JourneyCoordinate?, session: ARWalkSession) {
        guard let position, let leg, let route = session.route, route.points.count >= 2,
              Date().timeIntervalSince(lastRecompute) > 30 else { return }
        let progress = WalkGuidance.progress(at: position, route: route.points, steps: route.steps)
        guard WalkGuidance.shouldRecalculate(progress) else { return }
        lastRecompute = Date()
        Task { await routes.recompute(leg, from: position.cl) }
    }

    // MARK: Pieces

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(.subheadline).weight(.bold)).foregroundStyle(Color.tvText)
                .frame(width: 40, height: 40)
                .background(Color.tvPage.opacity(0.85), in: Circle())
                .overlay { Circle().strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func notice(symbol: String, title: String, message: String?,
                        button: (String, () -> Void)? = nil, secondary: (String, () -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(title).font(.tvHeadline).foregroundStyle(Color.tvText)
            } icon: {
                Image(systemName: symbol).foregroundStyle(Color.tvAccentText)
            }
            if let message { Text(message).tvSecondaryText() }
            if button != nil || secondary != nil {
                HStack(spacing: 8) {
                    if let button { Button(button.0, action: button.1).buttonStyle(.tvSecondaryCompact) }
                    if let secondary { Button(secondary.0, action: secondary.1).buttonStyle(.tvSecondaryCompact) }
                }
            }
        }
        .card(fill: Color.tvPage.opacity(0.9))
    }

    private func messageCard(symbol: String, title: String, message: String, primary: (String, () -> Void)?) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 48)).foregroundStyle(Color.tvAccentText).accessibilityHidden(true)
            Text(title).font(.tvTitle).foregroundStyle(Color.tvText).multilineTextAlignment(.center)
            Text(message).tvSecondaryText().multilineTextAlignment(.center)
            if let primary { Button(primary.0, action: primary.1).buttonStyle(.tvPrimary).padding(.top, 8) }
            Button("Back to the map") { dismiss() }.buttonStyle(.tvSecondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.tvPage.ignoresSafeArea())
    }
}

/// The AR screen's status list: one short line per stage (permissions, GPS, compass, route, AR
/// mode, camera tracking, arrows), so a screenshot shows where guidance stopped. Collapsed, it is
/// a row of stage dots and the first stage that is not fine.
struct ARWalkStatusPanel: View {
    let status: ARWalkStatus
    @Binding var expanded: Bool
    /// Compass mode: offer to restart the AR world (it re-reads the compass heading).
    var canRealign = false
    var realign: () -> Void = {}

    var body: some View {
        let stages = status.stages
        let problem = status.firstProblem
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        ForEach(stages) { stage in
                            Circle().fill(Self.color(stage.state)).frame(width: 7, height: 7)
                        }
                    }
                    if !expanded {
                        Text(problem?.text ?? "All AR stages OK")
                            .foregroundStyle(problem.map { Self.color($0.state) } ?? Color.tvGreen)
                            .lineLimit(1)
                    } else {
                        Text("AR status").foregroundStyle(Color.tvSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.down" : "chevron.up").foregroundStyle(Color.tvSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Hide AR status" : "Show AR status")

            if expanded {
                ForEach(stages) { stage in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: Self.symbol(stage.state)).foregroundStyle(Self.color(stage.state))
                            .frame(width: 13)
                        Text(stage.text).foregroundStyle(stage.state == .ok ? Color.tvSecondary : Color.tvText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if canRealign {
                    Button("Restart AR (re-reads the compass)", action: realign)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.tvAccentText)
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .padding(.vertical, 7).padding(.horizontal, 10)
        .frame(maxWidth: 340, alignment: .leading)
        .background(Color.tvPage.opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func color(_ state: ARWalkStage.State) -> Color {
        switch state {
        case .ok: .tvGreen
        case .waiting: .tvSecondary
        case .warning: .tvAmber
        case .failed: .tvWarning
        }
    }

    static func symbol(_ state: ARWalkStage.State) -> String {
        switch state {
        case .ok: "checkmark.circle.fill"
        case .waiting: "clock"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }
}

/// The RealityKit camera view the session draws into.
private struct ARViewContainer: UIViewRepresentable {
    let session: ARWalkSession

    func makeUIView(context: Context) -> UIView {
        session.arView ?? UIView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
