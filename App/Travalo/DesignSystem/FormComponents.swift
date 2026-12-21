import SwiftUI

// The pieces every input sheet is built from, in the Settings card style: a sheet scaffold, cards
// (`SettingsCard`), labelled fields in a page-coloured well, toggles, steppers, choice chips and
// problem notes. Sheets keep their own state and saving; only the look is shared.

// MARK: - Sheet

/// A form sheet: title, Cancel and a confirm button in the bar, the cards in a scroll view that
/// lets the keyboard go with a drag.
struct FormSheet<Content: View>: View {
    let title: String
    var confirmTitle: String? = "Save"
    var confirmDisabled = false
    var cancelTitle = "Cancel"
    var onConfirm: () -> Void = {}
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .padding(16)
                    .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(Color.tvText)
            .pageBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(cancelTitle) { dismiss() } }
                if let confirmTitle {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(confirmTitle, action: onConfirm).fontWeight(.semibold).disabled(confirmDisabled)
                    }
                }
            }
        }
        .presentationBackground(Color.tvPage)
    }
}

/// What the sheet is about, above its cards: the kind's icon, a title and a line under it.
struct FormContextHeader: View {
    let symbol: String
    var tint: Color = .tvAccentText
    let title: String
    var subtitle: String?

    var body: some View {
        HStack(spacing: 12) {
            KindBadge(symbol: symbol, tint: tint, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.tvHeadline).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
                if let subtitle { Text(subtitle).tvSecondaryText() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Fields

extension View {
    /// The input well: page colour, a hairline border, azure while focused, warning when flagged.
    func tvField(focused: Bool = false, flagged: Bool = false, vertical: CGFloat = 11, horizontal: CGFloat = 12) -> some View {
        padding(.vertical, vertical).padding(.horizontal, horizontal)
            .background(Color.tvPage, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(flagged ? Color.tvWarning : (focused ? Color.tvAccentText.opacity(0.8) : Color.tvBorder),
                                  lineWidth: focused || flagged ? 1.5 : 1)
            }
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// A grey placeholder for a text field.
func tvPrompt(_ text: String) -> Text { Text(text).foregroundStyle(Color.tvSecondary.opacity(0.5)) }

/// A label above an input, with an optional hint under it.
struct FormField<Content: View>: View {
    let label: String
    var hint: String?
    var optional = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label).tvOverline()
                if optional { Text("Optional").font(.caption2).foregroundStyle(Color.tvSecondary.opacity(0.7)) }
            }
            .accessibilityHidden(true)
            content
            if let hint {
                Text(hint).font(.caption).foregroundStyle(Color.tvSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A switch with a title and an optional explanation, in the house tint.
struct FormToggle: View {
    let title: String
    var detail: String?
    var symbol: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(Color.tvSecondary).frame(width: 20).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.tvBody).foregroundStyle(Color.tvText)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Color.tvSecondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        .tint(Color.tvAccent)
    }
}

/// A number with − and + buttons, and optional quick choices under it ("30 min", "1 h"…).
/// VoiceOver adjusts it by swiping up and down.
struct FormStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    var presets: [Int] = []
    let text: (Int) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).tvOverline()
                    Text(text(value)).font(.tvTime(.title3)).monospacedDigit().foregroundStyle(Color.tvText)
                        .contentTransition(.numericText(value: Double(value)))
                }
                Spacer(minLength: 8)
                roundButton("minus", enabled: value > range.lowerBound) { change(-step) }
                roundButton("plus", enabled: value < range.upperBound) { change(step) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(text(value))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: change(step)
                case .decrement: change(-step)
                @unknown default: break
                }
            }
            if !presets.isEmpty {
                ChipFlow(spacing: 8) {
                    ForEach(presets, id: \.self) { preset in
                        Chip(title: text(preset), selected: value == preset) { withAnimation(.snappy) { value = preset } }
                    }
                }
            }
        }
    }

    private func change(_ delta: Int) {
        withAnimation(.snappy) { value = min(max(value + delta, range.lowerBound), range.upperBound) }
    }

    private func roundButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(.body).weight(.bold))
                .foregroundStyle(enabled ? Color.tvAccentText : Color.tvSecondary.opacity(0.4))
                .frame(width: 44, height: 44)
                .background(Color.tvRaised, in: Circle())
                .overlay { Circle().strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// One choice among a few, as a row of chips with icons ("Plan", "Activity"…).
struct ChoiceChips<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
        var symbol: String?
        var tint: Color = .tvAccentText
    }

    let options: [Option]
    @Binding var selection: Value

    var body: some View {
        ChipFlow(spacing: 8) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                Chip(title: option.title, symbol: option.symbol, tint: option.tint, selected: option.value == selection) {
                    withAnimation(.snappy) { selection = option.value }
                }
            }
        }
    }
}

/// A selectable capsule.
struct Chip: View {
    let title: String
    var symbol: String?
    var tint: Color = .tvAccentText
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).imageScale(.small).foregroundStyle(selected ? tint : Color.tvSecondary) }
                Text(title).lineLimit(1)
            }
            .font(.system(.subheadline).weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.tvText : Color.tvSecondary)
            .padding(.vertical, 9).padding(.horizontal, 13)
            .background(selected ? tint.opacity(0.16) : Color.tvPage, in: Capsule())
            .overlay { Capsule().strokeBorder(selected ? tint.opacity(0.7) : Color.tvBorder, lineWidth: 1) }
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lays chips out in rows, wrapping when the next one does not fit.
struct ChipFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

/// A row with a title on the left and a control (a menu, a date picker) on the right.
struct FormRow<Trailing: View>: View {
    let title: String
    var symbol: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(Color.tvSecondary).frame(width: 20).accessibilityHidden(true)
            }
            Text(title).font(.tvBody).foregroundStyle(Color.tvText)
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 44)
    }
}

/// Why the sheet cannot save yet.
struct FormProblem: View {
    let text: String

    var body: some View {
        Label {
            Text(text).font(.tvCaption).foregroundStyle(Color.tvText).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.tvWarning)
        }
        .card(fill: Color.tvWarning.opacity(0.08), border: Color.tvWarning.opacity(0.5), padding: 12)
    }
}

/// A quiet explanation with an icon, inside a card.
struct FormNote: View {
    let symbol: String
    let text: String
    var tint: Color = .tvAccentText

    var body: some View {
        Label {
            Text(text).font(.tvCaption).foregroundStyle(Color.tvSecondary).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
    }
}

/// A date and, optionally, a time, shown the app's way: "21 Nov 2026" and "9:40 AM".
/// Two pickers on one value, because no single locale writes the date day-first and the
/// time in 12-hour. The calendar and time zone come from the environment.
struct TripDateTimePicker: View {
    var label: String
    @Binding var selection: Date
    var withTime: Bool = true
    var range: PartialRangeFrom<Date>? = nil

    var body: some View {
        HStack(spacing: 8) {
            datePicker
                .environment(\.locale, Locale(identifier: "en_GB"))
            if withTime {
                DatePicker("\(label) time", selection: $selection, displayedComponents: .hourAndMinute)
                    .labelsHidden().fixedSize()
                    .environment(\.locale, Locale(identifier: "en_US"))
            }
        }
        .tint(Color.tvAccent)
    }

    @ViewBuilder private var datePicker: some View {
        if let range {
            DatePicker(label, selection: $selection, in: range, displayedComponents: .date).labelsHidden().fixedSize()
        } else {
            DatePicker(label, selection: $selection, displayedComponents: .date).labelsHidden().fixedSize()
        }
    }
}
