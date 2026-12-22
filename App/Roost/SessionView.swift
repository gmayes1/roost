import RoostKit
import SwiftUI
import TipKit
import UIKit

struct SessionView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case control = "Control"
        case scroll = "Scroll"
        case pan = "Pan"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .control: "cursorarrow.click"
            case .scroll: "arrow.up.and.down"
            case .pan: "hand.draw"
            }
        }
    }

    @Bindable var model: SessionModel

    @State private var badge = BadgeVisibility()
    @State private var mode: Mode =
        Mode(rawValue: UserDefaults.standard.string(forKey: Preferences.defaultTouchMode) ?? "") ?? .control
    @State private var showSettings = false
    @AppStorage(Preferences.fillWhenOpen) private var fillWhenOpen = true
    @AppStorage(Preferences.haptics) private var haptics = true
    @AppStorage(Preferences.sharpenPicture) private var sharpenPicture = true
    @State private var gestures = GestureScratch()
    @State private var feedback = TouchFeedback()
    @State private var softKeyboard = false
    @State private var hardware = HardwareInput()
    @State private var posture: DuoPosture = .unknown
    @State private var fillSize = CGSize.zero
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case canvas, keyboard }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let insets = geometry.safeAreaInsets
                let content = CGRect(
                    x: insets.leading, y: insets.top, width: geometry.size.width, height: geometry.size.height)
                let window = CGSize(
                    width: geometry.size.width + insets.leading + insets.trailing,
                    height: geometry.size.height + insets.top + insets.bottom
                )
                let aspect = model.remoteSize.height > 0 ? model.remoteSize.width / model.remoteSize.height : 16 / 9
                switch DuoLayout.make(posture: posture, content: content, window: window, remoteAspect: aspect) {
                case .display:
                    displayLayout()
                case .split(let screen, let deck):
                    ZStack(alignment: .topLeading) {
                        Color.black
                        ScreenCanvas(
                            model: model, feedback: feedback, gestures: gestures, badge: badge, mode: mode,
                            size: screen.size, fill: posture == .closed
                        )
                        .offset(x: screen.minX, y: screen.minY)
                        TrackpadDeck(
                            model: model, feedback: feedback, gestures: gestures, size: deck.size,
                            screenSize: screen.size, showsKeyStrip: posture != .closed
                        )
                        .offset(x: deck.minX, y: deck.minY)
                    }
                }
            }
            .background { HingeObserver { posture = $0 } }
            .background(alignment: .bottom) { keyboardField }
            .focusable()
            .focused($focus, equals: .canvas)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                handleHardwareKey(press)
            }
            .navigationTitle(isDisplayMode ? "" : (model.remoteName.isEmpty ? model.title : model.remoteName))
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { sessionToolbar }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .toolbarVisibility(.hidden, for: .statusBar)
            .alert(model.error?.title ?? "Can't Connect", item: $model.error) { _ in
                Button("OK") { close() }
            } message: { error in
                Text(error.message)
            }
            .onAppear {
                focus = .canvas
                hardware.start(model: model)
            }
            .onDisappear { hardware.stop() }
            .onChange(of: softKeyboard) {
                if !softKeyboard { focus = .canvas }
            }
        }
        .preferredColorScheme(.dark)
        .modifier(SessionFeedback(view: self))
    }

    private var isDisplayMode: Bool { posture == .unknown || posture == .fullyOpen }

    private func displayLayout() -> some View {
        GeometryReader { full in
            ScreenCanvas(
                model: model, feedback: feedback, gestures: gestures, badge: badge, mode: mode, size: full.size,
                fill: fillWhenOpen
            )
            .onChange(of: full.size, initial: true) { _, size in
                fillSize = size
                model.matchDesktop(aspect: size.width / max(size.height, 1))
            }
        }
        .ignoresSafeArea(edges: .vertical)
    }

    @ToolbarContentBuilder
    private var sessionToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Touch Mode", selection: $mode) {
                    ForEach(Mode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Touch Mode: \(mode.rawValue)", systemImage: mode.symbol)
                    .contentTransition(.symbolEffect(.replace))
            }
            .animation(.snappy(duration: 0.2), value: mode)
        }
        .visibilityPriority(.high)

        if posture == .closed {
            ToolbarItem {
                KeysMenu(model: model)
            }
            .visibilityPriority(.high)
        }

        ToolbarItem {
            Button(
                softKeyboard ? "Hide Keyboard" : "Keyboard",
                systemImage: softKeyboard ? "keyboard.chevron.compact.down" : "keyboard"
            ) {
                softKeyboard.toggle()
            }
            .contentTransition(.symbolEffect(.replace))
            .animation(.snappy(duration: 0.2), value: softKeyboard)
        }
        .visibilityPriority(.high)

        ToolbarItem {
            PerformanceButton(model: model) {
                badge.set(true)
            }
            .popoverTip(BoltTip())
        }
        .visibilityPriority(ToolbarItemVisibilityPriority(higherThan: .high))

        ToolbarOverflowMenu {
            Button("Connection Info", systemImage: "gauge.with.dots.needle.67percent") {
                badge.toggle()
            }
            Button("Right Click", systemImage: "cursorarrow.rays") {
                model.click(at: model.pointer, button: .right)
            }
            Button("Picture in Picture", systemImage: "pip.enter") {
                model.pictureInPicture.start()
            }
            Button("Settings", systemImage: "gearshape") {
                showSettings = true
            }
            Button("Refresh Screen", systemImage: "arrow.clockwise") {
                model.refresh()
            }
            Button("Reset Zoom", systemImage: "arrow.down.right.and.arrow.up.left") {
                model.framing.reset(animated: true)
            }
            ClipboardMenu(model: model, feedback: feedback)
            Menu("Mac Shortcuts", systemImage: "command") {
                Button("Spotlight", systemImage: "magnifyingglass") {
                    model.tap(0x20, modifiers: [Keysym.command])
                }
                Button("Mission Control", systemImage: "rectangle.3.group") {
                    model.tap(Keysym.up, modifiers: [Keysym.control])
                }
                Button("App Switcher", systemImage: "square.stack") {
                    model.tap(Keysym.tab, modifiers: [Keysym.command])
                }
                Button("Force Quit…", systemImage: "xmark.octagon") {
                    model.tap(Keysym.escape, modifiers: [Keysym.command, Keysym.option])
                }
            }
        }

        ToolbarItem(placement: .topBarPinnedTrailing) {
            Button("Disconnect", systemImage: "xmark", role: .close) { close() }
        }
    }

    private func close() {
        hardware.stop()
        model.close()
    }

    private var keyboardField: some View {
        KeyInputField(isActive: $softKeyboard) { text in
            guard !hardware.keyboardLive else { return }
            let modifiers = model.takeStickyModifiers()
            for character in text {
                feedback.typed(String(character))
                if character == "\n" {
                    model.tap(Keysym.returnKey, modifiers: modifiers)
                } else {
                    model.type(String(character), modifiers: modifiers)
                }
            }
        } deleteBackward: {
            guard !hardware.keyboardLive else { return }
            feedback.typed("⌫")
            model.tap(Keysym.backspace, modifiers: model.takeStickyModifiers())
        } accessory: {
            KeyboardAccessory(model: model)
        }
        .frame(width: 1, height: 1)
        .accessibilityHidden(true)
    }

    private func handleHardwareKey(_ press: KeyPress) -> KeyPress.Result {
        guard !softKeyboard else { return .ignored }
        guard !hardware.keyboardLive else { return .handled }
        var modifiers: [UInt32] = []
        if press.modifiers.contains(.command) { modifiers.append(Keysym.command) }
        if press.modifiers.contains(.option) { modifiers.append(Keysym.option) }
        if press.modifiers.contains(.control) { modifiers.append(Keysym.control) }
        if press.modifiers.contains(.shift) { modifiers.append(Keysym.shift) }

        let special: [KeyEquivalent: UInt32] = [
            .return: Keysym.returnKey, .escape: Keysym.escape, .delete: Keysym.backspace,
            .deleteForward: Keysym.delete, .tab: Keysym.tab, .upArrow: Keysym.up, .downArrow: Keysym.down,
            .leftArrow: Keysym.left, .rightArrow: Keysym.right, .home: Keysym.home, .end: Keysym.end,
            .pageUp: Keysym.pageUp, .pageDown: Keysym.pageDown,
        ]
        if let keysym = special[press.key] {
            let symbols: [KeyEquivalent: String] = [
                .return: "⏎", .escape: "⎋", .delete: "⌫", .deleteForward: "⌦", .tab: "⇥",
                .upArrow: "↑", .downArrow: "↓", .leftArrow: "←", .rightArrow: "→",
            ]
            if let symbol = symbols[press.key] { feedback.typed(symbol) }
            model.tap(keysym, modifiers: modifiers)
            return .handled
        }
        guard !press.characters.isEmpty else { return .ignored }
        let text =
            modifiers.isEmpty || modifiers == [Keysym.shift] ? press.characters : press.key.character.lowercased()
        feedback.typed(modifiers.isEmpty || modifiers == [Keysym.shift] ? text : "⌘" + text.uppercased())
        model.type(text, modifiers: modifiers)
        return .handled
    }
}

