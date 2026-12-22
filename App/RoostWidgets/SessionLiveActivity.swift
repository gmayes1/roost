import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SessionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAttributes.self) { context in
            HStack(spacing: 14) {
                PerchMark()
                    .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.macName)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    SessionStatusLine(state: context.state)
                }
                Spacer(minLength: 8)
                DisconnectButton()
            }
            .padding(16)
            .activityBackgroundTint(Palette.night)
            .activitySystemActionForegroundColor(Palette.ice)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PerchMark()
                        .frame(width: 42, height: 42)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.macName)
                            .font(.headline)
                            .lineLimit(1)
                        SessionStatusLine(state: context.state)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DisconnectButton()
                }
            } compactLeading: {
                Image(systemName: "macstudio.fill")
                    .foregroundStyle(Palette.ice)
                    .accessibilityLabel(context.attributes.macName)
            } compactTrailing: {
                StatusSymbol(state: context.state)
            } minimal: {
                StatusSymbol(state: context.state)
            }
            .keylineTint(Palette.violet)
        }
    }
}

private struct StatusSymbol: View {
    let state: SessionAttributes.ContentState

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(state.status == .connected ? Palette.ice : .orange)
            .accessibilityLabel(state.status.label)
    }

    private var symbol: String {
        switch state.status {
        case .connected: state.highPerformance ? "bolt.fill" : "display"
        case .reconnecting: "arrow.triangle.2.circlepath"
        case .paused: "pause.fill"
        }
    }
}

private struct SessionStatusLine: View {
    let state: SessionAttributes.ContentState

    var body: some View {
        HStack(spacing: 5) {
            StatusSymbol(state: state)
                .accessibilityHidden(true)
            if state.status == .connected {
                Text(state.since, style: .timer)
                    .monospacedDigit()
            } else {
                Text(state.status.label)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.white.opacity(0.8))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

private struct DisconnectButton: View {
    var body: some View {
        Button(intent: DisconnectIntent()) {
            Image(systemName: "xmark")
                .font(.body.weight(.bold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Palette.eye.opacity(0.75), in: .circle)
        .accessibilityLabel("Disconnect")
    }
}

#Preview("Session", as: .content, using: SessionAttributes(macName: "Nest Studio")) {
    SessionLiveActivity()
} contentStates: {
    SessionAttributes.ContentState(status: .connected, highPerformance: true, since: .now)
    SessionAttributes.ContentState(status: .reconnecting, highPerformance: true, since: .now)
    SessionAttributes.ContentState(status: .paused, highPerformance: false, since: .now)
}
