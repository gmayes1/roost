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
    @State private var barIsOnSide = false
    @State private var arrangement = DuoLayout.Arrangement.display
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var fillSize = CGSize.zero
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case canvas, keyboard }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let layout = layout(in: geometry)
                ZStack(alignment: .topLeading) {
                    Color.black.ignoresSafeArea()
                    ScreenCanvas(
                        model: model, feedback: feedback, gestures: gestures, badge: badge, mode: mode,
                        size: layout.screen.size, fill: fills(layout.arrangement)
                    )
                    .offset(x: layout.screen.minX, y: layout.screen.minY)
                    if let deck = layout.deck {
                        TrackpadDeck(
                            model: model, feedback: feedback, gestures: gestures, size: deck.size,
                            screenSize: layout.screen.size, showsKeyStrip: layout.arrangement == .folded
                        )
                        .offset(x: deck.minX, y: deck.minY)
                    }
                }
                .onChange(of: layout, initial: true) { _, new in
                    if new.arrangement == .display { fillSize = new.screen.size }
                    arrangement = new.arrangement
                }
            }
            .background(alignment: .bottom) { keyboardField }
            .focusable()
            .focused($focus, equals: .canvas)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                handleHardwareKey(press)
            }
            .modifier(
                SessionBar(
                    isOnSide: $barIsOnSide,
                    name: isDisplayMode ? "" : (model.remoteName.isEmpty ? model.title : model.remoteName))
            )
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { sessionToolbar }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .toolbarVisibility(.hidden, for: .statusBar)
            .onAppear {
                focus = .canvas
                hardware.start(model: model)
            }
            .onDisappear { hardware.stop() }
            .onChange(of: softKeyboard) {
                if !softKeyboard { focus = .canvas }
            }
        }
        .notice(error: $model.error) { close() }
        .preferredColorScheme(.dark)
        .modifier(SessionFeedback(view: self))
    }

    private var typingInSideBar: Bool { softKeyboard && barIsOnSide }
    private var typingInNarrowBar: Bool { typingInSideBar && horizontalSizeClass == .compact }
    private var isDisplayMode: Bool { arrangement == .display }

    private func layout(in geometry: GeometryProxy) -> DuoLayout {
        DuoLayout.make(
            size: geometry.size, topInset: geometry.safeAreaInsets.top, bottomInset: geometry.safeAreaInsets.bottom,
            fold: geometry.reservedRegions(kind: .division).first?.frame,
            stacks: horizontalSizeClass == .compact && verticalSizeClass == .regular,
            remoteAspect: model.remoteSize.height > 0 ? model.remoteSize.width / model.remoteSize.height : 16 / 9)
    }

    private struct DesktopShape: Equatable {
        let size: CGSize?
        let canResize: Bool
    }

    private var desktopShape: DesktopShape {
        DesktopShape(size: isDisplayMode ? fillSize : nil, canResize: model.canResize)
    }

    private func reshapeDesktop() async {
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        if let size = desktopShape.size {
            if size.height > 0 { model.matchDesktop(aspect: size.width / size.height) }
        } else {
            model.restoreDesktop()
        }
    }

    private func fills(_ arrangement: DuoLayout.Arrangement) -> Bool {
        switch arrangement {
        case .display: fillWhenOpen
        case .stacked: true
        case .folded: false
        }
    }

    @ToolbarContentBuilder
    private var sessionToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Disconnect", systemImage: "xmark", role: .close) { close() }
                .buttonStyle(PegButtonStyle(fill: Palette.roof))
        }
        .sharedBackgroundVisibility(.hidden)
        .axisBehavior(.verticalPreferred)

        if !typingInSideBar {
            ToolbarItem {
                PegMenu(title: "Touch Mode: \(mode.rawValue)", symbol: mode.symbol) {
                    ForEach(Mode.allCases) { choice in
                        MenuPlank(title: choice.rawValue, symbol: choice.symbol, selected: choice == mode) {
                            mode = choice
                        }
                    }
                }
            }
            .sharedBackgroundVisibility(.hidden)
            .axisBehavior(.verticalPreferred)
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
            .animation(Motion.swap, value: softKeyboard)
            .buttonStyle(PegButtonStyle())
        }
        .sharedBackgroundVisibility(.hidden)
        .axisBehavior(.verticalPreferred)
        .visibilityPriority(.high)

        if arrangement != .folded, verticalSizeClass == .regular, !typingInSideBar {
            ToolbarItem {
                KeysMenu(model: model)
            }
            .sharedBackgroundVisibility(.hidden)
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(.high)
        }

        if !typingInSideBar {
            ToolbarItem {
                PerformanceButton(model: model) {
                    badge.set(true)
                }
                .popoverTip(BoltTip())
            }
            .sharedBackgroundVisibility(.hidden)
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(ToolbarItemVisibilityPriority(higherThan: .high))
        }

        if !typingInNarrowBar {
            ToolbarItem {
                PegMenu(title: "Mac Controls", symbol: "slider.horizontal.3") { controlsMenu }
            }
            .sharedBackgroundVisibility(.hidden)
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(.high)
        }
    }

    @ViewBuilder
    private var controlsMenu: some View {
        if arrangement != .folded, verticalSizeClass == .compact { KeyGrid(model: model) }
        MenuPlank(title: "Connection Info", symbol: "gauge.with.dots.needle.67percent") { badge.toggle() }
        MenuPlank(title: "Right Click", symbol: "cursorarrow.rays") {
            model.click(at: model.pointer, button: .right)
        }
        MenuPlank(title: "Picture in Picture", symbol: "pip.enter") { model.pictureInPicture.start() }
        MenuPlank(title: "Refresh Screen", symbol: "arrow.clockwise") { model.refresh() }
        MenuPlank(title: "Reset Zoom", symbol: "arrow.down.right.and.arrow.up.left") {
            model.framing.reset(animated: true)
        }
        MenuPlank(title: "Settings", symbol: "gearshape.fill", waits: true) { showSettings = true }
        MenuHeading(title: "Clipboard")
        ClipboardPlanks(model: model, feedback: feedback)
        MenuHeading(title: "Mac Shortcuts")
        MenuPlank(title: "Spotlight", symbol: "magnifyingglass") { model.tap(0x20, modifiers: [Keysym.command]) }
        MenuPlank(title: "Mission Control", symbol: "rectangle.3.group") {
            model.tap(Keysym.up, modifiers: [Keysym.control])
        }
        MenuPlank(title: "App Switcher", symbol: "square.stack") {
            model.tap(Keysym.tab, modifiers: [Keysym.command])
        }
        MenuPlank(title: "Force Quit…", symbol: "xmark.octagon") {
            model.tap(Keysym.escape, modifiers: [Keysym.command, Keysym.option])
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

private struct SessionBar: ViewModifier {
    @Binding var isOnSide: Bool
    let name: String
    @Environment(\.toolbarVerticalEdge) private var barEdge

    func body(content: Content) -> some View {
        content
            .navigationTitle(barEdge == nil ? name : "")
            .onChange(of: barEdge, initial: true) { isOnSide = barEdge != nil }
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
            if showLatency, !badge.isVisible || size.width > 560 {
                LatencyReadout(model: model)
                    .padding(Space.m)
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
        VStack(spacing: Space.s) {
            if showsKeyStrip {
                KeyStrip(model: model)
                    .frame(height: 44)
            }
            ZStack {
                RoundedRectangle(cornerRadius: Radius.deck, style: .continuous)
                    .fill(Palette.moss)
                    .wood(seed: 11, strength: 0.22)
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.deck, style: .continuous)
                            .strokeBorder(Palette.cream.opacity(0.35), lineWidth: 2)
                    }
                    .handCut(seed: 11)
                TipView(TrackpadTip())
                    .padding(Space.m)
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
        HStack(spacing: Space.s) {
            if showArrows {
                stripButton(Image(systemName: "chevron.left"), label: "Back") {
                    withAnimation(Motion.swap) { showArrows = false }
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
                    withAnimation(Motion.swap) { showArrows = true }
                }
            }
        }
        .transition(.blurReplace)
        .padding(.horizontal, 4)
    }

    private func stripButton(_ image: Image, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            image.frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(KeycapStyle())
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
                    .padding(Space.m)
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
        withAnimation(visible ? Motion.arrive : Motion.leave) { isVisible = visible }
    }

    func toggle() {
        set(!isVisible)
    }
}

private struct ConnectingOverlay: View {
    let model: SessionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var busy: Bool { model.phase == .connecting || model.phase == .reconnecting }
    private var arriving: Bool { !model.hasFrame && (busy || model.phase == .connected) }

    private var title: String {
        switch model.phase {
        case .reconnecting: "Reconnecting…"
        case .connected: "Opening the picture…"
        default: model.stage
        }
    }

    var body: some View {
        ZStack {
            if arriving {
                ArrivalWall(title: title)
                    .transition(
                        reduceMotion ? AnyTransition.opacity : AnyTransition(IrisTransition(center: ArrivalWall.hole)))
            } else if busy {
                ReturnCard(title: title)
                    .transition(
                        .asymmetric(
                            insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)),
                            removal: .opacity
                        )
                    )
            }
        }
        .animation(reduceMotion ? Motion.leave : Motion.iris, value: arriving)
        .animation(busy ? Motion.arrive : Motion.leave, value: busy)
    }
}

private struct ClipboardPlanks: View {
    let model: SessionModel
    let feedback: TouchFeedback
    @Environment(\.pegMenu) private var menu

    var body: some View {
        MenuPlank(title: "Copy Mac Clipboard", symbol: "doc.on.doc") {
            UIPasteboard.general.string = model.remoteClipboard
        }
        .disabled(model.remoteClipboard == nil)
        PasteButton(payloadType: String.self) { strings in
            guard let text = strings.first else { return }
            model.sendClipboard(text)
            model.tap(0x76, modifiers: [Keysym.command])
            feedback.typed("⌘V")
            menu?.close()
        }
        .labelStyle(.titleAndIcon)
        .tint(Palette.leaf)
        .padding(.horizontal, Space.s)
        .frame(minHeight: 44)
    }
}

private struct KeysMenu: View {
    let model: SessionModel

    var body: some View {
        PegMenu(
            title: "Keys", symbol: "command", fill: model.stickyModifiers.isEmpty ? Palette.cream : Palette.yolk
        ) {
            KeyGrid(model: model)
        }
    }
}

private struct KeyGrid: View {
    let model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            MenuHeading(title: "Hold for the Next Key")
            HStack(spacing: Space.s) {
                ModifierToggle(model: model, title: "⌘", keysym: Keysym.command)
                ModifierToggle(model: model, title: "⌥", keysym: Keysym.option)
                ModifierToggle(model: model, title: "⌃", keysym: Keysym.control)
                ModifierToggle(model: model, title: "⇧", keysym: Keysym.shift)
            }
            HStack(spacing: Space.s) {
                key("esc", Keysym.escape)
                key("tab", Keysym.tab)
                key("return", Keysym.returnKey)
            }
            HStack(spacing: Space.s) {
                key("←", Keysym.left)
                key("↑", Keysym.up)
                key("↓", Keysym.down)
                key("→", Keysym.right)
            }
        }
        .padding(.horizontal, Space.s)
        .padding(.bottom, Space.m)
    }

    private func key(_ title: String, _ keysym: UInt32) -> some View {
        KeyButton(title: title) { model.tap(keysym, modifiers: model.takeStickyModifiers()) }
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
            Text(title).frame(maxWidth: .infinity, minHeight: 38)
        }
        .font(.body.weight(on ? .heavy : .medium))
        .buttonStyle(KeycapStyle(held: on))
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
                .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(KeycapStyle())
    }
}