private struct ScreenCanvas: View {
    let model: SessionModel
    let feedback: TouchFeedback
    let gestures: GestureScratch
    let badge: BadgeVisibility
    let mode: SessionView.Mode
    let size: CGSize
    let fill: Bool
    @AppStorage(Preferences.showLatency) private var showLatency = true

    var body: some View {
        let framing = model.framing
        ZStack {
            Color.black
            RemoteScreen(model: model)
            FeedbackLayer(feedback: feedback)
            ConnectingOverlay(model: model)
        }
        .overlay(alignment: .bottomTrailing) {
            if showLatency {
                LatencyReadout(model: model)
                    .padding(12)
            }
        }
        .overlay(alignment: .bottomLeading) {
            BadgeOverlay(model: model, badge: badge)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(.rect)
        .onChange(of: size, initial: true) { _, newSize in
            model.viewportChanged(newSize)
            framing.setFrame(container: newSize, fill: fill)
        }
        .onChange(of: fill) {
            framing.setFrame(container: size, fill: fill)
        }
        .gesture(primaryGesture)
        .simultaneousGesture(magnifyGesture)
        .gesture(
            SecondaryClickGesture { point in
                feedback.tap(at: point, secondary: true)
                model.click(at: framing.layout.remotePoint(for: point), button: .right)
            }
        )
        .gesture(
            ScrollWheelGesture(began: { gestures.wheel.begin() }) { translation in
                let ticks = gestures.wheel.ticks(for: translation)
                if ticks.dx != 0 || ticks.dy != 0 { model.scroll(dx: ticks.dx, dy: ticks.dy) }
            }
        )
        .onContinuousHover { phase in
            guard case .active(let point) = phase, gestures.touch == nil else { return }
            let remote = model.clamp(framing.layout.remotePoint(for: point))
            if abs(remote.x - model.pointer.x) >= 1 || abs(remote.y - model.pointer.y) >= 1 {
                model.move(to: remote)
                framing.follow()
            }
        }
    }

    private var primaryGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let framing = model.framing
                if gestures.touch == nil {
                    gestures.touch = TouchTracking(start: .now, cancelled: gestures.pinching)
                    switch mode {
                    case .pan:
                        framing.beginGesture()
                    case .control where !gestures.pinching:
                        model.move(to: framing.layout.remotePoint(for: value.startLocation))
                        feedback.beginHold(at: value.startLocation)
                        armLongPress(at: value.startLocation)
                    default:
                        break
                    }
                }
                guard var tracking = gestures.touch, !tracking.cancelled else { return }
                switch mode {
                case .control:
                    let moved = hypot(value.translation.width, value.translation.height)
                    if !tracking.dragging, !tracking.rightClicked, moved > 8 {
                        tracking.dragging = true
                        gestures.longPress?.cancel()
                        feedback.endHold()
                        model.press(at: framing.layout.remotePoint(for: value.startLocation))
                    }
                    if tracking.dragging {
                        model.move(to: framing.layout.remotePoint(for: value.location))
                        framing.follow()
                    }
                case .scroll:
                    let delta = CGSize(
                        width: value.translation.width - tracking.lastTranslation.width
                            + tracking.scrollRemainder.width,
                        height: value.translation.height - tracking.lastTranslation.height
                            + tracking.scrollRemainder.height
                    )
                    let step: CGFloat = 12
                    let ticksX = Int(delta.width / step)
                    let ticksY = Int(delta.height / step)
                    if ticksX != 0 || ticksY != 0 {
                        model.scroll(dx: -ticksX, dy: -ticksY)
                    }
                    tracking.scrollRemainder = CGSize(
                        width: delta.width - CGFloat(ticksX) * step,
                        height: delta.height - CGFloat(ticksY) * step
                    )
                case .pan:
                    framing.pan(by: value.translation)
                }
                tracking.lastTranslation = value.translation
                gestures.touch = tracking
            }
            .onEnded { value in
                gestures.longPress?.cancel()
                feedback.endHold()
                defer { gestures.touch = nil }
                guard let tracking = gestures.touch, !tracking.cancelled, !tracking.rightClicked else { return }
                switch mode {
                case .control:
                    let point = model.framing.layout.remotePoint(for: value.location)
                    if tracking.dragging {
                        model.release(at: point)
                    } else {
                        feedback.tap(at: value.location)
                        model.click(at: point)
                    }
                case .scroll:
                    break
                case .pan:
                    model.framing.endGesture(velocity: value.velocity)
                }
            }
    }

    private func armLongPress(at location: CGPoint) {
        gestures.longPress?.cancel()
        gestures.longPress = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, var tracking = gestures.touch, !tracking.dragging, !tracking.cancelled else {
                return
            }
            tracking.rightClicked = true
            gestures.touch = tracking
            feedback.endHold()
            feedback.tap(at: location, secondary: true)
            model.click(at: model.framing.layout.remotePoint(for: location), button: .right)
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let framing = model.framing
                if !gestures.pinching {
                    gestures.pinching = true
                    if let tracking = gestures.touch, tracking.dragging, mode == .control {
                        model.release(at: model.pointer)
                    }
                    gestures.touch?.cancelled = true
                    gestures.longPress?.cancel()
                    feedback.endHold()
                    framing.beginGesture()
                }
                framing.pinch(magnification: value.magnification, anchor: value.startLocation)
            }
            .onEnded { value in
                gestures.pinching = false
                gestures.touch?.cancelled = true
                model.framing.endGesture(zoomVelocity: value.velocity / max(value.magnification, 0.01))
            }
    }
}

