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
    var fill = Palette.cream
    var ink = Palette.ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .labelStyle(.iconOnly)
            .font(.body.weight(.bold))
            .foregroundStyle(isEnabled ? ink : Palette.bark)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(width: 40, height: 40)
            .background(isEnabled ? fill : Palette.sand, in: .circle)
            .offset(y: down ? 3 : 0)
            .background { Circle().fill(Palette.ink.opacity(0.55)).offset(y: 3) }
            .frame(width: 44, height: 47)
            .contentShape(.circle)
            .animation(reduceMotion ? nil : Motion.swap, value: down)
    }
}

struct PlankButtonStyle: ButtonStyle {
    var fill = Palette.yolk
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .font(.headline.weight(.heavy))
            .foregroundStyle(isEnabled ? Palette.ink : Palette.bark)
            .padding(.horizontal, Space.l)
            .frame(minHeight: 44)
            .background { Plate(fill: isEnabled ? fill : Palette.sand, radius: Radius.key, seed: 4) }
            .offset(y: down ? 2 : 0)
            .contentShape(.rect)
            .animation(Motion.swap, value: down)
    }
}

struct KeycapStyle: ButtonStyle {
    var held = false

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed || held
        configuration.label
            .foregroundStyle(Palette.ink)
            .background(held ? Palette.yolk : Palette.cream, in: .rect(cornerRadius: Radius.key))
            .offset(y: down ? 3 : 0)
            .background {
                RoundedRectangle(cornerRadius: Radius.key).fill(held ? Palette.brick : Palette.bark).offset(y: 4)
            }
            .contentShape(.rect)
            .animation(Motion.swap, value: down)
    }
}

struct PerchToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: Space.m) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                track(configuration.isOn)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }

    private func track(_ on: Bool) -> some View {
        Capsule()
            .fill(on ? Palette.leaf : Palette.sand)
            .overlay { Capsule().strokeBorder(Palette.ink.opacity(on ? 0.25 : 0.45), lineWidth: 1.5) }
            .frame(width: 62, height: 34)
            .overlay(alignment: on ? .trailing : .leading) {
                NestHole(awake: on, out: on ? 0.8 : 0.1, glance: on ? 1 : 0)
                    .padding(2)
            }
            .animation(Motion.hop, value: on)
    }
}

struct PerchSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: LocalizedStringKey

    var body: some View {
        GeometryReader { proxy in
            let size: CGFloat = 34
            let travel = max(proxy.size.width - size, 1)
            let part = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let stops = Int(((range.upperBound - range.lowerBound) / step).rounded())
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.sand).frame(height: 8)
                Capsule().fill(Palette.leaf).frame(width: size / 2 + travel * part, height: 8)
                ForEach(0...stops, id: \.self) { stop in
                    Circle().fill(Palette.bark).frame(width: 3, height: 3)
                        .offset(x: size / 2 - 1.5 + travel * CGFloat(stop) / CGFloat(stops))
                }
                NestHole(out: 0.8, glance: part * 2 - 1)
                    .frame(width: size)
                    .offset(x: travel * part)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let raw = Double((drag.location.x - size / 2) / travel)
                    let snapped = (min(max(raw, 0), 1) * Double(stops)).rounded() / Double(stops)
                    let next = range.lowerBound + snapped * (range.upperBound - range.lowerBound)
                    if next != value { withAnimation(Motion.swap) { value = next } }
                }
            )
        }
        .frame(height: 44)
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityRepresentation { Slider(value: $value, in: range, step: step) { Text(label) } }
    }
}

struct ChoicePegs<Value: Hashable>: View {
    let title: LocalizedStringKey
    let symbol: String
    let options: [(value: Value, name: String)]
    @Binding var selection: Value
    @Namespace private var pegs

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(title, systemImage: symbol)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.xs) { choices }
                VStack(spacing: Space.xs) { choices }
            }
            .padding(Space.xs)
            .background(Palette.sand, in: .rect(cornerRadius: Radius.board))
        }
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var choices: some View {
        ForEach(options, id: \.value) { option in
            let on = option.value == selection
            Button {
                withAnimation(Motion.hop) { selection = option.value }
            } label: {
                Text(option.name)
                    .font(.subheadline.weight(on ? .heavy : .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(on ? Palette.cream : Palette.ink)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .padding(.horizontal, Space.s)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: Radius.key).fill(Palette.leaf)
                                .matchedGeometryEffect(id: "peg", in: pegs)
                        }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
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
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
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
