import RoostKit
import SwiftUI

/// What the phone shows the instant you act, before the Mac's picture comes back: a ripple where a tap lands, a ring
/// that fills toward a right-click while a finger is held, and the keys you typed. The Mac's real response replaces
/// it a round trip later, so the lag is hidden behind feedback that is never late.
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
            try? await Task.sleep(for: .milliseconds(700))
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

/// Draws `TouchFeedback`. It observes the feedback model itself, so ripples and keystrokes redraw only this layer.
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
                    .contentTransition(.interpolate)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 24)
                    .transition(.blurReplace.combined(with: .scale(0.9, anchor: .bottom)))
            }
        }
        .animation(.smooth(duration: 0.25), value: feedback.echo.isEmpty)
        .animation(.snappy(duration: 0.15), value: feedback.echo)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A ring that expands from the touch and fades: the press registered, here.
private struct RippleView: View {
    let secondary: Bool
    let reduceMotion: Bool
    @State private var spread = false

    var body: some View {
        Circle()
            .strokeBorder(secondary ? Color.orange : .white, lineWidth: secondary ? 3 : 2)
            .background(Circle().fill((secondary ? Color.orange : .white).opacity(0.18)))
            .frame(width: 44, height: 44)
            .scaleEffect(reduceMotion ? 1 : (spread ? 1.5 : 0.4))
            .opacity(spread ? 0 : 0.9)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.55, bounce: 0)) { spread = true }
            }
    }
}

/// Fills linearly over the long-press time, because it shows time passing; when it closes, the right-click goes.
private struct HoldRing: View {
    let reduceMotion: Bool
    @State private var progress = 0.0

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 52, height: 52)
        .opacity(progress > 0.15 ? 1 : 0)
        .onAppear {
            withAnimation(.linear(duration: TouchFeedback.holdDuration)) { progress = 1 }
        }
    }
}

/// Round trip, picture rate, loss and stream density, live. It reads the session's stats itself, so its once-a-second
/// update redraws only this chip.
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
                    .contentTransition(.numericText(value: Double(ms ?? 0)))
                Text("\(stats.picturesPerSecond) fps")
                    .contentTransition(.numericText(value: Double(stats.picturesPerSecond)))
                if stats.loss >= 0.001 {
                    Text(stats.loss, format: .percent.precision(.fractionLength(1)))
                        .foregroundStyle(.orange)
                }
                Text("\(model.streamScale, format: .number.precision(.fractionLength(0...1)))×")
                    .contentTransition(.numericText(value: model.streamScale))
            }
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            .animation(.snappy, value: stats)
            .animation(.smooth, value: model.streamScale)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Round trip \(ms.map { "\($0) milliseconds" } ?? "unknown"), \(stats.picturesPerSecond) frames per second")
            .transition(.blurReplace)
        }
    }

    private func color(ms: Int?, loss: Double) -> Color {
        guard let ms else { return .gray }
        if ms > 80 || loss > 0.03 { return .red }
        if ms > 40 || loss > 0.005 { return .yellow }
        return .green
    }
}
