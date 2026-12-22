import SwiftUI
import TipKit

@Observable
final class MenuState {
    var isOpen = false
    @ObservationIgnored var afterClosing: (() -> Void)?

    func close(then action: (() -> Void)? = nil) {
        afterClosing = action
        isOpen = false
    }

    func closed() {
        let action = afterClosing
        afterClosing = nil
        action?()
    }
}

extension EnvironmentValues {
    @Entry var pegMenu: MenuState?
}

struct PegMenu<Content: View>: View {
    let title: String
    let symbol: String
    var fill = Palette.cream
    var ink = Palette.ink
    @ViewBuilder let content: Content
    @State private var state = MenuState()

    var body: some View {
        Button {
            state.isOpen = true
        } label: {
            Label(title, systemImage: symbol)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PegButtonStyle(fill: fill, ink: ink))
        .animation(Motion.swap, value: symbol)
        .popover(isPresented: $state.isOpen) {
            ViewThatFits(in: .vertical) {
                planks
                ScrollView { planks }
            }
            .frame(width: 280)
            .foregroundStyle(Palette.ink)
            .tint(Palette.brick)
            .labelStyle(BoardLabelStyle())
            .environment(\.colorScheme, .light)
            .environment(\.pegMenu, state)
            .presentationCompactAdaptation(.popover)
            .presentationBackground { Rectangle().fill(Palette.cream).wood(seed: 12, strength: 0.06) }
            .onDisappear { state.closed() }
        }
    }

    private var planks: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(Space.s)
    }
}

struct MenuPlank: View {
    let title: String
    let symbol: String
    var selected = false
    var destructive = false
    var waits = false
    let action: () -> Void
    @Environment(\.pegMenu) private var menu
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            if waits {
                menu?.close(then: action)
            } else {
                action()
                menu?.close()
            }
        } label: {
            HStack {
                Label {
                    Text(title).foregroundStyle(destructive ? Palette.brick : Palette.ink)
                } icon: {
                    Image(systemName: symbol)
                }
                Spacer(minLength: Space.s)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.black))
                        .foregroundStyle(Palette.leaf)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, Space.s)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(MenuPlankStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct MenuPlankStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Palette.sand : .clear, in: .rect(cornerRadius: Radius.key))
            .contentShape(.rect)
    }
}

struct MenuHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.black).width(.condensed))
            .textCase(.uppercase)
            .foregroundStyle(Palette.bark)
            .padding(.horizontal, Space.s)
            .padding(.top, Space.m)
            .padding(.bottom, Space.xs)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Notice<Actions: View>: View {
    let title: String
    let message: String
    var asleep = false
    @ViewBuilder let actions: Actions

    var body: some View {
        ZStack {
            Palette.ink.opacity(0.6).ignoresSafeArea()
            ClearOfFold { card }
        }
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var card: some View {
        VStack(spacing: Space.l) {
            BlinkingHole(awake: !asleep, out: asleep ? 0.3 : 0.8)
                .frame(width: 84)
            Text(title)
                .font(.title2.weight(.black).width(.condensed))
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .vertical) {
                words
                ScrollView { words }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) { actions }
                VStack(spacing: Space.m) { actions }
            }
        }
        .multilineTextAlignment(.center)
        .padding(Space.xl)
        .frame(maxWidth: 340)
        .background { Plate(seed: 14) }
        .padding(Space.xl)
    }

    private var words: some View {
        Text(message)
            .font(.body)
            .foregroundStyle(Palette.bark)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    func notice<Item: Identifiable, Actions: View>(
        item: Binding<Item?>, asleep: Bool = false, title: @escaping (Item) -> String,
        message: @escaping (Item) -> String, @ViewBuilder actions: @escaping (Item) -> Actions
    ) -> some View {
        accessibilityHidden(item.wrappedValue != nil).overlay {
            ZStack {
                if let value = item.wrappedValue {
                    Notice(title: title(value), message: message(value), asleep: asleep) { actions(value) }
                        .transition(.opacity)
                        .onAppear { AccessibilityNotification.ScreenChanged().post() }
                }
            }
            .animation(Motion.arrive, value: item.wrappedValue?.id)
        }
    }

    func notice(error: Binding<SessionError?>, dismiss: @escaping () -> Void = {}) -> some View {
        notice(item: error, asleep: true, title: \.title, message: \.message) { _ in
            Button("OK") {
                error.wrappedValue = nil
                dismiss()
            }
            .buttonStyle(PlankButtonStyle())
        }
    }
}

struct BoardTipStyle: TipViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            BlinkingHole(out: 0.8).frame(width: 44)
            VStack(alignment: .leading, spacing: Space.xs) {
                configuration.title
                    .font(.headline.weight(.heavy))
                    .foregroundStyle(Palette.ink)
                configuration.message
                    .font(.subheadline)
                    .foregroundStyle(Palette.bark)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Close", systemImage: "xmark") { configuration.tip.invalidate(reason: .tipClosed) }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.subheadline.weight(.black))
                .foregroundStyle(Palette.bark)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .padding(Space.m)
        .background { Rectangle().fill(Palette.cream).wood(seed: 15, strength: 0.06) }
    }
}
