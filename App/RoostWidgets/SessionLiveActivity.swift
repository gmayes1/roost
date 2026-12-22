import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SessionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAttributes.self) { context in
            SessionCard(macName: context.attributes.macName, state: context.state)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .activityBackgroundTint(Palette.leaf)
                .activitySystemActionForegroundColor(Palette.yolk)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    NestBoxMark(awake: context.state.status == .connected)
                        .frame(width: 40, height: 40)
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
                    .foregroundStyle(Palette.yolk)
                    .accessibilityLabel(context.attributes.macName)
            } compactTrailing: {
                StatusSymbol(state: context.state)
            } minimal: {
                StatusSymbol(state: context.state)
            }
            .keylineTint(Palette.roof)
        }
    }
}

private struct SessionCard: View {
    let macName: String
    let state: SessionAttributes.ContentState
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                NestBoxMark(awake: state.status == .connected)
                    .frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(macName)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                SessionStatusLine(state: state)
            }
            Spacer(minLength: 8)
            DisconnectButton()
        }
        .padding(16)
    }
}

private struct StatusSymbol: View {
    let state: SessionAttributes.ContentState

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(state.status == .connected ? Palette.yolk : Palette.cream)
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
        HStack(spacing: 4) {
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
        .foregroundStyle(Palette.cream)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

private struct DisconnectButton: View {
    var body: some View {
        Button(intent: DisconnectIntent()) {
            Image(systemName: "xmark")
                .font(.body.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Palette.brick, in: .circle)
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

#Preview("Long name", as: .content, using: SessionAttributes(macName: "Aleksandra Wiśniewska-Kowalczyk’s Mac Studio")) {
    SessionLiveActivity()
} contentStates: {
    SessionAttributes.ContentState(status: .paused, highPerformance: true, since: .now)
}
