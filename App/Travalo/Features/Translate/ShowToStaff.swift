import SwiftUI

/// Full-screen large text, for turning the phone round and showing it to someone.
struct ShowToStaffView: View {
    let japanese: String
    var romaji: String = ""
    var english: String = ""
    let speaker: Speaker
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.tvPage.ignoresSafeArea()
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                Text(japanese)
                    .font(.system(size: 64, weight: .bold))
                    .minimumScaleFactor(0.3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.tvText)
                    .lineLimit(8)
                    .frame(maxWidth: .infinity)
                if !romaji.isEmpty {
                    Text(romaji).font(.title3).foregroundStyle(Color.tvAccentText).multilineTextAlignment(.center)
                }
                if !english.isEmpty {
                    Text(english).font(.callout).foregroundStyle(Color.tvSecondary).multilineTextAlignment(.center)
                }
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button { speaker.speak(japanese, japanese: true) } label: {
                        Label("Play", systemImage: "speaker.wave.2.fill")
                    }
                    .buttonStyle(.tvSecondary)
                    Button { dismiss() } label: { Text("Done") }
                        .buttonStyle(.tvPrimary)
                }
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; speaker.stop() }
    }
}
