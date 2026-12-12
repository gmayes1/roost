import RoostKit
import SwiftUI

enum SessionLayoutVariant: String, CaseIterable, Identifiable {
    case current = "Current"
    case laptop = "Laptop"
    case bare = "Bare"
    case rail = "Rail"

    var id: Self { self }
}

struct SessionLayoutLab<Canvas: View, Pad: View>: View {
    let model: SessionModel
    let posture: DuoPosture
    let screen: CGRect
    let deck: CGRect
    @Binding var mode: SessionView.Mode
    @Binding var softKeyboard: Bool
    let disconnect: () -> Void
    @ViewBuilder let canvas: (CGSize) -> Canvas
    @ViewBuilder let pad: (CGSize) -> Pad
    @AppStorage("prototype.sessionLayout") private var variant: SessionLayoutVariant = .current

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            canvas(screen.size)
                .offset(x: screen.minX, y: screen.minY)
            deckView
                .frame(width: deck.width, height: deck.height)
                .offset(x: deck.minX, y: deck.minY)
        }
        .overlay(alignment: .top) {
            PrototypePicker(selection: $variant)
                .padding(.top, 24)
        }
        .toolbarVisibility(variant == .rail ? .hidden : .automatic, for: .navigationBar)
    }

    @ViewBuilder
    private var deckView: some View {
        switch variant {
        case .current:
            CurrentDeck(model: model, posture: posture, size: deck.size, pad: pad)
        case .laptop:
            LaptopDeck(model: model, posture: posture, size: deck.size, pad: pad)
        case .bare:
            BareDeck(model: model, size: deck.size, pad: pad)
        case .rail:
            RailDeck(model: model, mode: $mode, softKeyboard: $softKeyboard, size: deck.size, disconnect: disconnect, pad: pad)
        }
    }
}

private struct CurrentDeck<Pad: View>: View {
    let model: SessionModel
    let posture: DuoPosture
    let size: CGSize
    @ViewBuilder let pad: (CGSize) -> Pad

    var body: some View {
        let strip: CGFloat = posture == .closed ? 0 : 54
        VStack(spacing: 0) {
            if posture != .closed {
                KeyStrip(model: model)
                    .frame(height: 44)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
            pad(CGSize(width: size.width, height: size.height - strip))
        }
    }
}

private struct LaptopDeck<Pad: View>: View {
    let model: SessionModel
    let posture: DuoPosture
    let size: CGSize
    @ViewBuilder let pad: (CGSize) -> Pad

    var body: some View {
        let closed = posture == .closed
        let row: CGFloat = closed ? 34 : 40
        let keys = closed ? row + 8 : row * 2 + 6 + 10
        VStack(spacing: 6) {
            if !closed {
                HStack(spacing: 6) {
                    key("esc", Keysym.escape)
                    key("⇥", Keysym.tab)
                    ModifierToggle(model: model, title: "⇧", keysym: Keysym.shift)
                    key("⌫", Keysym.backspace)
                    key("⏎", Keysym.returnKey)
                }
                .frame(height: row)
            }
            HStack(spacing: 6) {
                ModifierToggle(model: model, title: "⌃", keysym: Keysym.control)
                ModifierToggle(model: model, title: "⌥", keysym: Keysym.option)
                ModifierToggle(model: model, title: "⌘", keysym: Keysym.command)
                Button {
                    model.tap(0x20, modifiers: model.takeStickyModifiers())
                } label: {
                    Color.clear.frame(minHeight: 28)
                }
                .accessibilityLabel("Space")
                .layoutPriority(1)
                .frame(minWidth: 96)
                key("←", Keysym.left)
                VStack(spacing: 2) {
                    halfKey("↑", Keysym.up)
                    halfKey("↓", Keysym.down)
                }
                .controlSize(.mini)
                .frame(height: row)
                .clipped()
                key("→", Keysym.right)
            }
            .frame(height: row)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .padding(.horizontal, 12)
        .padding(.bottom, closed ? 8 : 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            pad(CGSize(width: size.width, height: size.height - keys))
        }
    }

    private func key(_ title: String, _ keysym: UInt32) -> some View {
        KeyButton(title: title) { model.tap(keysym, modifiers: model.takeStickyModifiers()) }
    }

    private func halfKey(_ title: String, _ keysym: UInt32) -> some View {
        Button {
            model.tap(keysym, modifiers: model.takeStickyModifiers())
        } label: {
            Text(title)
                .font(.caption.monospaced())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonBorderShape(.roundedRectangle(radius: 6))
    }
}

private struct BareDeck<Pad: View>: View {
    let model: SessionModel
    let size: CGSize
    @ViewBuilder let pad: (CGSize) -> Pad
    @State private var trayOpen = UserDefaults.standard.bool(forKey: "labTrayOpen")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            pad(size)
            VStack(alignment: .trailing, spacing: 10) {
                if trayOpen {
                    tray
                        .transition(
                            .asymmetric(
                                insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .bottomTrailing)),
                                removal: .opacity
                            )
                        )
                }
                Button(trayOpen ? "Hide Keys" : "Keys", systemImage: trayOpen ? "xmark" : (model.stickyModifiers.isEmpty ? "command" : "command.circle.fill")) {
                    withAnimation(trayOpen ? .easeOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0)) { trayOpen.toggle() }
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 44, height: 44)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .contentTransition(.symbolEffect(.replace))
            }
            .padding(.trailing, 22)
            .padding(.bottom, 18)
        }
    }

    private var tray: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                key("esc", Keysym.escape)
                ModifierToggle(model: model, title: "⌘", keysym: Keysym.command)
                ModifierToggle(model: model, title: "⌥", keysym: Keysym.option)
                ModifierToggle(model: model, title: "⌃", keysym: Keysym.control)
                ModifierToggle(model: model, title: "⇧", keysym: Keysym.shift)
            }
            HStack(spacing: 6) {
                key("⇥", Keysym.tab)
                key("←", Keysym.left)
                key("↑", Keysym.up)
                key("↓", Keysym.down)
                key("→", Keysym.right)
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .frame(width: min(size.width - 44, 380))
    }

    private func key(_ title: String, _ keysym: UInt32) -> some View {
        KeyButton(title: title) { model.tap(keysym, modifiers: model.takeStickyModifiers()) }
    }
}

