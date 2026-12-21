import CoreLocation
import MapKit
import SwiftUI
import TripCore
import UIKit

// "Send bags ahead": a card on the check-out step and the stay's booking detail that opens a
// sheet with the drop-off time, a message for the host, booking links, nearby Yamato offices
// and an optional reminder. The logic lives in TripCore (`LuggageMoves`).

/// The button card that opens the sheet.
struct LuggageCard: View {
    let move: LuggageMove
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "suitcase.rolling.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.tvAccentText)
                    .frame(width: 30, height: 30)
                    .background(Color.tvAccentText.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send bags ahead").font(.tvHeadline).foregroundStyle(Color.tvText)
                    Text("To \(move.toCity) · drop by \(move.dropOffBy.timeText), \(move.dropOffDay.displayText)")
                        .tvSecondaryText().multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tvSecondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .card(padding: 16)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens help for forwarding your suitcases")
        .sheet(isPresented: $showing) { LuggageSheet(move: move) }
    }
}

/// Which moves have their reminder on (kept on the phone).
enum LuggageReminderSetting {
    private static let key = "TravaloLuggageReminders"

    static var enabled: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func set(_ id: String, on: Bool) {
        var ids = enabled
        if on { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(Array(ids).sorted(), forKey: key)
    }
}

struct LuggageSheet: View {
    let move: LuggageMove
    @Environment(TripStore.self) private var store
    @Environment(ReminderCoordinator.self) private var reminders
    @Environment(\.openURL) private var openURL
    @State private var finder = CourierFinder()
    @State private var copied = false
    @State private var reminderOn = false
    @State private var reminderNote: String?
    @State private var copiedCounter: String?

    var body: some View {
        FormSheet(title: "Send bags ahead", confirmTitle: nil, cancelTitle: "Done") {
            FormContextHeader(symbol: "suitcase.rolling.fill", title: "\(move.fromCity) to \(move.toCity)",
                              subtitle: "Yamato TA-Q-BIN, about a day in transit")
            SettingsCard(icon: "calendar.badge.clock", title: "When") {
                Text(LuggageMoves.summary(move)).font(.tvBody).foregroundStyle(Color.tvText)
                    .fixedSize(horizontal: false, vertical: true)
                reminderToggle
            }
            CourierSection(title: "Drop off near \(move.fromName)", icon: "arrow.up.bin", stayName: move.fromName,
                           lat: move.fromLat, lon: move.fromLon, section: finder.dropOff, showsCopy: false,
                           copiedCounter: copiedCounter, onCopy: copyAddress)
            FormProblem(text: LuggageMoves.hostWarning)
            SettingsCard(icon: "text.bubble", title: "Ask your host") {
                Text("A short English and Japanese message you can paste into the chat.").tvSecondaryText()
                Button { copyMessage() } label: {
                    Label(copied ? "Copied" : "Copy message to host", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.tvSecondary)
            }
            CourierSection(title: "Pick up near \(move.toName)", icon: "arrow.down.to.line", stayName: move.toName,
                           lat: move.toLat, lon: move.toLon, section: finder.pickUp, showsCopy: true,
                           copiedCounter: copiedCounter, onCopy: copyAddress,
                           intro: "If the host can't receive parcels, send it to one of these offices and collect it there.")
            SettingsCard(icon: "shippingbox.fill", title: "Book and drop off") {
                Button { openURL(LuggageMoves.bounceURL(for: move)) } label: {
                    Label("Book with Bounce", systemImage: "safari").frame(minHeight: 44)
                }
                .buttonStyle(.tvPrimary)
                Button { openURL(LuggageMoves.yamatoURL()) } label: {
                    Label("Yamato hands-free guide", systemImage: "book").frame(minHeight: 44)
                }
                .buttonStyle(.tvSecondary)
                FormNote(symbol: "yensign.circle", text: LuggageMoves.priceHint)
            }
        }
        .task { reminderOn = LuggageReminderSetting.enabled.contains(move.id) }
        .task { await finder.load(for: move) }
    }

    private func copyAddress(_ counter: CourierCounter) {
        UIPasteboard.general.string = LuggageCouriers.copyText(counter)
        copiedCounter = counter.id
        UIAccessibility.post(notification: .announcement, argument: "Address copied")
        Task { try? await Task.sleep(for: .seconds(2)); if copiedCounter == counter.id { copiedCounter = nil } }
    }

    // MARK: Reminder

    private var reminderToggle: some View {
        VStack(alignment: .leading, spacing: 6) {
            FormToggle(title: "Remind me at 5:00 PM", detail: "The day before check-out: drop bags at Yamato by 6 PM.",
                       symbol: "bell", isOn: Binding(get: { reminderOn }, set: { setReminder($0) }))
                .frame(minHeight: 44)
            if let reminderNote { Text(reminderNote).font(.caption).foregroundStyle(Color.tvWarning) }
        }
    }

    private func setReminder(_ on: Bool) {
        reminderOn = on
        LuggageReminderSetting.set(move.id, on: on)
        reminderNote = nil
        Task {
            if on, reminders.authorization == .notDetermined {
                await reminders.requestPermission(trip: store.trip)
            } else {
                await reminders.reschedule(trip: store.trip)
            }
            if on, !reminders.canSchedule { reminderNote = "Notifications are off for Travalo. Turn them on in iOS Settings." }
            else if on, LuggageMoves.reminder(for: move, now: Date()) == nil { reminderNote = "That time has already passed." }
        }
    }

    // MARK: Message

    private func copyMessage() {
        UIPasteboard.general.string = LuggageMoves.hostMessage(move)
        copied = true
        UIAccessibility.post(notification: .announcement, argument: "Message copied")
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }
}

/// One "near this stay" card: a small map, then the counters (or a loading / empty / no-pin state).
private struct CourierSection: View {
    let title: String
    let icon: String
    let stayName: String
    let lat: Double?
    let lon: Double?
    let section: CourierFinder.Section
    let showsCopy: Bool
    let copiedCounter: String?
    let onCopy: (CourierCounter) -> Void
    var intro: String?

