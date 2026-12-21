import SwiftUI
import TripCore

/// How a piece of the line looks.
enum RailStyle: Equatable {
    /// A ride: solid and thick, in the line's colour.
    case ride(Color)
    /// A walk: dotted.
    case walk
    /// The main line between top-level steps: thin and neutral.
    case plain
    /// Free time: dashed and faint.
    case free
    /// A change between two rides: a short dotted piece.
    case transfer

    @MainActor
    static func own(_ step: DayStep) -> RailStyle {
        switch step.kind {
        case .leg(let leg, _, _):
            switch leg.kind {
            case .ride: return .ride(Color(hexString: leg.lineColor) ?? .tvAccent)
            case .walk: return .walk
            default: return .plain
            }
        case .transfer: return .transfer
        case .free: return .free
        default: return .plain
        }
    }

    var color: Color {
        switch self {
        case .ride(let color): return color
        case .walk, .transfer: return Color.tvSecondary.opacity(0.9)
        case .plain: return Color.tvBorder
        case .free: return Color.tvBorder
        }
    }

    var stroke: StrokeStyle {
        switch self {
        case .ride: return StrokeStyle(lineWidth: 6, lineCap: .butt)
        case .walk: return StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [0.1, 7])
        case .transfer: return StrokeStyle(lineWidth: 3, lineCap: .round, dash: [0.1, 5])
        case .plain: return StrokeStyle(lineWidth: 2.5)
        case .free: return StrokeStyle(lineWidth: 2, dash: [3, 4])
        }
    }
}

/// Everything the line beside one row needs. The main line (the trunk) runs at `mainX`; a
/// journey's legs sit on an inner line at `innerX` that branches off the trunk above the first
/// leg and joins it again below the last.
struct RailSpec: Equatable {
    var mainX: CGFloat
    var innerX: CGFloat
    /// Centre of the row's node, from the top of the row.
    var nodeY: CGFloat
    /// The trunk above and below the node (or straight through, for a child row).
    var mainAbove: RailStyle?
    var mainBelow: RailStyle?
    /// Inner line into this child's node: straight from the row above, or a curve off the trunk
    /// (`branchIn`) for the first child.
    var innerAbove: RailStyle?
    var branchIn = false
    /// Inner line out of this child: straight on, or a curve back to the trunk (`rejoin`).
    var innerBelow: RailStyle?
    var rejoin = false
    /// A ride child: its own colour from the node down to the alighting point, this far above
    /// the row's foot, where a ring is drawn.
    var ride: RailStyle?
    var alightFromBottom: CGFloat = 22
    /// The node of a child sits on the inner line; a top-level node on the trunk.
    var isChild = false
}

/// Draws a row's piece of the line, edge to edge, so rows of any height join without gaps.
struct RailCanvas: View {
    let spec: RailSpec

    var body: some View {
        Canvas { context, size in
            let h = size.height
            let s = spec
            func stroke(_ path: Path, _ style: RailStyle) {
                context.stroke(path, with: .color(style.color), style: style.stroke)
            }
            func line(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ style: RailStyle?) {
                guard let style, y1 > y0 else { return }
                var path = Path()
                path.move(to: CGPoint(x: x, y: y0))
                path.addLine(to: CGPoint(x: x, y: y1))
                stroke(path, style)
            }
            if s.isChild {
                // The trunk passes straight by.
                line(s.mainX, 0, h, s.mainAbove)
                if let style = s.innerAbove {
                    if s.branchIn {
                        var path = Path()
                        path.move(to: CGPoint(x: s.mainX, y: 0))
                        path.addCurve(to: CGPoint(x: s.innerX, y: s.nodeY),
                                      control1: CGPoint(x: s.mainX, y: s.nodeY * 0.75),
                                      control2: CGPoint(x: s.innerX, y: s.nodeY * 0.25))
                        stroke(path, style)
                    } else {
                        line(s.innerX, 0, s.nodeY, style)
                    }
                }
                var below = s.nodeY
                if let ride = s.ride {
                    let alight = h - s.alightFromBottom
                    line(s.innerX, s.nodeY, alight, ride)
                    below = alight
                }
                if let style = s.innerBelow {
                    if s.rejoin {
                        var path = Path()
                        path.move(to: CGPoint(x: s.innerX, y: below))
                        path.addCurve(to: CGPoint(x: s.mainX, y: h),
                                      control1: CGPoint(x: s.innerX, y: below + (h - below) * 0.75),
                                      control2: CGPoint(x: s.mainX, y: below + (h - below) * 0.25))
                        stroke(path, style)
                    } else {
                        line(s.innerX, below, h, style)
                    }
                }
                if let ride = s.ride {
                    let alight = h - s.alightFromBottom
                    let ring = Path(ellipseIn: CGRect(x: s.innerX - 6, y: alight - 6, width: 12, height: 12))
                    context.fill(ring, with: .color(.tvPage))
                    context.stroke(ring, with: .color(ride.color), lineWidth: 3)
                }
            } else {
                line(s.mainX, 0, s.nodeY, s.mainAbove)
                line(s.mainX, s.nodeY, h, s.mainBelow)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A leg's node on the inner line: a small circle, hollow when not started, ringed in the accent
/// when active, filled with a tick when done; a ride's node is filled in the line's colour.
struct ChildNode: View {
    let status: JourneyLegStatus
    let style: RailStyle

    var body: some View {
        ZStack {
            switch status {
            case .done:
                Circle().fill(Color.tvGreen).frame(width: 18, height: 18)
                DrawnCheckmark(color: .tvPage, lineWidth: 2.2).frame(width: 12, height: 12)
            case .active:
                PulsingRing(color: .tvAccentText, size: 22)
                Circle().fill(Color.tvAccent.opacity(0.3)).frame(width: 26, height: 26)
                Circle().fill(Color.tvPage).frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(Color.tvAccentText, lineWidth: 4))
            default:
                if case .ride(let color) = style {
                    Circle().fill(color).frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 2))
                } else {
                    Circle().fill(Color.tvPage).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.tvSecondary, lineWidth: 2.5))
                }
            }
        }
        .animation(.snappy, value: status)
    }
}

/// A top-level node on the trunk: the step's symbol in a ring, filled when active, a tick when done.
struct TopNode: View {
    let status: JourneyLegStatus
    let symbol: String
    /// A group whose children include the active step.
    var holdsActive = false

    var body: some View {
        ZStack {
            switch status {
            case .active:
                PulsingRing(color: .tvAccent, size: 32)
                Circle().fill(Color.tvAccent)
                Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            case .done:
                Circle().fill(Color.tvGreen.opacity(0.2))
                Circle().strokeBorder(Color.tvGreen.opacity(0.7), lineWidth: 2)
                DrawnCheckmark(color: .tvGreen, lineWidth: 2.4).frame(width: 14, height: 14)
            default:
                Circle().fill(Color.tvCard)
                Circle().strokeBorder(holdsActive ? Color.tvAccentText : Color.tvBorder, lineWidth: 2.5)
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(holdsActive ? Color.tvAccentText : Color.tvText)
            }
        }
        .frame(width: 32, height: 32)
        .animation(.snappy, value: status)
    }
}
