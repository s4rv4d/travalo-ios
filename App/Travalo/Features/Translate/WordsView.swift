import SwiftUI
import TripCore

/// The "Words" mode of the Translate tab: common Japanese words with their English meanings, by
/// situation. Tap to hear one, the menu (or a long press) copies it, shows it full screen or looks
/// it up on Jisho. All of it is bundled in code and speaks offline.
struct WordsView: View {
    let speaker: Speaker
    /// Kept by the model, so the search survives switching segments.
    @Binding var query: String
    let showStaff: (TranslateView.StaffContent) -> Void
    @State private var copiedId: String?
    @State private var playingId: String?
    @Environment(\.openURL) private var openURL

    init(speaker: Speaker, query: Binding<String>, showStaff: @escaping (TranslateView.StaffContent) -> Void) {
        self.speaker = speaker
        _query = query
        self.showStaff = showStaff
    }

    var body: some View {
        // Searched once per update (the keys are folded ahead of time), then grouped.
        let results = JapaneseWords.search(query)
        let groups = WordCategory.allCases.compactMap { category -> (WordCategory, [JapaneseWord])? in
            let items = results.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
        VStack(alignment: .leading, spacing: 16) {
            searchField
            if results.isEmpty {
                Text("No words match \"\(query)\". Try English, romaji or Japanese.")
                    .tvSecondaryText().card(padding: 14)
            } else {
                // Sections build as they scroll in.
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.0) { category, items in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(category.title, systemImage: category.symbol).tvOverline()
                                .accessibilityAddTraits(.isHeader)
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, word in
                                    row(word, isLast: index == items.count - 1)
                                }
                            }
                            .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
                        }
                    }
                }
            }
            sourcesFooter
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.tvSecondary)
            TextField("Search in English, romaji or Japanese", text: $query)
                .foregroundStyle(Color.tvText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.tvSecondary)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(12)
        .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
    }

    // MARK: Rows

    private func row(_ word: JapaneseWord, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Button {
                playingId = word.id
                speaker.speak(word.spoken, japanese: true)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(word.japanese)
                            .font(.system(.title3).weight(.semibold))
                            .foregroundStyle(Color.tvAccentText)
                        if playingId == word.id && speaker.isSpeaking {
                            Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(Color.tvAccentText)
                        }
                    }
                    Text(word.romaji).font(.tvBody).foregroundStyle(Color.tvText)
                    Text(word.english).font(.tvBody).foregroundStyle(Color.tvSecondary)
                    if let note = word.note {
                        Text(note).font(.tvCaption).foregroundStyle(Color.tvSecondary.opacity(0.85)).padding(.top, 1)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(word.spokenSummary)
            .accessibilityValue(word.japanese)
            .accessibilityHint("Plays the Japanese")
            .accessibilityAddTraits(.isButton)

            Menu {
                actions(word)
            } label: {
                Image(systemName: copiedId == word.id ? "checkmark" : "ellipsis")
                    .foregroundStyle(copiedId == word.id ? Color.tvGreen : Color.tvSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(word.english)")
        }
        .padding(.vertical, 6).padding(.leading, 14).padding(.trailing, 2)
        .contextMenu { actions(word) }
        .accessibilityAction(named: "Copy Japanese") { copy(word) }
        .accessibilityAction(named: "Show to someone") { show(word) }
        .overlay(alignment: .bottom) { if !isLast { SettingsDivider().padding(.leading, 14) } }
    }

    @ViewBuilder private func actions(_ word: JapaneseWord) -> some View {
        Button { show(word) } label: { Label("Show to someone", systemImage: "rectangle.expand.vertical") }
        Button { copy(word) } label: { Label("Copy Japanese", systemImage: "doc.on.doc") }
        if let url = word.jishoURL {
            Button { openURL(url) } label: { Label("Look up on Jisho", systemImage: "book") }
        }
    }

    private func copy(_ word: JapaneseWord) {
        UIPasteboard.general.string = word.japanese
        copiedId = word.id
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedId == word.id { copiedId = nil }
        }
    }

    private func show(_ word: JapaneseWord) {
        showStaff(.init(japanese: word.japanese, romaji: word.romaji, english: word.english))
    }

    // MARK: Sources

    private var sourcesFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Sources", systemImage: "link").tvOverline().accessibilityAddTraits(.isHeader)
            Text(JapaneseWords.sourceNote).tvSecondaryText()
            VStack(spacing: 0) {
                ForEach(Array(JapaneseWords.sources.enumerated()), id: \.element.id) { index, source in
                    Link(destination: source.url) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.title).font(.tvBody).foregroundStyle(Color.tvAccentText)
                                    .multilineTextAlignment(.leading)
                                Text(source.detail).tvSecondaryText().multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                        }
                        .padding(.vertical, 10).padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityHint("Opens in your browser")
                    if index < JapaneseWords.sources.count - 1 { SettingsDivider() }
                }
            }
            .background(Color.tvCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
            Text("Each word's menu has Look up on Jisho.").tvSecondaryText()
        }
        .padding(.top, 4)
    }
}
