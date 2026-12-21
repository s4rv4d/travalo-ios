import SwiftUI
import TripCore

/// A row showing a time zone, opening a searchable list. An empty string means "automatic" when allowed.
struct ZonePickerRow: View {
    let title: String
    @Binding var zone: String
    var automaticLabel: String?
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "globe").foregroundStyle(Color.tvSecondary).frame(width: 20).accessibilityHidden(true)
                Text(title).font(.tvBody).foregroundStyle(Color.tvText)
                Spacer(minLength: 8)
                Text(zone.isEmpty ? (automaticLabel ?? "Choose") : ZoneLabel.short(zone))
                    .font(.tvBody)
                    .foregroundStyle(zone.isEmpty ? Color.tvSecondary : Color.tvAccentText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                    .accessibilityHidden(true)
            }
            .tvField()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(zone.isEmpty ? (automaticLabel ?? "Not chosen") : zone.replacingOccurrences(of: "_", with: " "))
        .accessibilityHint("Opens the list of time zones")
        .sheet(isPresented: $showing) { ZoneList(zone: $zone, automaticLabel: automaticLabel) }
    }
}

/// A time zone as a short label: the zone's city and its abbreviation on the given date,
/// "Qatar · UTC+3", "Tokyo · UTC+9", "London · UTC".
enum ZoneLabel {
    /// "UTC+9", the same style as the detail screens (`LocalTime.zoneLabel`).
    static func offsetLabel(_ identifier: String, on date: Date = Date()) -> String {
        guard TimeZone(identifier: identifier) != nil else { return "" }
        return LocalTime(instant: date, zone: identifier)?.zoneLabel ?? ""
    }

    static func short(_ identifier: String, on date: Date = Date()) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier.replacingOccurrences(of: "_", with: " ") }
        let city = identifier.split(separator: "/").last.map(String.init)?.replacingOccurrences(of: "_", with: " ") ?? identifier
        let offset = offsetLabel(identifier, on: date)
        return offset.isEmpty || offset == city ? city : "\(city) · \(offset)"
    }
}

/// A compact chip showing a time zone next to a date and time; tapping opens the zone list.
/// `flagged` draws it in the warning colour (the zone was guessed and needs a look).
struct ZoneChip: View {
    @Binding var zone: String
    var automaticLabel: String?
    var flagged = false
    /// The moment the zone is shown for (abbreviations change with daylight saving).
    var date: Date = Date()
    /// Called after the person picks a zone (also when they pick the one already set).
    var onPick: () -> Void = {}
    /// Show only the abbreviation ("UTC+9") when there is one, to fit beside a date and time.
    var compact = false
    @State private var showing = false

    private var text: String {
        if zone.isEmpty { return automaticLabel ?? "Time zone" }
        if compact, TimeZone(identifier: zone) != nil { return ZoneLabel.offsetLabel(zone, on: date) }
        return ZoneLabel.short(zone, on: date)
    }

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 4) {
                Image(systemName: flagged ? "exclamationmark.circle.fill" : "globe").imageScale(.small)
                Text(text).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.system(.subheadline).weight(.medium))
            .foregroundStyle(flagged ? Color.tvWarning : Color.tvAccentText)
            .padding(.vertical, 7).padding(.horizontal, 10)
            .background(flagged ? Color.tvWarning.opacity(0.14) : Color.tvRaised, in: Capsule())
            .overlay { if flagged { Capsule().strokeBorder(Color.tvWarning.opacity(0.6), lineWidth: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Time zone: \(zone.isEmpty ? (automaticLabel ?? "not set") : zone.replacingOccurrences(of: "_", with: " "))")
        .accessibilityHint(flagged ? "Guessed. Opens the list of time zones to check it." : "Opens the list of time zones")
        .sheet(isPresented: $showing) {
            ZoneList(zone: Binding(get: { zone }, set: { zone = $0; onPick() }), automaticLabel: automaticLabel)
        }
    }
}

struct ZoneList: View {
    @Binding var zone: String
    var automaticLabel: String?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private static let all = TimeZone.knownTimeZoneIdentifiers.sorted()

    var body: some View {
        NavigationStack {
            List {
                if let automaticLabel, query.isEmpty {
                    Button { zone = ""; dismiss() } label: { row(automaticLabel, selected: zone.isEmpty) }
                }
                ForEach(filtered, id: \.self) { id in
                    Button { zone = id; dismiss() } label: { row(id.replacingOccurrences(of: "_", with: " "), selected: id == zone) }
                }
            }
            .searchable(text: $query, prompt: "Search time zones")
            .tvForm()
            .navigationTitle("Time zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationBackground(Color.tvPage)
    }

    private var filtered: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
        return q.isEmpty ? Self.all : Self.all.filter { $0.lowercased().contains(q) }
    }

    private func row(_ text: String, selected: Bool) -> some View {
        HStack {
            Text(text).foregroundStyle(Color.tvText)
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(Color.tvAccentText) }
        }
    }
}
