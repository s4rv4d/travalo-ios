import AVFoundation
import Foundation
import Observation
import SwiftUI
import Translation
import TripCore

enum PackState: Equatable {
    case checking
    /// Both directions are installed: translation works with no network.
    case ready
    case needsDownload
    case unsupported
}

enum Romaji {
    /// Latin transcription of Japanese text (on-device, from the system's transliteration).
    static func from(_ japanese: String) -> String {
        let latin = japanese.applyingTransform(.toLatin, reverse: false) ?? ""
        return latin.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            (0x3040...0x30FF).contains(s.value) || (0x4E00...0x9FFF).contains(s.value)
        }
    }
}

/// State of the Translate tab: the segment, the Type and Camera text with their results, the
/// searches, language packs, history and saved phrases. Owned by the app (one for its lifetime), so
/// switching segments or tabs loses nothing; the Type text and its result are also saved across
/// launches.
///
/// Translations run on `TranslationEngine` (one reused on-device session per direction). Only the
/// language download goes through SwiftUI's `.translationTask`, the one place that can show the
/// system's download sheet.
@MainActor
@Observable
final class TranslateModel {
    enum Mode: String, CaseIterable, Identifiable {
        case type = "Type", camera = "Camera", phrases = "Phrases", words = "Words"
        var id: String { rawValue }
    }

    enum Slot: Sendable { case type, camera }

    var mode: Mode = .type { didSet { if mode != oldValue { scheduleSave() } } }

    /// What is typed on the Type segment, and its translation.
    var typed = TranslationSlot() {
        didSet { if typed.saving(mode: "") != oldValue.saving(mode: "") { scheduleSave() } }
    }
    /// The camera text that was tapped, and its translation (separate from Type).
    private(set) var scanned = TranslationSlot()
    /// Lines read from a photo.
    var photoLines: [String] = []
    var photoMessage: String?
    var isReadingPhoto = false

    var wordsQuery = ""
    var phrasesQuery = ""
    var expandedPhrase: String?

    private(set) var pack: PackState = .checking
    private(set) var isDownloading = false
    private(set) var downloadMessage: String?
    /// Set only by the Download button; the view's `.translationTask` then prepares the pack.
    private(set) var downloadConfiguration: TranslationSession.Configuration?

    private(set) var history: [TranslationEntry] = []
    private(set) var savedEntries: [TranslationEntry] = []
    private(set) var favouriteIds: Set<String> = []

    @ObservationIgnored private let engine = TranslationEngine()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private var romajiCache: (source: String, romaji: String) = ("", "")
    /// Cancelled requests already sent again once (a second cancel waits for the next resume).
    @ObservationIgnored private var retried: Set<TranslationRequest> = []

    private let defaults = UserDefaults.standard
    private enum Key {
        static let history = "translate.history.v1"
        static let saved = "translate.saved.v1"
        static let favourites = "translate.favourites.v1"
    }

    init() {
        var persists = true
        #if DEBUG
        // Screenshots start from a known state and leave the saved one alone.
        if let shot = DebugScreenshot.current, shot.isTranslate { persists = false }
        #endif
        self.persists = persists

        history = decode(Key.history)
        savedEntries = decode(Key.saved)
        favouriteIds = Set(defaults.stringArray(forKey: Key.favourites) ?? [])

        #if DEBUG
        if let shot = DebugScreenshot.current {
            if shot.isWords { mode = .words }
            if shot == .phrasebookSearch { wordsQuery = "arigato" }
        }
        #endif
        if persists, let saved = TranslateSavedState.decode(defaults.data(forKey: TranslateSavedState.key)) {
            typed = TranslationSlot(restoring: saved)
            mode = Mode(rawValue: saved.mode) ?? .type
        }

        engine.wants = { [weak self] slot, id in self?.slot(slot).wants(id) ?? false }
        engine.deliver = { [weak self] slot, request, outcome in self?.finish(slot, request, outcome) }
    }

    var typedRomaji: String { romaji(for: typed) }
    var scannedRomaji: String { romaji(for: scanned) }

