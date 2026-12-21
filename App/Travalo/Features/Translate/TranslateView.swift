import SwiftUI
import Translation
import TripCore

/// The Translate tab: type, camera, phrases and common words, all on-device.
struct TranslateView: View {
    typealias Mode = TranslateModel.Mode

    /// One for the app's lifetime (made in `TravaloApp`), so nothing is rebuilt with the tab bar and
    /// the segments keep their state.
    @Environment(TranslateModel.self) private var model
    @Environment(Speaker.self) private var speaker
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase
    @State private var staff: StaffContent?
    @State private var showSettings = false

    struct StaffContent: Identifiable {
        let id = UUID()
        var japanese: String
        var romaji = ""
        var english = ""
    }

    /// The tab is on screen and the app in front.
    private var isShowing: Bool { navigation.tab == .translate && scenePhase == .active }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    PackStatusCard(model: model)
                    Picker("Mode", selection: $model.mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch model.mode {
                    case .type:
                        TypeTranslateView(model: model, speaker: speaker) { staff = $0 }
                    case .camera:
                        CameraTranslateView(model: model, speaker: speaker, isActive: isShowing && staff == nil)
                    case .phrases:
                        PhrasesView(model: model, speaker: speaker) { staff = $0 }
                    case .words:
                        WordsView(speaker: speaker, query: $model.wordsQuery) { staff = $0 }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .pageBackground()
            .navigationTitle("Translate")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    OfflinePill(state: model.pack)
                }
                SettingsButton(isPresented: $showSettings)
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
        // Only the language download uses SwiftUI's session (it alone can show the system's download
        // sheet). Translations reuse the model's installed-language sessions.
        .translationTask(model.downloadConfiguration, action: TranslateModel.downloadAction(model))
        // Showing the tab or coming back to the app: check the pack, warm the session, and send
        // anything that waited or was cancelled.
        // The pack is checked on appear either way (an alert can keep the scene inactive).
        .task(id: isShowing) {
            if isShowing { await model.resume() } else { await model.refreshPack() }
        }
        #if DEBUG
        // `-TravaloScreenshot phraseCard`: the full-screen card for one word.
        .task {
            guard DebugScreenshot.current == .phraseCard else { return }
            try? await Task.sleep(for: .milliseconds(1200))
            if let word = JapaneseWords.all.first(where: { $0.id == "excuse-me" }) {
                staff = .init(japanese: word.japanese, romaji: word.romaji, english: word.english)
            }
        }
        #endif
        .fullScreenCover(item: $staff) { content in
            ShowToStaffView(japanese: content.japanese, romaji: content.romaji, english: content.english, speaker: speaker)
        }
    }
}

// MARK: - Status

/// The "Offline ready" pill.
struct OfflinePill: View {
    let state: PackState

    var body: some View {
        switch state {
        case .ready: Pill(text: "Offline ready", color: .tvGreen, icon: "checkmark.circle.fill")
        case .needsDownload: Pill(text: "Needs download", color: .tvAmber, icon: "arrow.down.circle.fill")
        case .unsupported: Pill(text: "Unavailable", color: .tvWarning, icon: "exclamationmark.triangle.fill")
        case .checking: Pill(text: "Checking", color: .tvSecondary, icon: nil)
        }
    }
}

/// Language pack status, with the download button when Japanese is not on the phone yet.
private struct PackStatusCard: View {
    @Bindable var model: TranslateModel

    var body: some View {
        switch model.pack {
        case .ready:
            EmptyView()
        case .checking:
            EmptyView()
        case .needsDownload:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Color.tvAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download Japanese for offline use").font(.tvHeadline).foregroundStyle(Color.tvText)
                        Text("About 100 MB. Do this on Wi-Fi before you fly, then translation works with no signal.")
                            .tvSecondaryText().fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let message = model.downloadMessage, !message.isEmpty {
                    Text(message).font(.tvBody).foregroundStyle(Color.tvAmber).fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    model.downloadPack()
                } label: {
                    HStack {
                        if model.isDownloading {
                            ProgressView().tint(.white).accessibilityLabel("Downloading Japanese")
                        }
                        Text(model.isDownloading ? "Downloading" : "Download Japanese")
                    }
                }
                .buttonStyle(.tvPrimary)
                .disabled(model.isDownloading)
            }
            .card(fill: .tvCard, border: .tvAmber.opacity(0.5), padding: 16)
        case .unsupported:
            Text("On-device translation is not available on this device. Phrases still work.")
                .tvSecondaryText().card(padding: 14)
        }
    }
}

/// "English  ⇄  日本語 Japanese".
struct LanguageBar: View {
    let direction: TranslateDirection
    let swap: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Text(direction.sourceName).frame(maxWidth: .infinity)
            Button { withAnimation(.snappy) { swap() } } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.tvText)
                    .frame(width: 44, height: 44)
                    .background(Color.tvRaised, in: Circle())
            }
            .accessibilityLabel("Swap languages")
            Text(direction.targetName).frame(maxWidth: .infinity)
        }
        .font(.tvHeadline)
        .foregroundStyle(Color.tvText)
        .padding(8)
        .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
    }
}

