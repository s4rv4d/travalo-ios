import SwiftUI

// MARK: - Skeleton

/// A moving highlight over placeholder shapes. With Reduce Motion it stays still.
private struct Shimmer: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                if active && !reduceMotion {
                    GeometryReader { geo in
                        let width = max(geo.size.width, 1)
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.16), .clear],
                            startPoint: .leading, endPoint: .trailing)
                            .frame(width: width * 0.55)
                            .offset(x: phase * width * 1.3 + width * 0.2)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                    .onAppear {
                        phase = -1
                        withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) { phase = 1 }
                    }
                }
            }
    }
}

extension View {
    /// Shows this view as a shimmering placeholder of its own shape while `active`: text becomes
    /// rounded bars (`redacted`), with a moving highlight that respects Reduce Motion.
    func skeleton(_ active: Bool = true) -> some View {
        redacted(reason: active ? .placeholder : [])
            .modifier(Shimmer(active: active))
            .allowsHitTesting(!active)
            .accessibilityElement(children: active ? .ignore : .contain)
            .accessibilityLabel(active ? Text("Loading") : Text(""))
    }
}

/// A rounded bar or block in the placeholder colour, for skeletons of things that have no text yet.
struct SkeletonBar: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 6

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.tvRaised)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

/// A card-shaped placeholder: a badge and two or three lines, like a booking or document row.
struct SkeletonCard: View {
    var lines = 2
    var badge = true

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if badge { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.tvRaised).frame(width: 36, height: 36) }
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBar(width: 170, height: 14)
                ForEach(1..<max(lines, 2), id: \.self) { index in
                    SkeletonBar(width: index == 1 ? 120 : 210, height: 10)
                }
            }
            Spacer(minLength: 0)
        }
        .card()
        .skeleton()
    }
}

/// Placeholder rows shaped like the step sheet's rows: a time, a node on the line, two lines of words.
struct StepRowsSkeleton: View {
    var rows = 3
    var title = "Planning your journey"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(title, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.system(.caption).weight(.semibold))
                .foregroundStyle(Color.tvAccentText)
                .padding(.leading, StepGrid.topContent)
                .padding(.bottom, 6)
            ForEach(0..<rows, id: \.self) { index in
                HStack(alignment: .top, spacing: 0) {
                    SkeletonBar(width: 36, height: 12).padding(.top, 18)
                        .frame(width: StepGrid.timeWidth - 6, alignment: .trailing)
                    ZStack(alignment: .top) {
                        Rectangle().fill(Color.tvRaised).frame(width: 3).padding(.top, index == 0 ? 20 : 0)
                        Circle().fill(Color.tvRaised).frame(width: 18, height: 18).padding(.top, 14)
                    }
                    .frame(width: StepGrid.topContent - StepGrid.timeWidth)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: index == 1 ? 120 : 180, height: 13)
                        SkeletonBar(width: index == 1 ? 200 : 140, height: 10)
                    }
                    .padding(.vertical, 14)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 56)
            }
        }
        .skeleton()
        .transition(.opacity)
    }
}

// MARK: - Small animations

/// A tick drawn from left to right.
struct CheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.minY + rect.height * 0.54))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.76))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.84, y: rect.minY + rect.height * 0.28))
        return path
    }
}

/// A tick that draws itself when it appears (instantly with Reduce Motion).
struct DrawnCheckmark: View {
    var color: Color = .tvGreen
    var lineWidth: CGFloat = 2.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0

    var body: some View {
        CheckmarkShape()
            .trim(from: 0, to: progress)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .onAppear {
                if reduceMotion { progress = 1 } else { withAnimation(.easeOut(duration: 0.45).delay(0.05)) { progress = 1 } }
            }
            .accessibilityHidden(true)
    }
}

/// A soft ring that breathes out from a node, for the step under way. Still with Reduce Motion.
struct PulsingRing: View {
    var color: Color = .tvAccent
    var size: CGFloat = 32
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .stroke(color.opacity(pulse ? 0 : 0.55), lineWidth: 2)
            .frame(width: size, height: size)
            .scaleEffect(pulse ? 1.6 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A small dot that pulses, for "this is happening now".
struct PulsingDot: View {
    var color: Color = .tvAccentText
    var size: CGFloat = 8

    var body: some View {
        ZStack {
            PulsingRing(color: color, size: size)
            Circle().fill(color).frame(width: size, height: size)
        }
        .frame(width: size * 2, height: size * 2)
    }
}

/// Fades and slides a row up into place when it first appears, a little after the one before it.
private struct SlideIn: ViewModifier {
    var index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.42, dampingFraction: 0.85).delay(min(Double(index), 10) * 0.045)) { shown = true }
            }
    }
}

extension View {
    func slideIn(index: Int) -> some View { modifier(SlideIn(index: index)) }
}
