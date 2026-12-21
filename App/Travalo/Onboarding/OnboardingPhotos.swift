import SwiftUI

/// The photos behind onboarding (Wikimedia Commons, credited on screen as their licences ask).
enum OnboardingPhoto: String, CaseIterable {
    case tower = "onboard-1"
    case train = "onboard-2"
    case alley = "onboard-3"
    case fuji = "onboard-4"
    case torii = "onboard-5"

    var credit: String {
        switch self {
        case .tower: return "Photo: 밥풀떼기 · Wikimedia Commons · CC BY-SA 3.0"
        case .train: return "Photo: Ludger Heide · Wikimedia Commons · CC BY-SA 2.0"
        case .alley: return "Photo: NevinThompson · Wikimedia Commons · CC BY-SA 4.0"
        case .fuji: return "Photo: Douglas Perkins · Wikimedia Commons · CC BY 4.0"
        case .torii: return "Photo: Josep M. Gracia · Wikimedia Commons · CC BY-SA 4.0"
        }
    }
}

/// A full-screen photo that fades into the page colour towards the bottom, so text over it reads.
/// It drifts very slowly (not with Reduce Motion).
struct PhotoBackdrop: View {
    let photo: OnboardingPhoto
    /// Where the photo is fully covered by the page colour (0 top, 1 bottom).
    var solidFrom: CGFloat = 0.78
    var drifts = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoomed = false

    var body: some View {
        GeometryReader { geo in
            Image(photo.rawValue)
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(zoomed ? 1.08 : 1.0)
                .clipped()
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.35), location: 0),
                            .init(color: .black.opacity(0.05), location: 0.22),
                            .init(color: Color.tvPage.opacity(0.55), location: solidFrom * 0.62),
                            .init(color: Color.tvPage.opacity(0.94), location: solidFrom * 0.9),
                            .init(color: Color.tvPage, location: solidFrom),
                        ],
                        startPoint: .top, endPoint: .bottom)
                }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear {
            guard drifts, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 18).repeatForever(autoreverses: true)) { zoomed = true }
        }
    }
}

/// "Photo: … · Wikimedia Commons · licence", small, top right.
struct PhotoCredit: View {
    let photo: OnboardingPhoto

    var body: some View {
        Text(photo.credit)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.75))
            .shadow(color: .black.opacity(0.6), radius: 3)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
