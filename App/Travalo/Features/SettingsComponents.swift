import SwiftUI

/// A grouped Settings card: a tinted icon, a title, an optional status pill, then its rows.
struct SettingsCard<Content: View>: View {
    let icon: String
    let title: String
    var tint: Color = .tvAccentText
    var pill: (text: String, color: Color, icon: String?)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(.tvHeadline).foregroundStyle(Color.tvText)
                Spacer(minLength: 8)
                if let pill { Pill(text: pill.text, color: pill.color, icon: pill.icon) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .card(padding: 16)
    }
}

/// A label and a value (or pill) on one line, with an optional explanation under it.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String?
    var symbol: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(Color.tvSecondary).frame(width: 20)
                        .accessibilityHidden(true)
                }
                Text(title).font(.tvBody).foregroundStyle(Color.tvText)
                Spacer(minLength: 8)
                trailing
            }
            if let detail {
                Text(detail).tvSecondaryText().fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(title: String, detail: String? = nil, symbol: String? = nil) {
        self.init(title: title, detail: detail, symbol: symbol) { EmptyView() }
    }
}

/// A plain value for the right of a row.
struct SettingsValue: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.tvBody).foregroundStyle(Color.tvSecondary).multilineTextAlignment(.trailing)
    }
}

struct SettingsDivider: View {
    var body: some View { Rectangle().fill(Color.tvHairline).frame(height: 1) }
}

/// A full-width tappable row in a card ("Open iOS Settings", "Sync now").
struct SettingsAction: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 20)
                Text(title)
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
            }
            .font(.tvHeadline)
            .foregroundStyle(role == .destructive ? Color.tvWarning : Color.tvAccentText)
            .padding(.vertical, 11).padding(.horizontal, 12)
            .background(Color.tvRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }
}

enum SettingsLinks {
    static func openIOSSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}