    private func romaji(for slot: TranslationSlot) -> String {
        guard slot.outputDirection == .enToJa, !slot.output.isEmpty else { return "" }
        if romajiCache.source != slot.output { romajiCache = (slot.output, Romaji.from(slot.output)) }
        return romajiCache.romaji
    }

    /// Requests can run: the pack is installed. While it is still being checked they wait.
    var canTranslate: Bool { pack == .ready }

    // MARK: Translating

    /// Translate what is typed (after the typing pause, or on Done). Safe to call repeatedly: a
    /// request already on its way or a result already showing is not sent again.
    func translateTyped() { send(.type) }

    func translateScanned() { send(.camera) }

    private func send(_ which: Slot) {
        // Nothing runs until the pack is installed; the download is only asked for on the button.
        guard canTranslate else {
            if slot(which).trimmedInput.isEmpty { mutate(which) { _ = $0.requestTranslation() } }
            return
        }
        var request: TranslationRequest?
        mutate(which) { request = $0.requestTranslation() }
        if let request { engine.send(which, request) }
    }

    func clearTyped() { typed.clear() }

    func swap() {
        typed.swap()
        translateTyped()
    }

    /// A Recent row: its stored translation shows at once, with no request.
    func reuse(_ entry: TranslationEntry) { typed.show(entry) }

    /// Camera text tapped: translated on its own, leaving the Type text alone.
    func pickScanned(_ text: String) {
        scanned.set(input: text, direction: Romaji.containsJapanese(text) ? .jaToEn : .enToJa)
        translateScanned()
    }

    /// The tab is showing (or the app came back): check the pack, warm the session, and send
    /// anything that was waiting or was cancelled.
    func resume() async {
        await refreshPack()
        guard canTranslate else { return }
        engine.warm(typed.direction)
        translateTyped()
        translateScanned()
    }

    private func finish(_ which: Slot, _ request: TranslationRequest, _ outcome: TranslationEngine.Outcome) {
        switch outcome {
        case .translated(let result):
            var answered: TranslationRequest?
            mutate(which) { answered = $0.accept(id: request.id, result: result) }
            guard let answered else { return }
            record(answered, result: result)
            if (which == .type && mode == .type) || (which == .camera && mode == .camera) {
                AccessibilityNotification.Announcement("Translation: \(result)").post()
            }
        case .cancelled:
            // Kept pending and sent again: once now if translation still works, else on the next
            // resume (showing the tab, coming back to the app) or typing pause.
            mutate(which) { $0.interrupted(id: request.id) }
            if canTranslate, retried.insert(request).inserted { send(which) }
        case .failed(let failure):
            mutate(which) { $0.fail(id: request.id, message: failure.message) }
            if failure.checksPack { Task { await refreshPack() } }
        }
    }

    private func slot(_ which: Slot) -> TranslationSlot { which == .type ? typed : scanned }

    private func mutate(_ which: Slot, _ change: (inout TranslationSlot) -> Void) {
        switch which {
        case .type: change(&typed)
        case .camera: change(&scanned)
        }
    }

    // MARK: Language packs

    /// Ask the system to download the Japanese pack (it shows its own confirmation sheet).
    func downloadPack() {
        guard !isDownloading else { return }
        isDownloading = true
        downloadMessage = nil
        if var configuration = downloadConfiguration {
            configuration.invalidate()
            downloadConfiguration = configuration
        } else {
            downloadConfiguration = TranslationSession.Configuration(source: TranslateDirection.enToJa.source,
                                                                     target: TranslateDirection.enToJa.target)
        }
    }

    /// The `.translationTask` action. Built outside the main actor so the session it is handed never
    /// leaves the task that runs it; only the outcome comes back.
    nonisolated static func downloadAction(_ model: TranslateModel) -> (TranslationSession) async -> Void {
        { session in
            var failure: String?
            do {
                try await session.prepareTranslation()
            } catch {
                let kind = TranslationEngine.classify(error)
                if kind != .cancelled { failure = kind.message }
            }
            await model.finishDownload(failure)
        }
    }

    private func finishDownload(_ failure: String?) async {
        downloadMessage = failure
        isDownloading = false
        await resume()
    }

