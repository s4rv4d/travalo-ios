import PhotosUI
import SwiftUI
import TripCore
import Vision
import VisionKit

/// Camera mode: live text with VisionKit where the device supports it, else (or additionally) a photo
/// whose text Vision reads. Tapping recognised text translates it, separately from the Type text.
/// The lines read and the text tapped live in the model, so they survive switching segments.
struct CameraTranslateView: View {
    @Bindable var model: TranslateModel
    let speaker: Speaker
    /// The Translate tab is on screen, the app in front and nothing covers the camera.
    let isActive: Bool

    @State private var pickerItem: PhotosPickerItem?
    @State private var scannerError: String?

    private var liveSupported: Bool { DataScannerViewController.isSupported }
    private var liveAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        VStack(spacing: 12) {
            if liveAvailable {
                LiveTextScanner(isActive: isActive, onTap: { model.pickScanned($0) },
                                onError: { scannerError = $0 })
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
                if let scannerError {
                    Text(scannerError).font(.tvBody).foregroundStyle(Color.tvAmber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Point at a sign or menu, then tap the text you want translated.")
                        .tvSecondaryText().frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                unavailableCard
            }

            let pickerTitle = model.photoLines.isEmpty
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label(pickerTitle ? "Read text from a photo" : "Choose another photo", systemImage: "photo.on.rectangle")
                    .font(.tvHeadline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.tvSecondary)
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                pickerItem = nil
                Task { await read(item) }
            }

            if model.isReadingPhoto { ProgressView("Reading text").tvSecondaryText() }
            if let message = model.photoMessage {
                Text(message).tvSecondaryText().frame(maxWidth: .infinity, alignment: .leading)
            }

            if !model.photoLines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Text found").tvOverline()
                    FlowLines(lines: model.photoLines, selected: model.scanned.input) { model.pickScanned($0) }
                }
            }

            if !model.scanned.trimmedInput.isEmpty {
                ScannedResultCard(model: model, speaker: speaker)
            }
        }
    }

    private var unavailableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "camera.metering.unknown").font(.title2).foregroundStyle(Color.tvSecondary)
            Text(liveSupported ? "Camera text is not available" : "Live camera text needs a newer iPhone")
                .font(.tvHeadline).foregroundStyle(Color.tvText)
            Text(liveSupported
                 ? "Allow camera access in iOS Settings to scan signs and menus live. You can still read text from a photo."
                 : "This device (or the simulator) cannot scan text live. You can still pick a photo of a sign or menu and tap the text to translate it.")
                .tvSecondaryText().fixedSize(horizontal: false, vertical: true)
            if liveSupported {
                Button("Open iOS Settings") { SettingsLinks.openIOSSettings() }.buttonStyle(.tvSecondaryCompact)
            }
        }
        .card(padding: 16)
    }

    private func read(_ item: PhotosPickerItem) async {
        model.isReadingPhoto = true
        model.photoMessage = nil
        model.photoLines = []
        defer { model.isReadingPhoto = false }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            model.photoMessage = "Could not open that photo."
            return
        }
        do {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "en-US")]
            request.usesLanguageCorrection = true
            let observations = try await request.perform(on: data)
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            model.photoLines = lines
            if lines.isEmpty { model.photoMessage = "No text found in that photo." }
        } catch {
            model.photoMessage = "Could not read text from that photo."
        }
    }
}

/// Recognised lines as tappable rows.
private struct FlowLines: View {
    let lines: [String]
    let selected: String?
    let onTap: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                Button { onTap(line) } label: {
                    HStack {
                        Text(line).font(.tvBody)
                            .foregroundStyle(line == selected ? Color.tvAccentText : Color.tvText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.tvSecondary)
                    }
                    .padding(.vertical, 11).padding(.horizontal, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < lines.count - 1 { SettingsDivider() }
            }
        }
        .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
    }
}