private struct KeyboardAccessory: View {
    let model: SessionModel

    var body: some View {
        HStack(spacing: Space.s) {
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
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .preferredColorScheme(.dark)
    }
}

private struct ConnectionBadge: View {
    let model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Label(
                model.isHighPerformance ? "High Performance" : "Standard",
                systemImage: model.isHighPerformance ? "bolt.fill" : "display"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.ink)
            Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Palette.bark)
            if !model.isHighPerformance, let reason = model.fallbackReason {
                Text("High Performance unavailable: \(reason)")
                    .font(.caption2)
                    .foregroundStyle(Palette.brick)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 320, alignment: .leading)
        .background { Plate(seed: 3) }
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
                .symbolRenderingMode(.monochrome)
        }
        .buttonStyle(PegButtonStyle(fill: tint, ink: state == .fellBack ? Palette.brick : Palette.ink))
        .accessibilityValue(detail)
        .accessibilityHint(
            model.wantsHighPerformance
                ? "Turns High Performance off and reconnects" : "Turns High Performance on and reconnects"
        )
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
        case .active, .trying: Palette.yolk
        case .fellBack: Palette.cream
        case .off: Palette.sand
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
        Text("Yellow means smooth HEVC video is running. Tap to switch modes.")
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
            .onChange(of: arrangement) {
                model.framing.reset(animated: false)
            }
            .task(id: desktopShape) { await reshapeDesktop() }
            .onChange(of: scenePhase) {
                if scenePhase != .active { hardware.releaseHeldKeys() }
                model.sceneChanged(scenePhase)
            }
            .onChange(of: sharpenPicture) { model.display?.sharpensUpscaling = sharpenPicture }
    }
}
