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

    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: SessionModel

    @State private var showInfo = false
    @State private var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: Preferences.defaultTouchMode) ?? "") ?? .control
    @State private var showSettings = false
    @AppStorage(Preferences.fillWhenOpen) private var fillWhenOpen = true
    @AppStorage(Preferences.haptics) private var haptics = true
    @AppStorage(Preferences.showBadge) private var showBadge = true
    @AppStorage(Preferences.pointerSpeed) private var pointerSpeed = 1.0
    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat?
    @State private var offset: CGSize = .zero
    @State private var offsetAtGestureStart: CGSize?
    @State private var touch: TouchTracking?
    @State private var magnifying = false
    @State private var softKeyboard = false
    @State private var hardware = HardwareInput()
    @State private var posture: DuoPosture = .unknown
    @State private var trackpad = Trackpad()
    @State private var wheel = ScrollAccumulator()
    @State private var fillSize = CGSize.zero
    @State private var showArrows = false
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case canvas, keyboard }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let insets = geometry.safeAreaInsets
                let content = CGRect(x: insets.leading, y: insets.top, width: geometry.size.width, height: geometry.size.height)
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
                        screenCanvas(size: screen.size, fill: posture == .closed)
                            .offset(x: screen.minX, y: screen.minY)
                        deckView(size: deck.size, screenSize: screen.size)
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
            .onChange(of: scenePhase) {
                if scenePhase != .active { hardware.releaseHeldKeys() }
            }
            .onChange(of: softKeyboard) {
                if !softKeyboard { focus = .canvas }
            }
        }
        .preferredColorScheme(.dark)
        .modifier(SessionFeedback(view: self))
    }

    // MARK: Layouts

    private static let stripHeight: CGFloat = 44

    private var isDisplayMode: Bool { posture == .unknown || posture == .fullyOpen }

    /// Open flat: the Mac fills the whole Duo, edge to edge under the toolbar, and the Mac is asked to match its shape.
    private func displayLayout() -> some View {
        GeometryReader { full in
            screenCanvas(size: full.size, fill: fillWhenOpen)
                .onChange(of: full.size, initial: true) { _, size in
                    fillSize = size
                    model.matchDesktop(aspect: size.width / max(size.height, 1))
                }
        }
        .ignoresSafeArea(edges: .vertical)
    }

    private func screenCanvas(size: CGSize, fill: Bool = false) -> some View {
        let layout = DisplayLayout(container: size, remote: model.remoteSize, zoom: zoom, offset: offset, fill: fill)
        return ZStack {
            Color.black
            RemoteScreen(model: model, layout: layout)
            if model.phase == .connecting || model.phase == .reconnecting {
                ProgressView(model.phase == .reconnecting ? "Reconnecting…" : model.stage)
                    .padding()
                    .background(.black.opacity(0.6), in: .rect(cornerRadius: 14))
                    .tint(.white)
                    .foregroundStyle(.white)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if showInfo, model.phase == .connected {
                ConnectionBadge(model: model)
                    .padding(12)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomLeading)))
            }
        }
        .task(id: model.phase) {
            guard model.phase == .connected, showBadge else { return }
            withAnimation(.snappy) { showInfo = true }
            try? await Task.sleep(for: .seconds(5))
            withAnimation(.smooth) { showInfo = false }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(.rect)
        .onChange(of: size, initial: true) { _, newSize in
            model.viewportChanged(newSize)
        }
        .gesture(primaryGesture(layout))
        .simultaneousGesture(magnifyGesture(layout))
        .gesture(SecondaryClickGesture { point in
            model.click(at: layout.remotePoint(for: point), button: .right)
        })
        .gesture(ScrollWheelGesture(began: { wheel.begin() }) { translation in
            let ticks = wheel.ticks(for: translation)
            if ticks.dx != 0 || ticks.dy != 0 { model.scroll(dx: ticks.dx, dy: ticks.dy) }
        })
        .onContinuousHover { phase in
            guard case .active(let point) = phase, touch == nil else { return }
            let remote = model.clamp(layout.remotePoint(for: point))
            if abs(remote.x - model.pointer.x) >= 1 || abs(remote.y - model.pointer.y) >= 1 {
                model.move(to: remote)
                follow(layout)
            }
        }
    }

    private func deckView(size: CGSize, screenSize: CGSize) -> some View {
        VStack(spacing: 10) {
            if posture != .closed {
                keyStrip
                    .frame(height: Self.stripHeight)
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
                    .onEnded { events in feedTrackpad(events, padWidth: size.width, screenSize: screenSize, ending: true) }
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(width: size.width, height: size.height)
    }

    /// Keys most sessions need, with arrows one tap away so the strip fits the outer screen without scrolling.
    private var keyStrip: some View {
        HStack(spacing: 6) {
            if showArrows {
                stripButton(Image(systemName: "chevron.left"), label: "Back") {
                    withAnimation(.snappy) { showArrows = false }
                }
                keyButton("←") { model.tap(Keysym.left, modifiers: model.takeStickyModifiers()) }
                keyButton("↑") { model.tap(Keysym.up, modifiers: model.takeStickyModifiers()) }
                keyButton("↓") { model.tap(Keysym.down, modifiers: model.takeStickyModifiers()) }
                keyButton("→") { model.tap(Keysym.right, modifiers: model.takeStickyModifiers()) }
            } else {
                keyButton("esc") { model.tap(Keysym.escape, modifiers: model.takeStickyModifiers()) }
                modifierToggle("⌘", Keysym.command)
                modifierToggle("⌥", Keysym.option)
                modifierToggle("⌃", Keysym.control)
                modifierToggle("⇧", Keysym.shift)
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

    // MARK: Trackpad

    private func feedTrackpad(_ events: SpatialEventCollection, padWidth: CGFloat, screenSize: CGSize, ending: Bool = false) {
        let touches = events.filter { $0.kind == .touch }.map { event in
            Trackpad.Touch(id: event.id.hashValue, location: event.location, ended: ending || event.phase != .active)
        }
        let actions = trackpad.update(touches, at: ProcessInfo.processInfo.systemUptime)
        let gain = model.remoteSize.width / max(padWidth, 1) * 0.9 * pointerSpeed
        for action in actions {
            switch action {
            case .move(let dx, let dy):
                let boost = 1 + min(hypot(dx, dy) / 10, 2.5)
                model.move(to: CGPoint(x: model.pointer.x + dx * gain * boost, y: model.pointer.y + dy * gain * boost))
                follow(DisplayLayout(container: screenSize, remote: model.remoteSize, zoom: zoom, offset: offset, fill: posture == .closed))
            case .click(let right):
                model.click(at: model.pointer, button: right ? .right : .left)
            case .press:
                model.press(at: model.pointer)
            case .release:
                model.release(at: model.pointer)
            case .scroll(let dx, let dy):
                model.scroll(dx: dx, dy: dy)
            case .zoom(let scale):
                let layout = DisplayLayout(container: screenSize, remote: model.remoteSize, zoom: zoom, offset: offset, fill: posture == .closed)
                zoom = min(max(layout.minimumZoom, zoom * scale), 6)
                let zoomed = layout.with(zoom: zoom)
                offset = zoomed.clampedOffset(offset)
                follow(zoomed.with(offset: offset))
            }
        }
    }

    private func follow(_ layout: DisplayLayout) {
        guard layout.displaySize.width > layout.container.width + 1 || layout.displaySize.height > layout.container.height + 1 else { return }
        let point = layout.viewPoint(for: model.pointer)
        let margin = min(layout.container.width, layout.container.height) * 0.2
        var shift = CGSize.zero
        if point.x < margin { shift.width = margin - point.x }
        if point.x > layout.container.width - margin { shift.width = layout.container.width - margin - point.x }
        if point.y < margin { shift.height = margin - point.y }
        if point.y > layout.container.height - margin { shift.height = layout.container.height - margin - point.y }
        guard shift != .zero else { return }
        offset = layout.clampedOffset(CGSize(width: offset.width + shift.width, height: offset.height + shift.height))
    }

    // MARK: Toolbar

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
            }
        }
        .visibilityPriority(.high)

        if posture == .closed {
            ToolbarItem {
                keysMenu
            }
            .visibilityPriority(.high)
        }

        ToolbarItem {
            Button(softKeyboard ? "Hide Keyboard" : "Keyboard", systemImage: "keyboard") {
                softKeyboard.toggle()
            }
        }
        .visibilityPriority(.high)

        ToolbarItem {
            PerformanceButton(model: model) {
                withAnimation(.snappy) { showInfo = true }
            }
            .popoverTip(BoltTip())
        }
        .visibilityPriority(ToolbarItemVisibilityPriority(higherThan: .high))

        ToolbarOverflowMenu {
            Button("Connection Info", systemImage: "gauge.with.dots.needle.67percent") {
                withAnimation(.snappy) { showInfo.toggle() }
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
                withAnimation(.snappy) {
                    zoom = 1
                    offset = .zero
                }
            }
            Menu("Clipboard", systemImage: "doc.on.clipboard") {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    model.sendClipboard(text)
                    model.tap(0x76, modifiers: [Keysym.command])
                }
                Button("Copy Mac Clipboard", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = model.remoteClipboard
                }
                .disabled(model.remoteClipboard == nil)
            }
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

    /// On the outer screen the keys live in the right gutter instead of a strip, leaving the trackpad room.
    private var keysMenu: some View {
        Menu {
            Section("Hold for the Next Key") {
                modifierToggleItem("Command", "command", Keysym.command)
                modifierToggleItem("Option", "option", Keysym.option)
                modifierToggleItem("Control", "control", Keysym.control)
                modifierToggleItem("Shift", "shift", Keysym.shift)
            }
            Section {
                Button("Escape", systemImage: "escape") { model.tap(Keysym.escape, modifiers: model.takeStickyModifiers()) }
                Button("Tab", systemImage: "arrow.right.to.line") { model.tap(Keysym.tab, modifiers: model.takeStickyModifiers()) }
                Button("Return", systemImage: "return") { model.tap(Keysym.returnKey, modifiers: model.takeStickyModifiers()) }
            }
            Section("Arrows") {
                ControlGroup {
                    Button("Left", systemImage: "arrow.left") { model.tap(Keysym.left, modifiers: model.takeStickyModifiers()) }
                    Button("Up", systemImage: "arrow.up") { model.tap(Keysym.up, modifiers: model.takeStickyModifiers()) }
                    Button("Down", systemImage: "arrow.down") { model.tap(Keysym.down, modifiers: model.takeStickyModifiers()) }
                    Button("Right", systemImage: "arrow.right") { model.tap(Keysym.right, modifiers: model.takeStickyModifiers()) }
                }
            }
        } label: {
            Label("Keys", systemImage: model.stickyModifiers.isEmpty ? "command" : "command.circle.fill")
        }
    }

    private func modifierToggleItem(_ title: String, _ symbol: String, _ keysym: UInt32) -> some View {
        Toggle(isOn: $model[sticky: keysym]) {
            Label(title, systemImage: symbol)
        }
    }

    private func close() {
        hardware.stop()
        model.close()
    }

    // MARK: Gestures

    private struct TouchTracking {
        var start: Date
        var startLocation: CGPoint
        var lastTranslation: CGSize = .zero
        var dragging = false
        var scrollRemainder: CGSize = .zero
    }

    private func primaryGesture(_ layout: DisplayLayout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !magnifying else { return }
                var tracking = touch ?? TouchTracking(start: .now, startLocation: value.startLocation)
                switch mode {
                case .control:
                    let moved = hypot(value.translation.width, value.translation.height)
                    if !tracking.dragging, moved > 8 {
                        tracking.dragging = true
                        model.press(at: layout.remotePoint(for: value.startLocation))
                    }
                    if tracking.dragging {
                        model.move(to: layout.remotePoint(for: value.location))
                        follow(layout)
                    }
                case .scroll:
                    let delta = CGSize(
                        width: value.translation.width - tracking.lastTranslation.width + tracking.scrollRemainder.width,
                        height: value.translation.height - tracking.lastTranslation.height + tracking.scrollRemainder.height
                    )
                    let step: CGFloat = 12
                    let ticksX = Int(delta.width / step), ticksY = Int(delta.height / step)
                    if ticksX != 0 || ticksY != 0 {
                        model.scroll(dx: -ticksX, dy: -ticksY)
                    }
                    tracking.scrollRemainder = CGSize(
                        width: delta.width - CGFloat(ticksX) * step,
                        height: delta.height - CGFloat(ticksY) * step
                    )
                case .pan:
                    let base = offsetAtGestureStart ?? offset
                    offsetAtGestureStart = base
                    offset = layout.clampedOffset(CGSize(
                        width: base.width + value.translation.width,
                        height: base.height + value.translation.height
                    ))
                }
                tracking.lastTranslation = value.translation
                touch = tracking
            }
            .onEnded { value in
                defer {
                    touch = nil
                    offsetAtGestureStart = nil
                }
                guard let tracking = touch, !magnifying, mode == .control else { return }
                let point = layout.remotePoint(for: value.location)
                if tracking.dragging {
                    model.release(at: point)
                } else if Date.now.timeIntervalSince(tracking.start) > 0.5 {
                    model.click(at: point, button: .right)
                } else {
                    model.click(at: point)
                }
            }
    }

    private func magnifyGesture(_ layout: DisplayLayout) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if !magnifying, let tracking = touch, tracking.dragging {
                    model.release(at: model.pointer)
                }
                magnifying = true
                let base = zoomAtGestureStart ?? zoom
                zoomAtGestureStart = base
                zoom = min(max(layout.minimumZoom, base * value.magnification), 6)
                offset = layout.with(zoom: zoom).clampedOffset(offset)
            }
            .onEnded { _ in
                zoomAtGestureStart = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    magnifying = false
                }
            }
    }

    // MARK: Keyboard

    private var keyboardField: some View {
        KeyInputField(isActive: $softKeyboard) { text in
            guard !hardware.keyboardLive else { return }
            let modifiers = model.takeStickyModifiers()
            for character in text {
                if character == "\n" {
                    model.tap(Keysym.returnKey, modifiers: modifiers)
                } else {
                    model.type(String(character), modifiers: modifiers)
                }
            }
        } deleteBackward: {
            guard !hardware.keyboardLive else { return }
            model.tap(Keysym.backspace, modifiers: model.takeStickyModifiers())
        } accessory: {
            KeyboardAccessory(model: model)
        }
        .frame(width: 1, height: 1)
        .accessibilityHidden(true)
    }

    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        KeyButton(title: title, action: action)
    }

    private func modifierToggle(_ title: String, _ keysym: UInt32) -> some View {
        ModifierToggle(model: model, title: title, keysym: keysym)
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
            model.tap(keysym, modifiers: modifiers)
            return .handled
        }
        guard !press.characters.isEmpty else { return .ignored }
        let text = modifiers.isEmpty || modifiers == [Keysym.shift] ? press.characters : press.key.character.lowercased()
        model.type(text, modifiers: modifiers)
        return .handled
    }
}

