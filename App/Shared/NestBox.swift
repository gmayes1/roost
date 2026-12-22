import SwiftUI

nonisolated enum Gable {
    static let rise: CGFloat = 0.3
    static let eave: CGFloat = 0.05
}

nonisolated struct NestFront: Shape {
    var radius: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let inset = rect.width * Gable.eave
        let left = rect.minX + inset
        let right = rect.maxX - inset
        let shoulder = rect.minY + rect.width * Gable.rise
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY + rect.width * 0.05))
        path.addLine(to: CGPoint(x: right, y: shoulder))
        path.addArc(
            tangent1End: CGPoint(x: right, y: rect.maxY), tangent2End: CGPoint(x: left, y: rect.maxY), radius: radius)
        path.addArc(
            tangent1End: CGPoint(x: left, y: rect.maxY), tangent2End: CGPoint(x: left, y: shoulder), radius: radius)
        path.addLine(to: CGPoint(x: left, y: shoulder))
        path.closeSubpath()
        return path
    }
}

@Animatable
nonisolated struct NestRoof: Shape {
    var lift: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let thickness = rect.width * 0.085
        let eave = rect.minY + rect.width * Gable.rise
        var line = Path()
        line.move(to: CGPoint(x: rect.minX + thickness / 2, y: eave))
        line.addLine(to: CGPoint(x: rect.midX, y: rect.minY + thickness / 2))
        line.addLine(to: CGPoint(x: rect.maxX - thickness / 2, y: eave))
        let hinge = CGPoint(x: rect.maxX - thickness / 2, y: eave)
        let swing = CGAffineTransform(translationX: hinge.x, y: hinge.y)
            .rotated(by: lift * 0.16)
            .translatedBy(x: -hinge.x, y: -hinge.y)
        return line.applying(swing)
            .strokedPath(StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))
    }
}

nonisolated struct Beak: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.25))
        path.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY),
            control: CGPoint(x: rect.maxX - rect.width * 0.2, y: rect.midY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.minY),
            control: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.midY))
        return path
    }
}

nonisolated struct Eyelid: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.midY), control: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

struct NestHole: View {
    var plumage = Palette.ink
    var awake = true
    var out: CGFloat = 0.5
    var glance: CGFloat = 0
    var empty = false

    var body: some View {
        GeometryReader { proxy in
            let d = proxy.size.width
            ZStack {
                Circle().fill(Palette.hollow)
                if !empty {
                    bird(d)
                        .offset(x: glance * d * 0.05, y: d * (0.42 - out * 0.32))
                }
            }
            .frame(width: d, height: d)
            .clipShape(.circle)
            .overlay { Circle().strokeBorder(Palette.sand, lineWidth: max(1.5, d * 0.05)) }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func bird(_ d: CGFloat) -> some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: d * 0.36, topTrailingRadius: d * 0.36)
                .fill(plumage)
                .overlay {
                    UnevenRoundedRectangle(topLeadingRadius: d * 0.36, topTrailingRadius: d * 0.36)
                        .strokeBorder(Palette.cream.opacity(0.16), lineWidth: max(1, d * 0.018))
                }
                .frame(width: d * 0.72, height: d * 0.95)
                .offset(y: d * 0.2)
            HStack(spacing: d * 0.2) {
                eye(d)
                eye(d)
            }
            .offset(x: glance * d * 0.05, y: -d * 0.04)
            Beak()
                .fill(Palette.yolk)
                .frame(width: d * 0.2, height: d * 0.2)
                .offset(x: glance * d * 0.06, y: d * 0.09)
        }
    }

    @ViewBuilder
    private func eye(_ d: CGFloat) -> some View {
        if awake {
            Circle()
                .fill(Palette.cream)
                .frame(width: d * 0.14, height: d * 0.14)
                .overlay {
                    Circle()
                        .fill(Palette.ink)
                        .frame(width: d * 0.07, height: d * 0.07)
                        .offset(x: glance * d * 0.03)
                }
        } else {
            Eyelid()
                .stroke(Palette.cream, style: StrokeStyle(lineWidth: max(1, d * 0.03), lineCap: .round))
                .frame(width: d * 0.14, height: d * 0.1)
        }
    }
}

struct NestBoxMark: View {
    var plumage = Palette.ink
    var awake = true

    var body: some View {
        ZStack {
            NestFront(radius: 4).fill(Palette.cream)
            NestRoof().fill(Palette.roof)
        }
        .aspectRatio(0.95, contentMode: .fit)
        .overlay {
            GeometryReader { proxy in
                NestHole(plumage: plumage, awake: awake, out: 0.75)
                    .frame(width: proxy.size.width * 0.46)
                    .position(x: proxy.size.width / 2, y: proxy.size.height * 0.62)
            }
        }
        .accessibilityHidden(true)
    }
}