private struct TrackpadDeck: View {
    let model: SessionModel
    let feedback: TouchFeedback
    let gestures: GestureScratch
    let size: CGSize
    let screenSize: CGSize
    let showsKeyStrip: Bool
    @AppStorage(Preferences.pointerSpeed) private var pointerSpeed = 1.0

    var body: some View {
        VStack(spacing: 10) {
            if showsKeyStrip {
                KeyStrip(model: model)
                    .frame(height: 44)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.white.opacity(0.07))
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                TipView(TrackpadTip())
                    .tipBackground(.white.opacity(0.06))
                    .padding(10)
            }
            .contentShape(.rect)
            .gesture(
                SpatialEventGesture()
                    .onChanged { events in
                        TrackpadTip.used = true
                        feedTrackpad(events, padWidth: size.width, screenSize: screenSize)
                    }
                    .onEnded { events in
                        feedTrackpad(events, padWidth: size.width, screenSize: screenSize, ending: true)
                    }
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(width: size.width, height: size.height)
    }

    private func feedTrackpad(
        _ events: SpatialEventCollection, padWidth: CGFloat, screenSize: CGSize, ending: Bool = false
    ) {
        let touches = events.filter { $0.kind == .touch }.map { event in
            Trackpad.Touch(id: event.id.hashValue, location: event.location, ended: ending || event.phase != .active)
        }
        let actions = gestures.trackpad.update(touches, at: ProcessInfo.processInfo.systemUptime)
        let gain = model.remoteSize.width / max(padWidth, 1) * 0.9 * pointerSpeed
        for action in actions {
            switch action {
            case .move(let dx, let dy):
                let boost = 1 + min(hypot(dx, dy) / 10, 2.5)
                model.move(to: CGPoint(x: model.pointer.x + dx * gain * boost, y: model.pointer.y + dy * gain * boost))
                model.framing.follow()
            case .click(let right):
                feedback.tap(at: model.framing.layout.viewPoint(for: model.pointer), secondary: right)
                model.click(at: model.pointer, button: right ? .right : .left)
            case .press:
                model.press(at: model.pointer)
            case .release:
                model.release(at: model.pointer)
            case .scroll(let dx, let dy):
                model.scroll(dx: dx, dy: dy)
            case .zoom(let scale):
                model.framing.zoom(by: scale)
                model.framing.follow()
            }
        }
    }
}

private struct KeyStrip: View {
    let model: SessionModel
    @State private var showArrows = false

