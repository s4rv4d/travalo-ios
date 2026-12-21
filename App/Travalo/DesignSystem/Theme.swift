import SwiftUI

// MARK: - Colour tokens (dark only; values from docs/ARCHITECTURE.md "Look")

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1)
    }

    static let tvPage = Color(hex: 0x11141B)
    static let tvCard = Color(hex: 0x1B1F2A)
    static let tvBorder = Color(hex: 0x2C3140)
    static let tvRaised = Color(hex: 0x2F3545)
    static let tvHairline = Color(hex: 0x262B38)
    static let tvText = Color(hex: 0xF4F5F7)
    static let tvSecondary = Color(hex: 0xA7AEBD)
    static let tvAccent = Color(hex: 0x2F6FED)
    static let tvAccentText = Color(hex: 0x7FB2FF)
    static let tvAccentSurface = Color(hex: 0x172848)
    static let tvGreen = Color(hex: 0x4ADE80)
    static let tvWarning = Color(hex: 0xFF8A6B)
    /// "Check this route": a warning that is a prompt to look, not an error.
    static let tvAmber = Color(hex: 0xFFC247)

    // Quiet category tints for a step's icon (never for buttons or accents).
    static let tvKindFlight = Color(hex: 0x7FB2FF)
    static let tvKindStay = Color(hex: 0xB7A6FF)
    static let tvKindActivity = Color(hex: 0xFF8FAB)
    static let tvKindTransit = Color(hex: 0x62D0F5)
    static let tvKindWalk = Color(hex: 0x5FD9A8)
    static let tvKindPlan = Color(hex: 0xC3CAD9)
}

// MARK: - Text styles

extension Font {
    /// Rounded, bold numerals for clock times.
    static func tvTime(_ style: Font.TextStyle = .headline) -> Font {
        .system(style, design: .rounded).weight(.bold)
    }
    static let tvTitle = Font.system(.title2, design: .default).weight(.bold)
    static let tvHeadline = Font.system(.headline, design: .default)
    static let tvBody = Font.system(.body, design: .default)
    static let tvCaption = Font.system(.footnote, design: .default)
    static let tvOverline = Font.system(.caption, design: .default).weight(.semibold)
}

extension View {
    func tvTimeStyle(_ style: Font.TextStyle = .headline, color: Color = .tvText) -> some View {
        font(.tvTime(style)).monospacedDigit().foregroundStyle(color)
    }

    func tvSecondaryText() -> some View {
        font(.tvCaption).foregroundStyle(Color.tvSecondary)
    }

    func tvOverline() -> some View {
        font(.tvOverline).textCase(.uppercase).tracking(0.6).foregroundStyle(Color.tvSecondary)
    }
}

// MARK: - Cards and buttons

struct CardModifier: ViewModifier {
    var fill: Color = .tvCard
    var border: Color = .tvBorder
    var dashed = false
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(border, style: StrokeStyle(lineWidth: 1, dash: dashed ? [5, 4] : []))
            }
    }
}

extension View {
    func card(fill: Color = .tvCard, border: Color = .tvBorder, dashed: Bool = false, padding: CGFloat = 14) -> some View {
        modifier(CardModifier(fill: fill, border: border, dashed: dashed, padding: padding))
    }

    func pageBackground() -> some View {
        background(Color.tvPage.ignoresSafeArea())
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.tvHeadline)
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(Color.tvAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var fillsWidth = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.tvHeadline)
            .foregroundStyle(Color.tvAccentText)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background(Color.tvRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.tvBorder, lineWidth: 1)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var tvPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var tvSecondary: SecondaryButtonStyle { SecondaryButtonStyle() }
    static var tvSecondaryCompact: SecondaryButtonStyle { SecondaryButtonStyle(fillsWidth: false) }
}

/// A small coloured pill, for statuses.
struct Pill: View {
    var text: String
    var color: Color
    var icon: String?

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).imageScale(.small) }
            Text(text)
        }
        .font(.system(.caption, design: .default).weight(.semibold))
        .foregroundStyle(color)
        .padding(.vertical, 3)
        .padding(.horizontal, 8)
        .background(color.opacity(0.15), in: Capsule())
    }
}

/// A form-style screen background that matches the page colour.
extension View {
    func tvForm() -> some View {
        scrollContentBackground(.hidden).background(Color.tvPage.ignoresSafeArea())
    }
}
