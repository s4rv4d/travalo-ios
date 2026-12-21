import SwiftUI

/// Onboarding's first screens: a few pages over photos, then "Get started".
struct WelcomePager: View {
    var onStart: () -> Void
    var onDemo: () -> Void

    private struct Page: Identifiable {
        let id: Int
        let photo: OnboardingPhoto
        let overline: String
        let title: String
        let points: [(String, String)]
    }

    private let pages: [Page] = [
        Page(id: 0, photo: .tower, overline: "Welcome to Travalo", title: "Your whole trip,\nin your pocket", points: [
            ("Know what's next.", "A time-by-time plan for every day."),
            ("Get there.", "Step-by-step journeys with lines, platforms and exits."),
            ("Carry nothing.", "Bookings and tickets, offline."),
        ]),
        Page(id: 1, photo: .alley, overline: "Built from your bookings", title: "Add your documents,\nwe lay out the days", points: [
            ("Any format.", "PDFs, screenshots or a pasted email."),
            ("You check it.", "Nothing is saved until it looks right to you."),
        ]),
        Page(id: 2, photo: .train, overline: "On the day", title: "Every journey,\nstep by step", points: [
            ("On the map.", "Each step of the day, with the walk and the ride."),
            ("No signal needed.", "Everything stays on your phone."),
        ]),
        Page(id: 3, photo: .torii, overline: "Kept safe", title: "Yours on every\nphone you sign in to", points: [
            ("Synced.", "Your trip is saved to your account."),
            ("Private stays private.", "Door codes and private notes stay on this phone. Imported documents are read and backed up to your account, so keep passports and visa QR codes out."),
        ]),
    ]

    @State private var index = 0

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(pages) { page in
                PhotoBackdrop(photo: page.photo, solidFrom: 0.86)
                    .opacity(page.id == index ? 1 : 0)
            }
            .animation(.easeInOut(duration: 0.6), value: index)

            VStack(alignment: .leading, spacing: 10) {
                progressBars
                PhotoCredit(photo: pages[index].photo)
                    .id(index)
                    .transition(.opacity)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            TabView(selection: $index) {
                ForEach(pages) { page in
                    pageText(page).tag(page.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .padding(.bottom, 150)
            .padding(.top, 60)

            VStack(spacing: 12) {
                Spacer()
                Button(index == pages.count - 1 ? "Get started" : "Continue") {
                    if index < pages.count - 1 { withAnimation { index += 1 } } else { onStart() }
                }
                .buttonStyle(.tvPrimary)
                Button("Try the demo trip", action: onDemo)
                    .font(.system(.footnote).weight(.semibold))
                    .foregroundStyle(Color.tvSecondary)
                    .frame(minHeight: 32)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .foregroundStyle(Color.tvText)
        .background(Color.tvPage.ignoresSafeArea())
    }

    private var progressBars: some View {
        HStack(spacing: 6) {
            ForEach(pages) { page in
                Capsule().fill(page.id <= index ? Color.white : Color.white.opacity(0.28)).frame(height: 4)
            }
            Text("\(index + 1) of \(pages.count)")
                .font(.system(.footnote).weight(.bold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.leading, 6)
        }
        .animation(.snappy, value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1) of \(pages.count)")
    }

    private func pageText(_ page: Page) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer(minLength: 0)
            Text(page.overline.uppercased())
                .font(.system(.footnote).weight(.bold)).tracking(1.2)
                .foregroundStyle(Color.tvAccentText)
            Text(page.title)
                .font(.system(size: 36, weight: .bold))
                .lineSpacing(-2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(page.points.enumerated()), id: \.offset) { _, point in
                    Text("\(Text(point.0).fontWeight(.bold)) \(Text(point.1).foregroundStyle(Color.tvText.opacity(0.85)))")
                        .font(.system(.body))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