    var body: some View {
        HStack(spacing: 6) {
            if showArrows {
                stripButton(Image(systemName: "chevron.left"), label: "Back") {
                    withAnimation(.snappy) { showArrows = false }
                }
                KeyButton(title: "←") { model.tap(Keysym.left, modifiers: model.takeStickyModifiers()) }
                KeyButton(title: "↑") { model.tap(Keysym.up, modifiers: model.takeStickyModifiers()) }
                KeyButton(title: "↓") { model.tap(Keysym.down, modifiers: model.takeStickyModifiers()) }
                KeyButton(title: "→") { model.tap(Keysym.right, modifiers: model.takeStickyModifiers()) }
            } else {
                KeyButton(title: "esc") { model.tap(Keysym.escape, modifiers: model.takeStickyModifiers()) }
                ModifierToggle(model: model, title: "⌘", keysym: Keysym.command)
                ModifierToggle(model: model, title: "⌥", keysym: Keysym.option)
                ModifierToggle(model: model, title: "⌃", keysym: Keysym.control)
                ModifierToggle(model: model, title: "⇧", keysym: Keysym.shift)
                stripButton(Image(systemName: "arrow.up.and.down.and.arrow.left.and.right"), label: "Arrow Keys") {
                    withAnimation(.snappy) { showArrows = true }
                }
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .transition(.blurReplace)
        .padding(.horizontal, 4)
    }

    private func stripButton(_ image: Image, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            image.frame(maxWidth: .infinity, minHeight: 28)
        }
        .accessibilityLabel(label)
    }
}

private struct BadgeOverlay: View {
    let model: SessionModel
    let badge: BadgeVisibility
    @AppStorage(Preferences.showBadge) private var showBadge = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .allowsHitTesting(false)
            if badge.isVisible, model.phase == .connected {
                ConnectionBadge(model: model)
                    .padding(12)
                    .transition(
                        .asymmetric(
                            insertion: reduceMotion
                                ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .bottomLeading)),
                            removal: .opacity
                        )
                    )
            }
        }
        .task(id: model.phase) {
            guard model.phase == .connected, showBadge else { return }
            badge.set(true)
            try? await Task.sleep(for: .seconds(5))
            badge.set(false)
        }
    }
}

