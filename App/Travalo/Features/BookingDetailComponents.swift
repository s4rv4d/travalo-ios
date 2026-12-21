import SwiftUI
import TripCore
import UIKit

// The pieces of the booking detail screen: a hero card with the two ends of a trip (flight,
// stay, ride), and a two-column grid of facts. Same look as the step details (rounded bold
// times, overline labels, `tvPage` wells in a card).

// MARK: - Display text

enum DisplayText {
    private static let smallWords: Set<String> = ["of", "the", "and", "de", "la", "le", "du", "von", "van", "to", "at", "in"]

    /// For display only: "QATAR AIRWAYS" becomes "Qatar Airways". Text that already has a
    /// lowercase letter is left as it is, and so is a lone short word ("KLM", "ANA").
    /// Never use it on codes or references.
    static func titled(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: \.isLetter), !trimmed.contains(where: \.isLowercase) else { return trimmed }
        let words = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        if words.count == 1, words[0].count <= 3 { return trimmed }
        return words.enumerated().map { index, word in
            let lower = word.lowercased()
            if index > 0, smallWords.contains(lower) { return lower }
            // Capitalise after a hyphen or apostrophe too ("Saint-Denis", "O'Hare").
            var out = ""
            var startOfPart = true
            for ch in lower {
                out += startOfPart ? String(ch).uppercased() : String(ch)
                startOfPart = ch == "-" || ch == "'" || ch == "’" || ch == "/" || ch == "("
            }
            return out
        }.joined(separator: " ")
    }

    /// "Terminal 2" from "2", "T2" or "terminal 2".
    static func terminal(_ airport: Airport) -> String? {
        airport.terminalNumber.map { "Terminal " + $0 }
    }
}

// MARK: - Hero

/// One end of the hero: a big headline (airport code, place), the small name under it, the
/// time and date, an optional zone and a chip.
struct HeroSide {
    var caption: String?
    var headline: String?
    var headlineIsCode = false
    var name: String?
    var time: LocalTime?
    var timeNote: String?
    var was: LocalTime?
    var zone: String?
    var chip: String?
    var dayOffset = 0
}

struct BookingHero: View {
    let start: HeroSide
    var end: HeroSide?
    var symbol = "airplane"
    var middle: String?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize || end == nil {
                VStack(alignment: .leading, spacing: 14) {
                    side(start, alignment: .leading)
                    if end != nil { connectorRow }
                    if let end { side(end, alignment: .leading) }
                }
            } else if let end {
                HStack(alignment: .top, spacing: 4) {
                    side(start, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                    connector.frame(width: 66).padding(.top, start.headlineIsCode ? 16 : 22)
                    side(end, alignment: .trailing).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private var connector: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                line
                Image(systemName: symbol).font(.system(.footnote).weight(.semibold)).foregroundStyle(Color.tvAccentText)
                line
            }
            if let middle {
                Text(middle).font(.caption).foregroundStyle(Color.tvSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }

    private var connectorRow: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Color.tvAccentText).accessibilityHidden(true)
            if let middle { Text(middle).font(.tvCaption).foregroundStyle(Color.tvSecondary) }
        }
    }

    private var line: some View {
        Rectangle().fill(Color.tvBorder).frame(height: 1.5).frame(maxWidth: .infinity)
    }

    private func side(_ side: HeroSide, alignment: HorizontalAlignment) -> some View {
        let textAlignment: TextAlignment = alignment == .trailing ? .trailing : .leading
        let frameAlignment: Alignment = alignment == .trailing ? .trailing : .leading
        return VStack(alignment: alignment, spacing: 3) {
            if let caption = side.caption { Text(caption).tvOverline().padding(.bottom, 1) }
            if let headline = side.headline {
                Text(headline)
                    .font(side.headlineIsCode ? .system(size: 34, weight: .bold, design: .rounded) : .system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(Color.tvText).lineLimit(side.headlineIsCode ? 1 : 3).minimumScaleFactor(0.7)
                    .multilineTextAlignment(textAlignment)
            }
            if let name = side.name {
                Text(name).font(.tvCaption).foregroundStyle(Color.tvSecondary).multilineTextAlignment(textAlignment)
            }
            if side.headline != nil || side.name != nil { Spacer().frame(height: 10) }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text.clock(side.time?.timeText ?? "–", big: .system(.title, design: .rounded).weight(.bold),
                           small: .system(.footnote, design: .rounded).weight(.bold)).monospacedDigit()
                    .foregroundStyle(Color.tvText).lineLimit(1).minimumScaleFactor(0.7)
                if side.dayOffset > 0 {
                    Text("+\(side.dayOffset)").font(.system(.caption, design: .rounded).weight(.bold)).foregroundStyle(Color.tvAmber)
                        .accessibilityLabel(side.dayOffset == 1 ? "next day" : "\(side.dayOffset) days later")
                }
            }
            if let was = side.was {
                Text(was.timeText).font(.caption).strikethrough().foregroundStyle(Color.tvSecondary)
                    .accessibilityLabel("was \(was.timeText)")
            }
            Text(side.time?.dateText ?? side.timeNote ?? "Time not set")
                .font(.tvCaption).foregroundStyle(Color.tvSecondary)
            if let zone = side.zone {
                Text(zone).font(.caption2.weight(.semibold)).foregroundStyle(Color.tvSecondary)
            }
            if let chip = side.chip {
                Text(chip).font(.caption.weight(.semibold)).foregroundStyle(Color.tvText)
                    .padding(.vertical, 3).padding(.horizontal, 8)
                    .background(Color.tvRaised, in: Capsule())
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }
}

// MARK: - Facts

struct BookingFact: Identifiable {
    let label: String
    let value: String
    /// A code, in a monospaced face with a copy button.
    var isCode = false
    /// Takes both columns (long text).
    var wide = false
    var id: String { label }
}

/// Labelled facts, two to a row.
struct BookingFacts: View {
    let facts: [BookingFact]

    private var rows: [[BookingFact]] {
        var rows: [[BookingFact]] = []
        var pending: BookingFact?
        for fact in facts {
            if fact.wide {
                if let p = pending { rows.append([p]); pending = nil }
                rows.append([fact])
            } else if let p = pending {
                rows.append([p, fact]); pending = nil
            } else {
                pending = fact
            }
        }
        if let p = pending { rows.append([p]) }
        return rows
    }

    var body: some View {
        if !facts.isEmpty {
            VStack(spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        ForEach(row) { FactTile(fact: $0) }
                        if row.count == 1, row[0].wide == false { Color.clear.frame(maxWidth: .infinity) }
                    }
                }
            }
            .card(padding: 12)
        }
    }
}

private struct FactTile: View {
    let fact: BookingFact
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(fact.label).tvOverline()
                Text(fact.value)
                    .font(fact.isCode ? .system(.body, design: .monospaced).weight(.semibold) : .system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.tvText)
                    .lineLimit(fact.wide ? 6 : 2).minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: fact.wide)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if fact.isCode {
                Button(action: copy) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(.footnote).weight(.semibold))
                        .foregroundStyle(copied ? Color.tvGreen : Color.tvAccentText)
                        .frame(width: 32, height: 32)
                        .contentTransition(.symbolEffect(.replace))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Copied" : "Copy \(fact.label.lowercased())")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if copied {
                Text("Copied").font(.caption2.weight(.semibold)).foregroundStyle(Color.tvGreen)
                    .padding(.trailing, 10).padding(.bottom, 3).transition(.opacity)
            }
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }

    private func copy() {
        UIPasteboard.general.string = fact.value
        withAnimation(.snappy) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.snappy) { copied = false }
        }
    }
}