// MARK: - Type

private struct TypeTranslateView: View {
    @Bindable var model: TranslateModel
    let speaker: Speaker
    let showStaff: (TranslateView.StaffContent) -> Void
    @FocusState private var focused: Bool
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            LanguageBar(direction: model.typed.direction) { model.swap() }

            VStack(alignment: .leading, spacing: 8) {
                Text(model.typed.direction.sourceOverline).tvOverline()
                TextField("Type something to translate", text: $model.typed.input, axis: .vertical)
                    .font(.system(.title3).weight(.semibold))
                    .foregroundStyle(Color.tvText)
                    .lineLimit(1...6)
                    .focused($focused)
                    .submitLabel(.done)
                    .autocorrectionDisabled(model.typed.direction == .jaToEn)
                    .onSubmit { model.translateTyped() }
                if !model.typed.input.isEmpty {
                    HStack {
                        Spacer()
                        Button { model.clearTyped() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.tvSecondary)
                        }
                        .accessibilityLabel("Clear")
                    }
                }
            }
            .card(padding: 16)
            // Translate shortly after typing stops (a request already on its way is not sent twice).
            .task(id: TypingKey(text: model.typed.input, direction: model.typed.direction)) {
                if !model.typed.trimmedInput.isEmpty {
                    try? await Task.sleep(for: .milliseconds(350))
                    if Task.isCancelled { return }
                }
                model.translateTyped()
            }

            resultCard

            HistorySection(model: model) { model.reuse($0) }
        }
    }

    private struct TypingKey: Hashable { var text: String; var direction: TranslateDirection }

    /// Waiting for a translation of what is typed now (not when nothing can arrive).
    private var isWaiting: Bool {
        let slot = model.typed
        guard !slot.trimmedInput.isEmpty, slot.failure == nil, slot.isStale else { return false }
        return model.pack == .ready || model.pack == .checking
    }

    private var packNotice: String? {
        switch model.pack {
        case .needsDownload: return "Download Japanese above to translate on this phone."
        case .unsupported: return "Translation is not available on this device. Phrases and Words still work."
        case .ready, .checking: return nil
        }
    }

    @ViewBuilder private var resultCard: some View {
        let slot = model.typed
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(slot.direction.targetOverline).font(.tvOverline).tracking(0.6).textCase(.uppercase)
                    .foregroundStyle(Color.tvAccentText)
                Spacer()
                if isWaiting {
                    ProgressView().controlSize(.small).accessibilityLabel("Translating")
                }
            }
            if let failure = slot.failure, !failure.isEmpty {
                Text(failure).font(.tvBody).foregroundStyle(Color.tvAmber).fixedSize(horizontal: false, vertical: true)
            } else if !slot.trimmedInput.isEmpty, !slot.outputMatchesInput, let packNotice {
                Text(packNotice).font(.tvBody).foregroundStyle(Color.tvAmber).fixedSize(horizontal: false, vertical: true)
            } else if slot.output.isEmpty {
                Text(isWaiting ? "Translating" : "The translation appears here.")
                    .font(.tvBody).foregroundStyle(Color.tvSecondary)
            } else {
                // Until the new translation arrives, the old one stays, dimmed.
                VStack(alignment: .leading, spacing: 10) {
                    Text(slot.output)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Color.tvText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.typedRomaji.isEmpty {
                        Text(model.typedRomaji).font(.tvBody).foregroundStyle(Color.tvSecondary).textSelection(.enabled)
                    }
                }
                .opacity(slot.isStale ? 0.45 : 1)
                .animation(.easeOut(duration: 0.15), value: slot.isStale)
                actions(slot)
            }
        }
        .card(fill: .tvAccentSurface, border: .tvAccent.opacity(0.6), padding: 16)
    }

    private func actions(_ slot: TranslationSlot) -> some View {
        // Save and Show to staff pair the result with the text it translates, so only while they match.
        let entry = slot.currentEntry
        let toJapanese = slot.outputDirection == .enToJa
        return VStack(spacing: 8) {
            if let entry, toJapanese {
                Button {
                    showStaff(.init(japanese: entry.target, romaji: model.typedRomaji, english: entry.source))
                } label: { Label("Show to staff", systemImage: "rectangle.expand.vertical") }
                    .buttonStyle(.tvPrimary)
            }
            HStack(spacing: 8) {
                Button {
                    speaker.speak(slot.output, japanese: toJapanese)
                } label: { Label("Play", systemImage: "speaker.wave.2.fill") }
                    .buttonStyle(.tvSecondary)
                Button {
                    UIPasteboard.general.string = slot.output
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(.tvSecondary)
                if let entry {
                    Button { model.toggleSaved(entry) } label: {
                        Label(model.isSaved(entry) ? "Saved" : "Save", systemImage: model.isSaved(entry) ? "star.fill" : "star")
                    }
                    .buttonStyle(.tvSecondary)
                }
            }
        }
    }
}

private struct HistorySection: View {
    @Bindable var model: TranslateModel
    let reuse: (TranslationEntry) -> Void
    @State private var confirmClear = false