/// Maps between view coordinates and remote framebuffer pixels for an aspect-fit, zoomed, panned display.
struct DisplayLayout {
    let container: CGSize
    let remote: CGSize
    let zoom: CGFloat
    let offset: CGSize
    var fill = false

    var fitScale: CGFloat {
        guard remote.width > 0, remote.height > 0 else { return 1 }
        let x = container.width / remote.width, y = container.height / remote.height
        return fill ? max(x, y) : min(x, y)
    }

    var scale: CGFloat { fitScale * zoom }

    /// Zooming out stops when the whole remote screen fits; in fill mode that is below 1.
    var minimumZoom: CGFloat {
        guard fill, remote.width > 0, remote.height > 0 else { return 1 }
        let x = container.width / remote.width, y = container.height / remote.height
        return min(x, y) / max(x, y)
    }

    func with(offset: CGSize) -> DisplayLayout {
        DisplayLayout(container: container, remote: remote, zoom: zoom, offset: offset, fill: fill)
    }

    var displaySize: CGSize { CGSize(width: remote.width * scale, height: remote.height * scale) }

    var center: CGPoint {
        CGPoint(x: container.width / 2 + offset.width, y: container.height / 2 + offset.height)
    }

    var origin: CGPoint {
        CGPoint(x: center.x - displaySize.width / 2, y: center.y - displaySize.height / 2)
    }

