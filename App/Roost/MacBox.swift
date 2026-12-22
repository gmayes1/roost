import SwiftUI

enum Presence {
    case looking, awake, asleep

    var label: LocalizedStringResource {
        switch self {
        case .looking: "Checking"
        case .awake: "Awake"
        case .asleep: "Not answering"
        }
    }
}

struct WallLayout: Layout {
    var minimum: CGFloat
    var spacing: CGFloat = Space.l
    var maximum: CGFloat = 260
    var stagger: CGFloat = 28

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let count = max(1, min(Int((width + spacing) / (minimum + spacing)), 5, subviews.count))
        let fair = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        let column = min(fair, max(maximum, minimum))
        let margin = (width - column * CGFloat(count) - spacing * CGFloat(count - 1)) / 2
        var bottoms = (0..<count).map { $0.isMultiple(of: 2) ? 0 : stagger }
        var frames: [CGRect] = []
        for (index, view) in subviews.enumerated() {
            let target = index < count ? index : bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
            let height = view.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
            frames.append(
                CGRect(
                    x: margin + CGFloat(target) * (column + spacing), y: bottoms[target], width: column, height: height)
            )
            bottoms[target] += height + spacing * 1.5
        }
        return (frames, frames.map(\.maxY).max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: arrange(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }
}

struct MacWall<Content: View>: View {
    @ViewBuilder let content: Content
    @ScaledMetric(relativeTo: .headline) private var minimum: CGFloat = 150

    var body: some View {
        WallLayout(minimum: minimum) { content }
    }
}

extension EnvironmentValues {
    @Entry var knocked = false
}

struct KnockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.knocked, configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, down in down }
    }
}

struct MacBox: View {
    let name: String
    let highPerformance: Bool
    let lastConnected: Date?
    let presence: Presence
    @Environment(\.knocked) private var knocked
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let plumages = [
        Palette.ink, Color(red: 0.122, green: 0.306, blue: 0.475), Color(red: 0.541, green: 0.169, blue: 0.106),
        Color(red: 0.345, green: 0.290, blue: 0.192),
    ]

    private var seed: Int { name.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 9973 } }

    var body: some View {
        BoxFrame(seed: Double(seed % 40), lift: knocked && !reduceMotion ? 1 : 0) {
            BlinkingHole(
                plumage: Self.plumages[seed % Self.plumages.count], awake: presence != .asleep || knocked,
                out: knocked ? 1 : (presence == .asleep ? 0.3 : 0.7), offset: Double(seed % 30) / 10)
        } plate: {
            Text(name)
                .font(.headline.weight(.heavy))
                .foregroundStyle(Palette.ink)
                .lineLimit(4)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.xs) {
                if highPerformance {
                    Image(systemName: "bolt.fill")
                        .foregroundStyle(Palette.brick)
                        .accessibilityLabel("High Performance")
                }
                if presence == .asleep {
                    Text(presence.label)
                } else if let lastConnected {
                    Text(lastConnected, format: .relative(presentation: .named))
                } else {
                    Text("New")
                }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Palette.bark)
        }
        .animation(reduceMotion ? nil : Motion.hop, value: knocked)
        .animation(Motion.arrive, value: presence)
        .contentShape(.rect)
    }
}

struct EmptyBox: View {
    let name: String

    var body: some View {
        BoxFrame(seed: 21, lift: 0, paint: Palette.sand, roof: Palette.bark) {
            NestHole(empty: true)
                .overlay {
                    Image(systemName: "plus")
                        .font(.title.weight(.black))
                        .foregroundStyle(Palette.yolk)
                }
        } plate: {
            Text(name)
                .font(.headline.weight(.heavy))
                .foregroundStyle(Palette.ink)
                .lineLimit(4)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("Nearby")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Palette.bark)
        }
        .contentShape(.rect)
    }
}

struct BoxFrame<Hole: View, PlateText: View>: View {
    let seed: Double
    let lift: CGFloat
    var paint = Palette.cream
    var roof = Palette.roof
    @ViewBuilder let hole: Hole
    @ViewBuilder let plate: PlateText
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.aspectRatio(1 / 0.27, contentMode: .fit)
            hole
                .containerRelativeWidth(0.46)
            VStack(spacing: Space.xs) { plate }
                .padding(.horizontal, typeSize.isAccessibilitySize ? Space.xl * 1.5 : Space.l)
                .padding(.top, Space.m)
                .padding(.bottom, Space.l)
                .frame(maxWidth: .infinity)
        }
        .background {
            ZStack {
                NestFront().fill(Palette.ink.opacity(0.35)).offset(x: 3, y: 6)
                NestFront().fill(paint).wood(seed: seed, strength: 0.08)
            }
            .handCut(seed: seed)
        }
        .overlay {
            NestRoof(lift: lift)
                .fill(roof)
                .wood(seed: seed + 3, strength: 0.14)
                .handCut(seed: seed + 1)
                .shadow(color: Palette.ink.opacity(0.3), radius: 0, y: 3)
                .allowsHitTesting(false)
        }
    }
}

private struct FractionWidth: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: width * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            view.place(
                at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                proposal: ProposedViewSize(width: bounds.height, height: bounds.height))
        }
    }
}

extension View {
    func containerRelativeWidth(_ fraction: CGFloat) -> some View {
        FractionWidth(fraction: fraction) { self }
    }
}

struct BlinkingHole: View {
    var plumage = Palette.ink
    var awake = true
    var out: CGFloat = 0.7
    var offset = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Beat: CaseIterable { case ahead, left, blink, right }

    var body: some View {
        if awake, !reduceMotion {
            PhaseAnimator(Beat.allCases) { beat in
                NestHole(plumage: plumage, awake: beat != .blink, out: out, glance: glance(beat))
            } animation: { beat in
                switch beat {
                case .ahead: Motion.arrive.delay(1.6 + offset)
                case .left: Motion.arrive.delay(1.2 + offset / 2)
                case .blink: .linear(duration: 0.01).delay(1.4)
                case .right: Motion.arrive.delay(0.12)
                }
            }
        } else {
            NestHole(plumage: plumage, awake: awake, out: out)
        }
    }

    private func glance(_ beat: Beat) -> CGFloat {
        switch beat {
        case .left: -1
        case .right: 1
        case .ahead, .blink: 0
        }
    }
}