    var body: some View {
        if !model.history.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Recent").tvOverline()
                    Spacer()
                    Button("Clear") { confirmClear = true }.font(.tvCaption).foregroundStyle(Color.tvAccentText)
                }
                VStack(spacing: 0) {
                    ForEach(Array(model.history.prefix(8).enumerated()), id: \.element.id) { index, entry in
                        Button { reuse(entry) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(entry.source).font(.tvBody).foregroundStyle(Color.tvText).lineLimit(2)
                                Spacer(minLength: 8)
                                Text(entry.target).font(.tvBody).foregroundStyle(Color.tvSecondary).lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                            }
                            .padding(.vertical, 11).padding(.horizontal, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < min(model.history.count, 8) - 1 { SettingsDivider() }
                    }
                }
                .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
                Text("Kept on this phone only.").tvSecondaryText()
            }
            .confirmationDialog("Clear recent translations?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear history", role: .destructive) { model.clearHistory() }
            }
        }
    }
}

// MARK: - Phrases

private struct PhrasesView: View {
    /// The search and the open row live in the model, so they survive switching segments.
    @Bindable var model: TranslateModel
    let speaker: Speaker
    let showStaff: (TranslateView.StaffContent) -> Void

    private var saved: [Phrase] { PhraseBook.all.filter { model.isFavourite($0) } }

    private func matches(_ phrase: Phrase, _ query: String) -> Bool {
        query.isEmpty || phrase.english.localizedCaseInsensitiveContains(query)
            || phrase.japanese.contains(query) || phrase.romaji.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        let query = model.phrasesQuery
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.tvSecondary)
                TextField("Search phrases", text: $model.phrasesQuery).foregroundStyle(Color.tvText)
                    .autocorrectionDisabled()
            }
            .padding(12)
            .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }

            if query.isEmpty, !saved.isEmpty || !model.savedEntries.isEmpty {
                section(title: "Saved", symbol: "star.fill") {
                    ForEach(saved) { phraseRow($0) }
                    ForEach(model.savedEntries) { entryRow($0) }
                }
            }
            ForEach(PhraseCategory.allCases) { category in
                let items = PhraseBook.phrases(in: category).filter { matches($0, query) }
                if !items.isEmpty {
                    section(title: category.title, symbol: category.symbol) {
                        ForEach(items) { phraseRow($0) }
                    }
                }
            }
        }
    }

    private func section<Content: View>(title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).tvOverline()
            VStack(spacing: 0) { content() }
                .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
    }

    private func toggle(_ id: String) {
        withAnimation(.snappy) { model.expandedPhrase = model.expandedPhrase == id ? nil : id }
    }

    private func phraseRow(_ phrase: Phrase) -> some View {
        PhraseRow(
            id: phrase.id, english: phrase.english, japanese: phrase.japanese, romaji: phrase.romaji,
            starred: model.isFavourite(phrase), expanded: model.expandedPhrase == phrase.id,
            toggleExpanded: { toggle(phrase.id) },
            toggleStar: { model.toggleFavourite(phrase) },
            speak: { speaker.speak(phrase.japanese, japanese: true) },
            show: { showStaff(.init(japanese: phrase.japanese, romaji: phrase.romaji, english: phrase.english)) })
    }

    private func entryRow(_ entry: TranslationEntry) -> some View {
        let id = entry.id.uuidString
        let romaji = Romaji.from(entry.japanese)
        return PhraseRow(
            id: id, english: entry.english, japanese: entry.japanese, romaji: romaji,
            starred: true, expanded: model.expandedPhrase == id,
            toggleExpanded: { toggle(id) },
            toggleStar: { model.toggleSaved(entry) },
            speak: { speaker.speak(entry.japanese, japanese: true) },
            show: { showStaff(.init(japanese: entry.japanese, romaji: romaji, english: entry.english)) })
    }
}

private struct PhraseRow: View {
    let id: String
    let english: String
    let japanese: String
    let romaji: String
    let starred: Bool
    let expanded: Bool
    let toggleExpanded: () -> Void
    let toggleStar: () -> Void
    let speak: () -> Void
    let show: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: toggleExpanded) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(english).font(.tvBody).foregroundStyle(Color.tvText).multilineTextAlignment(.leading)
                        Text(japanese).font(.system(.callout).weight(.medium)).foregroundStyle(Color.tvAccentText)
                            .multilineTextAlignment(.leading)
                        Text(romaji).font(.tvCaption).foregroundStyle(Color.tvSecondary).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button(action: toggleStar) {
                    Image(systemName: starred ? "star.fill" : "star")
                        .foregroundStyle(starred ? Color.tvAmber : Color.tvSecondary)
                        .frame(width: 36, height: 36)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(starred ? "Remove from saved" : "Save phrase")
            }
            if expanded {
                HStack(spacing: 8) {
                    Button(action: show) { Label("Show", systemImage: "rectangle.expand.vertical") }
                        .buttonStyle(.tvPrimary)
                    Button(action: speak) { Label("Speak", systemImage: "speaker.wave.2.fill") }
                        .buttonStyle(.tvSecondary)
                }
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 14)
        .overlay(alignment: .bottom) { SettingsDivider().padding(.leading, 14) }
    }
}