    private var stay: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var body: some View {
        SettingsCard(icon: icon, title: title) {
            if let intro { Text(intro).tvSecondaryText() }
            if let stay {
                CourierMap(stay: stay, stayName: stayName, counters: section.counters)
                switch section.phase {
                case .idle, .loading:
                    HStack(spacing: 10) { ProgressView(); Text("Looking for courier counters…").tvSecondaryText() }
                        .frame(minHeight: 44)
                case .failed:
                    Text("The search did not work. Check the connection and reopen this sheet.").tvSecondaryText()
                case .loaded where section.counters.isEmpty:
                    Text("No courier counter found nearby — use Bounce, or ask your hotel front desk").tvSecondaryText()
                case .loaded:
                    VStack(spacing: 0) {
                        ForEach(Array(section.counters.enumerated()), id: \.element.id) { index, counter in
                            row(counter)
                            if index < section.counters.count - 1 { SettingsDivider() }
                        }
                    }
                }
            } else {
                Text("This stay has no map pin yet, so couriers cannot be searched. Ask the front desk, or use Bounce.")
                    .tvSecondaryText()
            }
        }
    }

    private func row(_ counter: CourierCounter) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: counter.kind.isCourier ? "shippingbox" : "storefront")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.tvAccentText)
                    .frame(width: 24, height: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(counter.name).font(.tvBody).foregroundStyle(Color.tvText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(counter.distanceText) from \(stayName)").font(.caption).foregroundStyle(Color.tvSecondary)
                    if !counter.kind.isCourier {
                        Text(counter.kind.label).font(.caption).foregroundStyle(Color.tvSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let phone = counter.phone, let url = URL(string: "tel:" + phone.filter { "+0123456789".contains($0) }) {
                        Link(destination: url) { Label(phone, systemImage: "phone").font(.caption) }
                            .foregroundStyle(Color.tvAccentText).frame(minHeight: 44, alignment: .leading)
                    }
                }
                Spacer(minLength: 8)
            }
            HStack(spacing: 8) {
                Button {
                    Directions.openAppleMaps(from: nil, fromName: nil,
                                             to: CLLocationCoordinate2D(latitude: counter.lat, longitude: counter.lon),
                                             toName: counter.name, mode: .walking)
                } label: { Label("Directions", systemImage: "figure.walk").frame(minHeight: 44) }
                    .buttonStyle(.tvSecondaryCompact)
                if showsCopy && counter.kind.isCourier {
                    Button { onCopy(counter) } label: {
                        Label(copiedCounter == counter.id ? "Copied" : "Copy address",
                              systemImage: copiedCounter == counter.id ? "checkmark" : "doc.on.doc")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.tvSecondaryCompact)
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
}

/// A non-interactive map: the stay pin and the counters around it.
private struct CourierMap: View {
    let stay: CLLocationCoordinate2D
    let stayName: String
    let counters: [CourierCounter]

    private var region: MKCoordinateRegion {
        let lats = [stay.latitude] + counters.map(\.lat), lons = [stay.longitude] + counters.map(\.lon)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max(0.008, (lats.max()! - lats.min()!) * 1.5),
                                    longitudeDelta: max(0.008, (lons.max()! - lons.min()!) * 1.5))
        return MKCoordinateRegion(center: center, span: span)
    }

    var body: some View {
        Map(position: .constant(.region(region)), interactionModes: []) {
            Marker(stayName, systemImage: "bed.double.fill", coordinate: stay).tint(.orange)
            ForEach(counters) { counter in
                Marker(counter.name, systemImage: counter.kind.isCourier ? "shippingbox.fill" : "storefront.fill",
                       coordinate: CLLocationCoordinate2D(latitude: counter.lat, longitude: counter.lon))
                    .tint(counter.kind.isCourier ? .blue : .gray)
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityLabel("Map of \(stayName) and nearby courier counters")
    }
}