    func refreshPack() async {
        let availability = LanguageAvailability()
        let forward = await availability.status(from: .init(identifier: "en"), to: .init(identifier: "ja"))
        let back = await availability.status(from: .init(identifier: "ja"), to: .init(identifier: "en"))
        let state: PackState
        switch (forward, back) {
        case (.installed, .installed): state = .ready
        case (.unsupported, _), (_, .unsupported): state = .unsupported
        default: state = .needsDownload
        }
        if state != .ready, engine.reset() {
            // Requests queued on the dropped sessions never finish: send them again when ready.
            for which in [Slot.type, .camera] {
                if let pending = slot(which).pending { mutate(which) { $0.interrupted(id: pending.id) } }
            }
        }
        pack = state
    }

    // MARK: Saving the Type text

    private func scheduleSave() {
        guard persists else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes the Type text, its result and the segment now (also when the app leaves the foreground).
    func saveNow() {
        guard persists else { return }
        saveTask?.cancel()
        saveTask = nil
        if let data = typed.saving(mode: mode.rawValue).encoded() {
            defaults.set(data, forKey: TranslateSavedState.key)
        }
    }

    // MARK: History and saved

    private func record(_ request: TranslationRequest, result: String) {
        let entry = TranslationEntry(direction: request.direction, source: request.text, target: result)
        history = TranslationHistory.recording(entry, in: history)
        encode(history, Key.history)
    }

    func clearHistory() {
        history = []
        encode(history, Key.history)
    }

    func isSaved(_ entry: TranslationEntry) -> Bool {
        savedEntries.contains { $0.source == entry.source && $0.direction == entry.direction }
    }

    func toggleSaved(_ entry: TranslationEntry) {
        if let index = savedEntries.firstIndex(where: { $0.source == entry.source && $0.direction == entry.direction }) {
            savedEntries.remove(at: index)
        } else {
            savedEntries.insert(entry, at: 0)
        }
        encode(savedEntries, Key.saved)
    }

    func isFavourite(_ phrase: Phrase) -> Bool { favouriteIds.contains(phrase.id) }

    func toggleFavourite(_ phrase: Phrase) {
        if favouriteIds.contains(phrase.id) { favouriteIds.remove(phrase.id) } else { favouriteIds.insert(phrase.id) }
        defaults.set(Array(favouriteIds).sorted(), forKey: Key.favourites)
    }

    private func decode(_ key: String) -> [TranslationEntry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([TranslationEntry].self, from: data)) ?? []
    }

    private func encode(_ entries: [TranslationEntry], _ key: String) {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}

/// Runs translations on installed languages with one long-lived `TranslationSession` per direction,
/// so each request reuses a loaded model instead of building a new session.
///
/// Each direction is a lane: a task that creates its session and works through a stream of
/// requests. The session is created and used only inside that task (it is not Sendable); requests
/// in and outcomes out are plain values, and outcomes are handled on the main actor.
@MainActor
final class TranslationEngine {
    enum Failure: Equatable, Sendable {
        case cancelled, notInstalled, unsupported, unidentified, nothing, other(String)

        var message: String {
            switch self {
            case .cancelled: return ""
            case .notInstalled: return "The Japanese language pack is not downloaded yet. Tap Download Japanese for offline use."
            case .unsupported: return "This phone cannot translate between English and Japanese on the device."
            case .unidentified: return "Could not tell which language that is."
            case .nothing: return "Nothing to translate."
            case .other(let detail): return "Could not translate that. \(detail)"
            }
        }

        /// The pack may have changed (removed in Settings, or not supported): check it again.
        var checksPack: Bool { self == .notInstalled || self == .unsupported }
    }

    enum Outcome: Sendable {
        case translated(String)
        case cancelled
        case failed(Failure)
    }

    private struct Job: Sendable {
        let slot: TranslateModel.Slot?   // nil: a warm-up, nobody waits for it
        let request: TranslationRequest
    }

    /// Whether a queued request is still wanted (checked just before it runs).
    var wants: @MainActor (TranslateModel.Slot, Int) -> Bool = { _, _ in true }
    var deliver: @MainActor (TranslateModel.Slot, TranslationRequest, Outcome) -> Void = { _, _, _ in }

