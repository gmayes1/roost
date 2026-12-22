import AppIntents
import SwiftUI
import WidgetKit

struct SelectMacIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a Mac"
    static let description = IntentDescription("The Mac this connects to.")

    @Parameter(title: "Mac")
    var mac: MacEntity?
}

struct SelectControlMacIntent: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a Mac"
    static let description = IntentDescription("The Mac this connects to.")

    @Parameter(title: "Mac")
    var mac: MacEntity?
}

struct ConnectEntry: TimelineEntry {
    let date: Date
    let mac: MacEntity?
}

struct ConnectProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ConnectEntry {
        ConnectEntry(date: .now, mac: MacEntity(id: "", name: "Mac Studio"))
    }

    func snapshot(for configuration: SelectMacIntent, in context: Context) async -> ConnectEntry {
        ConnectEntry(
            date: .now, mac: await mac(for: configuration) ?? (context.isPreview ? placeholder(in: context).mac : nil))
    }

    func timeline(for configuration: SelectMacIntent, in context: Context) async -> Timeline<ConnectEntry> {
        Timeline(entries: [ConnectEntry(date: .now, mac: await mac(for: configuration))], policy: .never)
    }

    private func mac(for configuration: SelectMacIntent) async -> MacEntity? {
        guard let chosen = configuration.mac else { return await MacEntity.defaultQuery.defaultResult() }
        return try? await MacEntity.defaultQuery.entities(for: [chosen.id]).first
    }
}

struct ConnectWidget: Widget {
    static let kind = "com.maderastudios.roost.connect"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: SelectMacIntent.self, provider: ConnectProvider()) { entry in
            ConnectWidgetView(entry: entry)
        }
        .configurationDisplayName("Connect to Mac")
        .description("Opens Roost and connects to the Mac you choose.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

private struct ConnectWidgetView: View {
    let entry: ConnectEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if let mac = entry.mac {
                Button(intent: ConnectToMacIntent(mac: mac)) { label(Text(mac.name)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Connect to \(mac.name)")
            } else {
                label(Text("Add a Mac in Roost"))
            }
        }
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Palette.night, Palette.deep], startPoint: .top, endPoint: .bottom)
        }
    }

    @ViewBuilder
    private func label(_ name: Text) -> some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "macstudio.fill")
                    .font(.title2)
            }
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "macstudio.fill")
                    .font(.title3)
                name
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        default:
            VStack(alignment: .leading, spacing: 0) {
                if !typeSize.isAccessibilitySize {
                    PerchMark()
                        .frame(width: 40, height: 40)
                }
                Spacer(minLength: 8)
                name
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if entry.mac != nil, !typeSize.isAccessibilitySize {
                    Text("Tap to connect")
                        .font(.caption)
                        .foregroundStyle(Palette.ice)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
    }
}

struct ConnectControl: ControlWidget {
    static let kind = "com.maderastudios.roost.connect.control"

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: Self.kind, provider: ConnectControlProvider()) { mac in
            ControlWidgetButton(action: ConnectToMacIntent(mac: mac)) {
                Label(mac.name, systemImage: "macstudio.fill")
                    .controlWidgetActionHint("Connect")
            }
            .tint(Palette.indigo)
        }
        .displayName("Connect to Mac")
        .description("Opens Roost and connects to the Mac you choose.")
        .promptsForUserConfiguration()
    }
}

struct ConnectControlProvider: AppIntentControlValueProvider {
    func previewValue(configuration: SelectControlMacIntent) -> MacEntity {
        configuration.mac ?? MacEntity(id: "", name: "Mac")
    }

    func currentValue(configuration: SelectControlMacIntent) async throws -> MacEntity {
        if let chosen = configuration.mac,
            let mac = try await MacEntity.defaultQuery.entities(for: [chosen.id]).first
        {
            return mac
        }
        return await MacEntity.defaultQuery.defaultResult() ?? previewValue(configuration: configuration)
    }
}

#Preview("Small", as: .systemSmall) {
    ConnectWidget()
} timeline: {
    ConnectEntry(date: .now, mac: MacEntity(id: "1", name: "Nest Studio"))
    ConnectEntry(date: .now, mac: MacEntity(id: "2", name: "Aleksandra Wiśniewska-Kowalczyk’s Mac Studio"))
    ConnectEntry(date: .now, mac: nil)
}