    func remotePoint(for viewPoint: CGPoint) -> CGPoint {
        CGPoint(x: (viewPoint.x - origin.x) / scale, y: (viewPoint.y - origin.y) / scale)
    }

    func viewPoint(for remotePoint: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + remotePoint.x * scale, y: origin.y + remotePoint.y * scale)
    }

    func with(zoom: CGFloat) -> DisplayLayout {
        DisplayLayout(container: container, remote: remote, zoom: zoom, offset: offset, fill: fill)
    }

    func clampedOffset(_ proposed: CGSize) -> CGSize {
        let maxX = max(0, (displaySize.width - container.width) / 2)
        let maxY = max(0, (displaySize.height - container.height) / 2)
        return CGSize(width: min(max(-maxX, proposed.width), maxX), height: min(max(-maxY, proposed.height), maxY))
    }
}

/// The live Mac screen and its cursor. It reads the per-tile revision and the pointer itself, so a new tile or a
/// pointer move redraws only this view, not the session's gestures and overlays.
private struct RemoteScreen: View {
    let model: SessionModel
    let layout: DisplayLayout

    var body: some View {
        if let display = model.display, model.hasFrame {
            PictureInPictureLayer(pip: model.pictureInPicture)
            MetalSurface(display: display, placement: placement, revision: model.revision)
            if model.cursor == nil {
                Circle()
                    .strokeBorder(.white, lineWidth: 1.5)
                    .background(Circle().fill(.black.opacity(0.4)))
                    .frame(width: 12, height: 12)
                    .position(layout.viewPoint(for: model.pointer))
                    .allowsHitTesting(false)
            }
        }
    }

