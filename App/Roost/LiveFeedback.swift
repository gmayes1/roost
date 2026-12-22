import RoostKit
import SwiftUI

@Observable
@MainActor
final class TouchFeedback {
    struct Ripple: Identifiable {
        let id = UUID()
        let point: CGPoint
        let secondary: Bool
    }

    struct Hold: Equatable {
        let id = UUID()
        let point: CGPoint
    }

    private(set) var ripples: [Ripple] = []
    private(set) var hold: Hold?
    private(set) var echo = ""
    @ObservationIgnored private var echoClear: Task<Void, Never>?

    static let holdDuration = 0.5

    func tap(at point: CGPoint, secondary: Bool = false) {
        let ripple = Ripple(point: point, secondary: secondary)
        ripples.append(ripple)
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            ripples.removeAll { $0.id == ripple.id }
        }
    }

    func beginHold(at point: CGPoint) {
        hold = Hold(point: point)
    }

    func endHold() {
        if hold != nil { hold = nil }
    }

    func typed(_ text: String) {
        let shown = text == "\n" ? "⏎" : text
        echo = String((echo + shown).suffix(28))
        echoClear?.cancel()
        echoClear = Task {
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            echo = ""
        }
    }
}

struct FeedbackLayer: View {
    let feedback: TouchFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(feedback.ripples) { ripple in
                RippleView(secondary: ripple.secondary, reduceMotion: reduceMotion)
                    .position(ripple.point)
            }
            if let hold = feedback.hold {
                HoldRing(reduceMotion: reduceMotion)
                    .id(hold.id)
                    .position(hold.point)
            }
        }
        .overlay(alignment: .bottom) {
            if !feedback.echo.isEmpty {
                Text(feedback.echo)
                    .font(.title3.monospaced().weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .foregroundStyle(Palette.ink)
                    .background { Plate(radius: Radius.key, seed: 7) }
                    .padding(.bottom, Space.xl)
                    .transition(
                        .asymmetric(
                            insertion: reduceMotion
                                ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)),
                            removal: .opacity
                        )
                    )
            }
        }
        .animation(
            feedback.echo.isEmpty ? .easeOut(duration: 0.2) : .spring(duration: 0.25, bounce: 0),
            value: feedback.echo.isEmpty
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RippleView: View {
    let secondary: Bool
    let reduceMotion: Bool
    @State private var spread = false

    var body: some View {
        Circle()
            .strokeBorder(secondary ? Palette.roof : .white, lineWidth: secondary ? 3 : 2)
            .background { Circle().fill((secondary ? Palette.roof : .white).opacity(0.18)) }
            .frame(width: 44, height: 44)
            .scaleEffect(reduceMotion ? 1 : (spread ? 1.4 : 0.6))
            .opacity(spread ? 0 : 0.9)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(duration: 0.4, bounce: 0)) {
                    spread = true
                }
            }
    }
}

private struct HoldRing: View {
    let reduceMotion: Bool
    @State private var progress = 0.0
    @State private var visible = false

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Palette.roof, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 52, height: 52)
        .opacity(visible ? 1 : 0)
        .scaleEffect(visible || reduceMotion ? 1 : 0.9)
        .onAppear {
            withAnimation(.linear(duration: TouchFeedback.holdDuration)) { progress = 1 }
            withAnimation(.easeOut(duration: 0.12).delay(0.2)) { visible = true }
        }
    }
}

struct LatencyReadout: View {
    let model: SessionModel

    var body: some View {
        if model.isHighPerformance, let stats = model.linkStats {
            let ms = stats.roundTrip.map { Int(($0 / .milliseconds(1)).rounded()) }
            HStack(spacing: 8) {
                Circle()
                    .fill(color(ms: ms, loss: stats.loss))
                    .frame(width: 8, height: 8)
                Text(ms.map { "\($0) ms" } ?? "– ms")
                Text("\(stats.picturesPerSecond) fps")
                if stats.loss >= 0.001 {
                    Text(stats.loss, format: .percent.precision(.fractionLength(1)))
                        .foregroundStyle(Palette.brick)
                }
                Text("\(model.streamScale, format: .number.precision(.fractionLength(0...1)))×")
                    .contentTransition(.numericText(value: model.streamScale))
            }
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .background { Plate(radius: Radius.key, seed: 8) }
            .animation(.easeOut(duration: 0.2), value: color(ms: ms, loss: stats.loss))
            .animation(Motion.arrive, value: model.streamScale)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "Round trip \(ms.map { "\($0) milliseconds" } ?? "unknown"), \(stats.picturesPerSecond) frames per second"
            )
            .transition(.blurReplace)
        }
    }

    private func color(ms: Int?, loss: Double) -> Color {
        guard let ms else { return Palette.bark }
        if ms > 80 || loss > 0.03 { return Palette.roof }
        if ms > 40 || loss > 0.005 { return Palette.yolk }
        return Palette.leaf
    }
}
