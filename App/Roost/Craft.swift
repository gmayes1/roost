import SwiftUI

extension View {
    func wood(seed: Double = 1, strength: Double = 0.1) -> some View {
        colorEffect(ShaderLibrary.paintedWood(.float(seed), .float(strength)))
    }

    func handCut(seed: Double = 1, amount: Double = 1.4) -> some View {
        distortionEffect(
            ShaderLibrary.handCut(.float(seed), .float(amount)), maxSampleOffset: CGSize(width: 3, height: 3))
    }

    func inkStamped(seed: Double = 1) -> some View {
        layerEffect(ShaderLibrary.inkStamp(.float(seed)), maxSampleOffset: .zero)
    }
}

struct Wall: View {
    var body: some View {
        Rectangle()
            .fill(Palette.leaf)
            .colorEffect(ShaderLibrary.wallBoards(.float(88)))
            .accessibilityHidden(true)
    }
}

struct Plate: View {
    var fill = Palette.cream
    var radius = Radius.board
    var seed = 1.0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius)
                .fill(Palette.ink.opacity(0.35))
                .offset(x: 2, y: 4)
            RoundedRectangle(cornerRadius: radius)
                .fill(fill)
                .wood(seed: seed, strength: 0.06)
        }
        .handCut(seed: seed, amount: 0.9)
    }
}

struct Signboard: View {
    let title: LocalizedStringKey
    var font = Font.largeTitle

    var body: some View {
        Text(title)
            .font(font.weight(.black).width(.condensed))
            .textCase(.uppercase)
            .kerning(1)
            .foregroundStyle(Palette.cream)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .inkStamped()
            .accessibilityAddTraits(.isHeader)
    }
}

struct PegButtonStyle: ButtonStyle {
    var fill: Color?
    var ink: Color?
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.body.weight(.bold))
            .foregroundStyle(ink ?? (fill == nil ? Color.primary : Palette.ink))
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(.regular.tint(fill).interactive(isEnabled), in: .circle)
            .opacity(isEnabled ? 1 : 0.5)
    }
}

struct PlankButtonStyle: ButtonStyle {
    var fill = Palette.yolk
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.heavy))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Space.l)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .glassEffect(.regular.tint(fill).interactive(isEnabled), in: .rect(cornerRadius: Radius.board))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

struct KeycapStyle: ButtonStyle {
    var held = false
    @Environment(\.pegMenu) private var menu

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .foregroundStyle(held ? Palette.ink : Color.primary)
            .contentShape(.rect)
        if menu == nil {
            label.glassEffect(
                .regular.tint(held ? Palette.yolk : nil).interactive(), in: .rect(cornerRadius: Radius.key))
        } else {
            label
                .background(
                    held ? Palette.yolk : Color.primary.opacity(configuration.isPressed ? 0.24 : 0.12),
                    in: .rect(cornerRadius: Radius.key))
        }
    }
}

struct PerchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .toggleStyle(.switch)
            .tint(Palette.leaf)
    }
}

struct PerchSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: LocalizedStringKey

    var body: some View {
        Slider(value: $value, in: range, step: step) { Text(label) }
            .tint(Palette.leaf)
            .frame(minHeight: 44)
            .sensoryFeedback(.selection, trigger: value)
    }
}

struct ChoicePegs<Value: Hashable>: View {
    let title: LocalizedStringKey
    let symbol: String
    let options: [(value: Value, name: String)]
    @Binding var selection: Value

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(title, systemImage: symbol)
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented)
                picker.pickerStyle(.menu)
            }
            .labelsHidden()
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.value) { option in
                Text(option.name).tag(option.value)
            }
        }
    }
}

struct BoardLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            configuration.icon
                .font(.body.weight(.bold))
                .foregroundStyle(Palette.brick)
                .frame(width: iconWidth)
            VStack(alignment: .leading, spacing: 2) {
                Group(subviews: configuration.title) { parts in
                    ForEach(parts) { part in
                        if part.id == parts.first?.id {
                            part.font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                        } else {
                            part.font(.footnote).foregroundStyle(Palette.bark)
                        }
                    }
                }
            }
            .multilineTextAlignment(.leading)
        }
    }
}

struct BoardDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Button {
                withAnimation(Motion.arrive) { configuration.isExpanded.toggle() }
            } label: {
                HStack {
                    configuration.label
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Beak()
                        .fill(Palette.brick)
                        .frame(width: 14, height: 12)
                        .rotationEffect(.degrees(configuration.isExpanded ? 180 : 0))
                }
                .frame(minHeight: 28)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                configuration.content.transition(.opacity)
            }
        }
    }
}

struct Board<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: Space.s) {
                        if !section.header.isEmpty {
                            section.header
                                .font(.title3.weight(.black).width(.condensed))
                                .textCase(.uppercase)
                                .foregroundStyle(Palette.cream)
                                .padding(.horizontal, Space.xs)
                                .accessibilityAddTraits(.isHeader)
                        }
                        planks(section)
                        if !section.footer.isEmpty {
                            section.footer
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Palette.cream)
                                .padding(.horizontal, Space.xs)
                        }
                    }
                }
            }
            .frame(maxWidth: 600)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.l)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .toggleStyle(PerchToggleStyle())
        .labelStyle(BoardLabelStyle())
        .disclosureGroupStyle(BoardDisclosureStyle())
    }

    private func planks(_ section: SectionConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(subviews: section.content) { row in
                if row.id != section.content.first?.id {
                    Rectangle()
                        .fill(Palette.ink.opacity(0.22))
                        .frame(height: 1.5)
                        .handCut(seed: 9, amount: 0.8)
                }
                row
                    .padding(.vertical, Space.m)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            }
        }
        .foregroundStyle(Palette.ink)
        .tint(Palette.brick)
        .padding(.horizontal, Space.l)
        .background { Plate(seed: 2) }
        .environment(\.colorScheme, .light)
    }
}

struct BoardScreen<Content: View, Bar: ToolbarContent>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @ToolbarContentBuilder let bar: Bar

    var body: some View {
        NavigationStack {
            Board { content }
                .background { Wall().ignoresSafeArea() }
                .signed(title, font: .title)
                .toolbar { bar }
        }
    }
}

private struct SignedScreen: ViewModifier {
    let title: LocalizedStringKey
    let font: Font
    @Environment(\.toolbarVerticalEdge) private var barEdge

    func body(content: Content) -> some View {
        content
            .safeAreaBar(edge: .top) {
                if barEdge != nil {
                    Signboard(title: title, font: font)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.l)
                        .padding(.vertical, Space.s)
                }
            }
            .toolbar {
                if barEdge == nil {
                    ToolbarItem(placement: .title) {
                        Signboard(title: title, font: font).fixedSize()
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            .toolbarTitleDisplayMode(.inline)
    }
}

extension View {
    func signed(_ title: LocalizedStringKey, font: Font = .largeTitle) -> some View {
        modifier(SignedScreen(title: title, font: font))
    }
}

struct ClearOfFold<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            let area = clearArea(in: proxy)
            content
                .frame(width: area.width, height: area.height)
                .offset(x: area.minX, y: area.minY)
        }
    }

    private func clearArea(in proxy: GeometryProxy) -> CGRect {
        let whole = CGRect(origin: .zero, size: proxy.size)
        guard let fold = proxy.reservedRegions(kind: .division).first?.frame else { return whole }
        if fold.height > fold.width {
            return CGRect(x: fold.maxX, y: 0, width: max(whole.width - fold.maxX, 0), height: whole.height)
        }
        return CGRect(x: 0, y: fold.maxY, width: whole.width, height: max(whole.height - fold.maxY, 0))
    }
}