    private var lanes: [TranslateDirection: (jobs: AsyncStream<Job>.Continuation, task: Task<Void, Never>)] = [:]
    private var warmed: Set<TranslateDirection> = []

    func send(_ slot: TranslateModel.Slot, _ request: TranslationRequest) {
        lane(request.direction).yield(Job(slot: slot, request: request))
    }

    /// Load the session's model once, with a tiny translation nobody waits for.
    func warm(_ direction: TranslateDirection) {
        guard !warmed.contains(direction) else { return }
        warmed.insert(direction)
        let text = direction == .enToJa ? "Hello" : "こんにちは"
        lane(direction).yield(Job(slot: nil, request: TranslationRequest(id: 0, text: text, direction: direction)))
    }

    /// Drop the sessions (the pack is gone or not ready); queued work is dropped with them. Returns
    /// whether there were any.
    @discardableResult
    func reset() -> Bool {
        let hadLanes = !lanes.isEmpty
        for lane in lanes.values {
            lane.jobs.finish()
            lane.task.cancel()
        }
        lanes = [:]
        warmed = []
        return hadLanes
    }

    private func lane(_ direction: TranslateDirection) -> AsyncStream<Job>.Continuation {
        if let lane = lanes[direction] { return lane.jobs }
        let (stream, continuation) = AsyncStream<Job>.makeStream()
        let wants: @MainActor @Sendable (Job) -> Bool = { [weak self] job in
            guard let self, let slot = job.slot else { return true }
            return self.wants(slot, job.request.id)
        }
        let deliver: @MainActor @Sendable (Job, Outcome) -> Void = { [weak self] job, outcome in
            guard let self, let slot = job.slot else { return }
            self.deliver(slot, job.request, outcome)
        }
        let task = Task.detached(priority: .userInitiated) {
            await Self.run(direction, jobs: stream, wants: wants, deliver: deliver)
        }
        lanes[direction] = (continuation, task)
        return continuation
    }

    private nonisolated static func run(_ direction: TranslateDirection, jobs: AsyncStream<Job>,
                                        wants: @MainActor @Sendable (Job) -> Bool,
                                        deliver: @MainActor @Sendable (Job, Outcome) -> Void) async {
        let session = TranslationSession(installedSource: direction.source, target: direction.target)
        for await job in jobs {
            // A request replaced while it waited (typing on) is skipped, not translated.
            guard await wants(job) else { continue }
            let outcome: Outcome
            do {
                outcome = .translated(try await session.translate(job.request.text).targetText)
            } catch {
                let failure = classify(error)
                outcome = failure == .cancelled ? .cancelled : .failed(failure)
            }
            await deliver(job, outcome)
            if Task.isCancelled { break }
        }
    }

    nonisolated static func classify(_ error: any Error) -> Failure {
        if error is CancellationError || TranslationError.alreadyCancelled ~= error { return .cancelled }
        if TranslationError.notInstalled ~= error { return .notInstalled }
        if TranslationError.unsupportedLanguagePairing ~= error || TranslationError.unsupportedSourceLanguage ~= error
            || TranslationError.unsupportedTargetLanguage ~= error { return .unsupported }
        if TranslationError.unableToIdentifyLanguage ~= error { return .unidentified }
        if TranslationError.nothingToTranslate ~= error { return .nothing }
        return .other(error.localizedDescription)
    }
}

/// Speaks text aloud, in a Japanese or English voice.
@MainActor
@Observable
final class Speaker {
    private let synthesizer = AVSpeechSynthesizer()
    private(set) var isSpeaking = false
    @ObservationIgnored private var poll: Task<Void, Never>?

    func speak(_ text: String, japanese: Bool) {
        synthesizer.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: japanese ? "ja-JP" : "en-US")
        utterance.rate = japanese ? 0.45 : AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
        isSpeaking = true
        poll?.cancel()
        poll = Task { [weak self] in
            while let self, self.synthesizer.isSpeaking {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
            }
            self?.isSpeaking = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }
}