    private var placement: RemoteDisplay.Placement {
        let screen = CGRect(origin: layout.origin, size: layout.displaySize)
        var cursorRect: CGRect?
        if let cursor = model.cursor {
            let scale = max(layout.scale, 0.5)
            let tip = layout.viewPoint(for: model.pointer)
            cursorRect = CGRect(
                x: tip.x - cursor.hotspot.x * scale,
                y: tip.y - cursor.hotspot.y * scale,
                width: CGFloat(cursor.width) * scale,
                height: CGFloat(cursor.height) * scale
            )
        }
        return RemoteDisplay.Placement(screen: screen, cursor: cursorRect, nearest: layout.zoom > 1.5)
    }
}

/// A sticky modifier key. It reads the held modifiers itself, so it stays current inside the keyboard's
/// accessory, which SwiftUI hosts outside the session view.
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

/// The key row above the on-screen keyboard.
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

/// Says which kind of session is running, how fast it is drawing, and why High Performance wasn't used.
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

/// Always-visible bolt: shows whether High Performance is running and turns it on or off for this Mac.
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
        .accessibilityHint(model.wantsHighPerformance ? "Turns High Performance off and reconnects" : "Turns High Performance on and reconnects")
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
    var message: Text? { Text("Yellow means smooth HEVC video is running. Tap to switch modes; touch and hold for details.") }
    var image: Image? { Image(systemName: "bolt.fill") }
}