private struct RailDeck<Pad: View>: View {
    let model: SessionModel
    @Binding var mode: SessionView.Mode
    @Binding var softKeyboard: Bool
    let size: CGSize
    let disconnect: () -> Void
    @ViewBuilder let pad: (CGSize) -> Pad

    var body: some View {
        VStack(spacing: 0) {
            pad(CGSize(width: size.width, height: size.height - 60))
            GlassEffectContainer {
                HStack(spacing: 8) {
                    Menu {
                        Picker("Touch Mode", selection: $mode) {
                            ForEach(SessionView.Mode.allCases) { mode in
                                Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("Touch Mode: \(mode.rawValue)", systemImage: mode.symbol)
                    }
                    Button(softKeyboard ? "Hide Keyboard" : "Keyboard", systemImage: "keyboard") {
                        softKeyboard.toggle()
                    }
                    KeysMenu(model: model)
                    Menu("More", systemImage: "ellipsis") {
                        Button("Right Click", systemImage: "cursorarrow.rays") {
                            model.click(at: model.pointer, button: .right)
                        }
                        Button("Picture in Picture", systemImage: "pip.enter") {
                            model.pictureInPicture.start()
                        }
                        Button("Refresh Screen", systemImage: "arrow.clockwise") {
                            model.refresh()
                        }
                        Button("Reset Zoom", systemImage: "arrow.down.right.and.arrow.up.left") {
                            model.framing.reset(animated: true)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Disconnect", systemImage: "xmark", role: .close, action: disconnect)
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            }
            .frame(height: 44)
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
    }
}

struct PrototypePicker<Option: Hashable & RawRepresentable & CaseIterable>: View where Option.RawValue == String, Option.AllCases: RandomAccessCollection {
    @Binding var selection: Option
    @State private var highlighted: Option?
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = highlighted ?? selection
        HStack(spacing: 2) {
            ForEach(Array(Option.allCases), id: \.self) { option in
                Button {
                    selection = option
                    withAnimation(reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.25)) { highlighted = option }
                } label: {
                    Text(option.rawValue)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(option == active ? 1 : 0.55))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background {
                            if option == active {
                                Capsule()
                                    .fill(.white.opacity(0.12))
                                    .matchedGeometryEffect(id: "highlight", in: highlight)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(PickerItemStyle())
                .accessibilityAddTraits(option == active ? .isSelected : [])
            }
        }
        .padding(4)
        .background { Capsule().fill(Color(white: 10 / 255).opacity(0.82)) }
        .background(.ultraThinMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1) }
        .shadow(color: .black.opacity(0.24), radius: 12, y: 8)
        .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Prototype variants")
    }
}

private struct PickerItemStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.16), value: configuration.isPressed)
    }
}