@Observable
private final class BadgeVisibility {
    private(set) var isVisible = false

    func set(_ visible: Bool) {
        withAnimation(visible ? .spring(duration: 0.3, bounce: 0) : .easeOut(duration: 0.2)) { isVisible = visible }
    }

    func toggle() {
        set(!isVisible)
    }
}

private struct ConnectingOverlay: View {
    let model: SessionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var busy: Bool { model.phase == .connecting || model.phase == .reconnecting }

    var body: some View {
        ZStack {
            if busy {
                ProgressView(model.phase == .reconnecting ? "Reconnecting…" : model.stage)
                    .padding()
                    .background(.black.opacity(0.6), in: .rect(cornerRadius: 14))
                    .tint(.white)
                    .foregroundStyle(.white)
                    .transition(
                        .asymmetric(
                            insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)),
                            removal: .opacity
                        )
                    )
            }
        }
        .animation(busy ? .spring(duration: 0.3, bounce: 0) : .easeOut(duration: 0.2), value: busy)
    }
}

private struct ClipboardMenu: View {
    let model: SessionModel
    let feedback: TouchFeedback

    var body: some View {
        Menu("Clipboard", systemImage: "doc.on.clipboard") {
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                model.sendClipboard(text)
                model.tap(0x76, modifiers: [Keysym.command])
                feedback.typed("⌘V")
            }
            Button("Copy Mac Clipboard", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = model.remoteClipboard
            }
            .disabled(model.remoteClipboard == nil)
        }
    }
}

private struct KeysMenu: View {
    @Bindable var model: SessionModel

    var body: some View {
        Menu {
            Section("Hold for the Next Key") {
                toggle("Command", "command", Keysym.command)
                toggle("Option", "option", Keysym.option)
                toggle("Control", "control", Keysym.control)
                toggle("Shift", "shift", Keysym.shift)
            }
            Section {
                Button("Escape", systemImage: "escape") {
                    model.tap(Keysym.escape, modifiers: model.takeStickyModifiers())
                }
                Button("Tab", systemImage: "arrow.right.to.line") {
                    model.tap(Keysym.tab, modifiers: model.takeStickyModifiers())
                }
                Button("Return", systemImage: "return") {
                    model.tap(Keysym.returnKey, modifiers: model.takeStickyModifiers())
                }
            }
            Section("Arrows") {
                ControlGroup {
                    Button("Left", systemImage: "arrow.left") {
                        model.tap(Keysym.left, modifiers: model.takeStickyModifiers())
                    }
                    Button("Up", systemImage: "arrow.up") {
                        model.tap(Keysym.up, modifiers: model.takeStickyModifiers())
                    }
                    Button("Down", systemImage: "arrow.down") {
                        model.tap(Keysym.down, modifiers: model.takeStickyModifiers())
                    }
                    Button("Right", systemImage: "arrow.right") {
                        model.tap(Keysym.right, modifiers: model.takeStickyModifiers())
                    }
                }
            }
        } label: {
            Label("Keys", systemImage: model.stickyModifiers.isEmpty ? "command" : "command.circle.fill")
                .contentTransition(.symbolEffect(.replace))
        }
        .animation(.snappy(duration: 0.2), value: model.stickyModifiers.isEmpty)
    }