/// What the tapped text says. The result shows only when it translates that text.
private struct ScannedResultCard: View {
    @Bindable var model: TranslateModel
    let speaker: Speaker

    var body: some View {
        let slot = model.scanned
        VStack(alignment: .leading, spacing: 8) {
            Text(slot.input).tvSecondaryText()
            if let failure = slot.failure, !failure.isEmpty {
                Text(failure).font(.tvBody).foregroundStyle(Color.tvAmber).fixedSize(horizontal: false, vertical: true)
            } else if slot.outputMatchesInput {
                Text(slot.output).font(.system(.title2).weight(.bold)).foregroundStyle(Color.tvText)
                    .textSelection(.enabled)
                if !model.scannedRomaji.isEmpty {
                    Text(model.scannedRomaji).font(.tvBody).foregroundStyle(Color.tvSecondary)
                }
                HStack(spacing: 8) {
                    Button {
                        speaker.speak(slot.output, japanese: slot.outputDirection == .enToJa)
                    } label: { Label("Play", systemImage: "speaker.wave.2.fill") }
                        .buttonStyle(.tvSecondary)
                    Button { UIPasteboard.general.string = slot.output } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(.tvSecondary)
                }
            } else if model.pack == .ready || model.pack == .checking {
                ProgressView().accessibilityLabel("Translating")
            } else if model.pack == .needsDownload {
                Text("Download Japanese above to translate on this phone.").font(.tvBody).foregroundStyle(Color.tvAmber)
            } else {
                Text("Translation is not available on this device.").font(.tvBody).foregroundStyle(Color.tvAmber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(fill: .tvAccentSurface, border: .tvAccent.opacity(0.6), padding: 16)
    }
}

/// VisionKit live text. Scans only while `isActive`; it stops when the tab, segment or app is left.
private struct LiveTextScanner: UIViewControllerRepresentable {
    let isActive: Bool
    let onTap: (String) -> Void
    let onError: (String?) -> Void

    func makeUIViewController(context: Context) -> ScannerHost {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.text(languages: ["ja", "en"])],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        let host = ScannerHost(scanner: scanner)
        host.onError = onError
        return host
    }

    func updateUIViewController(_ host: ScannerHost, context: Context) {
        context.coordinator.onTap = onTap
        host.onError = onError
        host.isActive = isActive
    }

    static func dismantleUIViewController(_ host: ScannerHost, coordinator: Coordinator) {
        host.isActive = false
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onTap: (String) -> Void
        init(onTap: @escaping (String) -> Void) { self.onTap = onTap }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case .text(let text) = item { onTap(text.transcript) }
        }
    }

    /// Holds the scanner and runs it only while wanted and on screen: SwiftUI may not update a
    /// hidden tab, so leaving the screen also stops it.
    final class ScannerHost: UIViewController {
        let scanner: DataScannerViewController
        var onError: (String?) -> Void = { _ in }
        var isActive = false { didSet { if isActive != oldValue { apply() } } }
        private var isOnScreen = false

        init(scanner: DataScannerViewController) {
            self.scanner = scanner
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isOnScreen = true
            apply()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isOnScreen = false
            apply()
        }

        private func apply() {
            let wanted = isActive && isOnScreen
            if wanted, !scanner.isScanning {
                do {
                    try scanner.startScanning()
                    report(nil)
                } catch {
                    report("The camera could not start. \(Self.describe(error))")
                }
            } else if !wanted, scanner.isScanning {
                scanner.stopScanning()
            }
        }

        /// Reported after the current SwiftUI update, which may be the one that called `apply()`.
        private func report(_ message: String?) {
            let onError = onError
            Task { @MainActor in onError(message) }
        }

        private static func describe(_ error: any Error) -> String {
            switch error as? DataScannerViewController.ScanningUnavailable {
            case .cameraRestricted: return "Allow camera access for Travalo in iOS Settings."
            case .unsupported: return "This device cannot scan text live."
            default: return "Try again in a moment, or read text from a photo."
            }
        }
    }
}