struct TrackpadTip: Tip {
    @Parameter static var used: Bool = false
    var title: Text { Text("Trackpad") }
    var message: Text? { Text("Tap to click. Two fingers scroll or right-click. Tap, then drag to move things. Pinch to zoom.") }
    var image: Image? { Image(systemName: "hand.point.up.left") }
    var rules: [Rule] { #Rule(Self.$used) { $0 == false } }
}


/// Hosts the Picture in Picture layer under the Metal surface, so PiP can start from the live screen.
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

/// Haptics and reactions to posture, scene and resize changes, kept apart so the body type-checks quickly.
private struct SessionFeedback: ViewModifier {
    let view: SessionView

    func body(content: Content) -> some View {
        view.reactions(content)
    }
}

extension SessionView {
    fileprivate func reactions(_ content: some View) -> some View {
        content
            .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: model.clickCount) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: model.wantsHighPerformance) { _, _ in haptics }
            .sensoryFeedback(trigger: model.phase) { (old: SessionModel.Phase, new: SessionModel.Phase) -> SensoryFeedback? in
                guard haptics else { return nil }
                switch new {
                case .connected: return .success
                case .disconnected where old == .connected: return .error
                default: return nil
                }
            }
            .onChange(of: posture) {
                zoom = 1
                offset = .zero
                if isDisplayMode {
                    model.matchDesktop(aspect: fillSize.width / max(fillSize.height, 1))
                } else {
                    model.restoreDesktop()
                }
            }
            .onChange(of: scenePhase) {
                model.sceneChanged(scenePhase)
            }
            .onChange(of: model.canResize) {
                if isDisplayMode, fillSize != .zero {
                    model.matchDesktop(aspect: fillSize.width / max(fillSize.height, 1))
                }
            }
    }
}