    private func toggle(_ title: String, _ symbol: String, _ keysym: UInt32) -> some View {
        Toggle(isOn: $model[sticky: keysym]) {
            Label(title, systemImage: symbol)
        }
    }
}

private struct RemoteScreen: View {
    let model: SessionModel

    var body: some View {
        ZStack {
            if let display = model.display, model.hasFrame {
                ZStack {
                    PictureInPictureLayer(pip: model.pictureInPicture)
                    MetalSurface(display: display, viewport: model.framing)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.hasFrame)
    }
}

private final class GestureScratch {
    var touch: TouchTracking?
    var pinching = false
    var longPress: Task<Void, Never>?
    var trackpad = Trackpad()
    var wheel = ScrollAccumulator()
}

private struct TouchTracking {
    var start: Date
    var lastTranslation: CGSize = .zero
    var dragging = false
    var scrollRemainder: CGSize = .zero
    var cancelled = false
    var rightClicked = false
}

private struct ModifierToggle: View {
    let model: SessionModel
    let title: String
    let keysym: UInt32

    var body: some View {
        let on = model.stickyModifiers.contains(keysym)
        Button {
            model.toggleSticky(keysym)
        } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 28)
        }
        .font(.body.weight(on ? .bold : .regular))
        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .animation(.easeOut(duration: 0.15), value: on)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct KeyButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.monospaced())
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity, minHeight: 28)
        }
    }
}

private struct KeyboardAccessory: View {
    let model: SessionModel

    var body: some View {
        HStack(spacing: 6) {
            KeyButton(title: "esc") { model.tap(Keysym.escape, modifiers: model.takeStickyModifiers()) }
            KeyButton(title: "tab") { model.tap(Keysym.tab, modifiers: model.takeStickyModifiers()) }
            ModifierToggle(model: model, title: "⌘", keysym: Keysym.command)
            ModifierToggle(model: model, title: "⌥", keysym: Keysym.option)
            ModifierToggle(model: model, title: "⌃", keysym: Keysym.control)
            ModifierToggle(model: model, title: "⇧", keysym: Keysym.shift)
            Spacer(minLength: 0)
            KeyButton(title: "←") { model.tap(Keysym.left, modifiers: model.takeStickyModifiers()) }
            KeyButton(title: "→") { model.tap(Keysym.right, modifiers: model.takeStickyModifiers()) }
        }
        .buttonStyle(.glass)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .preferredColorScheme(.dark)
    }
}

