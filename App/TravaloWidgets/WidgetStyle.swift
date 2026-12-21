import SwiftUI

// The app's dark palette (docs/ARCHITECTURE.md "Look"), for the widgets and the Live Activity.

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255, opacity: 1)
    }

    /// A line colour such as `"#FF9500"`; nil when it does not read as one.
    init?(hexString: String?) {
        guard var text = hexString?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(rgb: value)
    }

    static let wPage = Color(rgb: 0x11141B)
    static let wCard = Color(rgb: 0x1B1F2A)
    static let wBorder = Color(rgb: 0x2C3140)
    static let wRaised = Color(rgb: 0x2F3545)
    static let wText = Color(rgb: 0xF4F5F7)
    static let wSecondary = Color(rgb: 0xA7AEBD)
    static let wAccent = Color(rgb: 0x2F6FED)
    static let wAccentText = Color(rgb: 0x7FB2FF)
    static let wAccentSurface = Color(rgb: 0x172848)
    static let wGreen = Color(rgb: 0x4ADE80)
    static let wWarning = Color(rgb: 0xFF8A6B)
    static let wAmber = Color(rgb: 0xFFC247)
}

extension Font {
    /// Rounded, bold numerals for clock times.
    static func wTime(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }
}

/// "NEXT", "TONIGHT": the small capitals line at the top of a widget.
struct Overline: View {
    var text: String
    var color: Color = .wAccentText

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

extension View {
    /// The widget card: dark in every appearance (the app is dark only).
    func widgetCard() -> some View {
        containerBackground(for: .widget) { Color.wCard }
            .environment(\.colorScheme, .dark)
    }
}
