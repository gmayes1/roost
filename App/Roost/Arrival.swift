import SwiftUI

@Animatable
nonisolated struct IrisHole: Shape {
    var open: CGFloat
    @AnimatableIgnored var center: UnitPoint

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        guard open > 0 else { return path }
        let point = CGPoint(x: rect.minX + rect.width * center.x, y: rect.minY + rect.height * center.y)
        let radius = open * hypot(rect.width, rect.height)
        path.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        return path
    }
}

struct IrisTransition: Transition {
    let center: UnitPoint

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.mask {
            IrisHole(open: phase == .didDisappear ? 1 : 0, center: center).fill(style: FillStyle(eoFill: true))
        }
    }
}

struct ArrivalWall: View {
    let title: String
    static let hole = UnitPoint(x: 0.5, y: 0.46)

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let box = min(side * 0.62, 320)
            let point = CGPoint(x: proxy.size.width * Self.hole.x, y: proxy.size.height * Self.hole.y)
            ZStack {
                Wall()
                ZStack {
                    ZStack {
                        NestFront(radius: 14).fill(Palette.ink.opacity(0.35)).offset(x: 4, y: 8)
                        NestFront(radius: 14).fill(Palette.cream).wood(seed: 5, strength: 0.08)
                    }
                    .handCut(seed: 5, amount: 2)
                    NestRoof().fill(Palette.roof).wood(seed: 8, strength: 0.14).handCut(seed: 6, amount: 2)
                }
                .frame(width: box, height: box * 0.98)
                .position(x: point.x, y: point.y - box * 0.08)
                BlinkingHole(out: 0.8)
                    .frame(width: box * 0.42)
                    .position(point)
                Text(title)
                    .font(.title3.weight(.black).width(.condensed))
                    .foregroundStyle(Palette.cream)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .frame(maxWidth: proxy.size.width - Space.xl * 2)
                    .position(x: point.x, y: min(point.y + box * 0.56, proxy.size.height - Space.xl))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct ReturnCard: View {
    let title: String

    var body: some View {
        HStack(spacing: Space.m) {
            BlinkingHole(out: 0.8).frame(width: 52)
            Text(title)
                .font(.headline.weight(.heavy))
                .foregroundStyle(Palette.ink)
        }
        .padding(Space.l)
        .background { Plate(seed: 6) }
        .accessibilityElement(children: .combine)
    }
}