private struct ConnectionBadge: View {
    let model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(
                model.isHighPerformance ? "High Performance" : "Standard",
                systemImage: model.isHighPerformance ? "bolt.fill" : "display"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(model.isHighPerformance ? .yellow : .white)
            Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
            if !model.isHighPerformance, let reason = model.fallbackReason {
                Text("High Performance unavailable: \(reason)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 320, alignment: .leading)
        .background(.black.opacity(0.65), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        let size = "\(Int(model.remoteSize.width))×\(Int(model.remoteSize.height))"
        let codec = model.isHighPerformance ? "HEVC 4:4:4" : "VNC"
        return "\(codec) · \(size) · \(model.framesPerSecond) fps"
    }
}

private struct PerformanceButton: View {
    let model: SessionModel
    let showInfo: () -> Void

    private enum Status { case active, trying, fellBack, off }

    private var state: Status {
        guard model.wantsHighPerformance else { return .off }
        if model.isHighPerformance { return model.phase == .connected ? .active : .trying }
        return .fellBack
    }

    var body: some View {
        Button {
            model.setHighPerformance(!model.wantsHighPerformance)
            showInfo()
        } label: {
            Label(title, systemImage: symbol)
                .symbolEffect(.pulse, isActive: state == .trying)
                .contentTransition(.symbolEffect(.replace))
        }
        .tint(tint)
        .buttonStyle(.glassProminent)
        .accessibilityValue(detail)
        .accessibilityHint(
            model.wantsHighPerformance
                ? "Turns High Performance off and reconnects" : "Turns High Performance on and reconnects"
        )
        .contextMenu {
            Text(detail)
            if let reason = model.fallbackReason, state == .fellBack { Text(reason) }
            Button("Connection Info", systemImage: "gauge.with.dots.needle.67percent", action: showInfo)
        }
    }

    private var symbol: String {
        switch state {
        case .active, .trying: "bolt.fill"
        case .fellBack: "bolt.trianglebadge.exclamationmark.fill"
        case .off: "bolt.slash"
        }
    }

    private var tint: Color {
        switch state {
        case .active: .yellow
        case .trying: .yellow.opacity(0.7)
        case .fellBack: .orange
        case .off: .gray
        }
    }

    private var title: String {
        model.wantsHighPerformance ? "Turn Off High Performance" : "Turn On High Performance"
    }

    private var detail: String {
        switch state {
        case .active: "High Performance on"
        case .trying: "Starting High Performance"
        case .fellBack: "High Performance unavailable, using standard"
        case .off: "High Performance off"
        }
    }
}

struct BoltTip: Tip {
    var title: Text { Text("High Performance") }
    var message: Text? {
        Text("Yellow means smooth HEVC video is running. Tap to switch modes; touch and hold for details.")
    }
    var image: Image? { Image(systemName: "bolt.fill") }
}

struct TrackpadTip: Tip {
    @Parameter static var used: Bool = false
    var title: Text { Text("Trackpad") }
    var message: Text? {
        Text("Tap to click. Two fingers scroll or right-click. Tap, then drag to move things. Pinch to zoom.")
    }
    var image: Image? { Image(systemName: "hand.point.up.left") }
    var rules: [Rule] { #Rule(Self.$used) { $0 == false } }
}

private struct PictureInPictureLayer: UIViewRepresentable {
    let pip: PictureInPicture

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.pip = pip
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {}

    final class LayerView: UIView {
        var pip: PictureInPicture?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let pip else { return }
            if pip.layer.superlayer !== layer { layer.addSublayer(pip.layer) }
            pip.prepare()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            pip?.layer.frame = bounds
        }
    }
}

private struct SessionFeedback: ViewModifier {
    let view: SessionView
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        view.reactions(content, scenePhase: scenePhase)
    }
}

extension SessionView {
    fileprivate func reactions(_ content: some View, scenePhase: ScenePhase) -> some View {
        content
            .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: model.clickCount) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: model.wantsHighPerformance) { _, _ in haptics }
            .sensoryFeedback(.impact(weight: .light, intensity: 0.4), trigger: model.streamScale) { _, _ in haptics }
            .sensoryFeedback(.impact(weight: .medium, intensity: 0.5), trigger: model.pressCount) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: mode) { _, _ in haptics }
            .sensoryFeedback(trigger: model.stickyModifiers) { (old: [UInt32], new: [UInt32]) -> SensoryFeedback? in
                haptics && abs(new.count - old.count) == 1 ? .selection : nil
            }
            .sensoryFeedback(trigger: model.phase) {
                (old: SessionModel.Phase, new: SessionModel.Phase) -> SensoryFeedback? in
                guard haptics else { return nil }
                switch new {
                case .connected: return .success
                case .reconnecting: return .warning
                case .disconnected where old == .connected: return .error
                default: return nil
                }
            }
            .onChange(of: posture) {
                model.framing.reset(animated: false)
                if isDisplayMode {
                    model.matchDesktop(aspect: fillSize.width / max(fillSize.height, 1))
                } else {
                    model.restoreDesktop()
                }
            }
            .onChange(of: scenePhase) {
                if scenePhase != .active { hardware.releaseHeldKeys() }
                model.sceneChanged(scenePhase)
            }
            .onChange(of: sharpenPicture) { model.display?.sharpensUpscaling = sharpenPicture }
            .onChange(of: model.canResize) {
                if isDisplayMode, fillSize != .zero {
                    model.matchDesktop(aspect: fillSize.width / max(fillSize.height, 1))
                }
            }
    }
}
