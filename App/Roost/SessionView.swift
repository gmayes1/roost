import RoostKit
import SwiftUI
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

    @Environment(\.dismiss) private var dismiss
    @Bindable var model: SessionModel

    @State private var mode: Mode = .control
    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat?
    @State private var offset: CGSize = .zero
    @State private var offsetAtGestureStart: CGSize?
    @State private var touch: TouchTracking?
    @State private var magnifying = false
    @State private var keyboardText = SessionView.sentinel
    @State private var stickyModifiers: [UInt32] = []
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case canvas, keyboard }
    private static let sentinel = String(repeating: " ", count: 16)

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let layout = DisplayLayout(container: geometry.size, remote: model.remoteSize, zoom: zoom, offset: offset)
                ZStack {
                    Color.black
                    if let frame = model.frame {
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .interpolation(zoom > 1.5 ? .none : .medium)
                            .frame(width: layout.displaySize.width, height: layout.displaySize.height)
                            .position(layout.center)
                        cursorOverlay(layout)
                    }
                    if model.phase == .connecting {
                        ProgressView("Connecting to \(model.title)…")
                            .tint(.white)
                            .foregroundStyle(.white)
                    }
                }
                .clipped()
                .contentShape(.rect)
                .gesture(primaryGesture(layout))
                .simultaneousGesture(magnifyGesture(layout))
            }
            .ignoresSafeArea(edges: .bottom)
            .background(alignment: .bottom) { keyboardField }
            .focusable()
            .focused($focus, equals: .canvas)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                handleHardwareKey(press)
            }
            .navigationTitle(model.remoteName.isEmpty ? model.title : model.remoteName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { sessionToolbar }
            .toolbarVisibility(.hidden, for: .statusBar)
            .alert(model.error?.title ?? "Can't Connect", item: $model.error) { _ in
                Button("OK") { close() }
            } message: { error in
                Text(error.message)
            }
            .onAppear { focus = .canvas }
        }
        .preferredColorScheme(.dark)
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

        ToolbarItem {
            Button(focus == .keyboard ? "Hide Keyboard" : "Keyboard", systemImage: "keyboard") {
                focus = focus == .keyboard ? .canvas : .keyboard
            }
        }
        .visibilityPriority(.high)

        ToolbarItem {
            Button("Right Click", systemImage: "cursorarrow.rays") {
                model.click(at: model.pointer, button: .right)
            }
        }

        ToolbarOverflowMenu {
            Button("Reset Zoom", systemImage: "arrow.down.right.and.arrow.up.left") {
                withAnimation(.snappy) {
                    zoom = 1
                    offset = .zero
                }
            }
            Divider()
            Button("Paste iPhone Clipboard on Mac", systemImage: "doc.on.clipboard") {
                if let text = UIPasteboard.general.string {
                    model.sendClipboard(text)
                    model.tap(0x76, modifiers: [Keysym.command])
                }
            }
            Button("Copy Mac Clipboard", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = model.remoteClipboard
            }
            .disabled(model.remoteClipboard == nil)
            Divider()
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

        ToolbarItem(placement: .topBarPinnedTrailing) {
            Button("Disconnect", systemImage: "xmark", role: .close) { close() }
        }
    }

    private func close() {
        model.disconnect()
        dismiss()
    }

    // MARK: Cursor

    @ViewBuilder
    private func cursorOverlay(_ layout: DisplayLayout) -> some View {
        let position = layout.viewPoint(for: model.pointer)
        if let cursor = model.cursor {
            let scale = max(layout.scale, 0.5)
            Image(decorative: cursor.image, scale: 1)
                .resizable()
                .frame(width: CGFloat(cursor.image.width) * scale, height: CGFloat(cursor.image.height) * scale)
                .position(
                    x: position.x + (CGFloat(cursor.image.width) / 2 - cursor.hotspot.x) * scale,
                    y: position.y + (CGFloat(cursor.image.height) / 2 - cursor.hotspot.y) * scale
                )
                .allowsHitTesting(false)
        } else {
            Circle()
                .strokeBorder(.white, lineWidth: 1.5)
                .background(Circle().fill(.black.opacity(0.4)))
                .frame(width: 12, height: 12)
                .position(position)
                .allowsHitTesting(false)
        }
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
                zoom = min(max(1, base * value.magnification), 6)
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
        TextField("", text: $keyboardText)
            .focused($focus, equals: .keyboard)
            .submitLabel(.return)
            .onSubmit {
                model.tap(Keysym.returnKey, modifiers: takeStickyModifiers())
                focus = .keyboard
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .accessibilityHidden(true)
            .onChange(of: keyboardText) { oldValue, newValue in
                sendKeyboardDiff(from: oldValue, to: newValue)
                if newValue.count < 4 || newValue.count > 400 {
                    keyboardText = Self.sentinel
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    keyButton("esc") { model.tap(Keysym.escape, modifiers: takeStickyModifiers()) }
                    keyButton("tab") { model.tap(Keysym.tab, modifiers: takeStickyModifiers()) }
                    modifierToggle("⌘", Keysym.command)
                    modifierToggle("⌥", Keysym.option)
                    modifierToggle("⌃", Keysym.control)
                    modifierToggle("⇧", Keysym.shift)
                    Spacer()
                    keyButton("←") { model.tap(Keysym.left, modifiers: takeStickyModifiers()) }
                    keyButton("↑") { model.tap(Keysym.up, modifiers: takeStickyModifiers()) }
                    keyButton("↓") { model.tap(Keysym.down, modifiers: takeStickyModifiers()) }
                    keyButton("→") { model.tap(Keysym.right, modifiers: takeStickyModifiers()) }
                }
            }
    }

    private func sendKeyboardDiff(from old: String, to new: String) {
        let shared = zip(old, new).prefix { $0 == $1 }.count
        let removed = old.count - shared
        let inserted = new.dropFirst(shared)
        guard removed > 0 || !inserted.isEmpty else { return }
        if new == Self.sentinel, old.count < 4 || old.count > 400 { return }
        let modifiers = takeStickyModifiers()
        for _ in 0..<removed {
            model.tap(Keysym.backspace, modifiers: modifiers)
        }
        for character in inserted {
            if character == "\n" {
                model.tap(Keysym.returnKey, modifiers: modifiers)
            } else {
                model.type(String(character), modifiers: modifiers)
            }
        }
    }

    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.body.monospaced())
    }

    private func modifierToggle(_ title: String, _ keysym: UInt32) -> some View {
        let on = stickyModifiers.contains(keysym)
        return Button(title) {
            if on { stickyModifiers.removeAll { $0 == keysym } } else { stickyModifiers.append(keysym) }
        }
        .font(.body.weight(on ? .bold : .regular))
        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func takeStickyModifiers() -> [UInt32] {
        defer { stickyModifiers.removeAll() }
        return stickyModifiers
    }

    private func handleHardwareKey(_ press: KeyPress) -> KeyPress.Result {
        guard focus != .keyboard else { return .ignored }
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

    var fitScale: CGFloat {
        guard remote.width > 0, remote.height > 0 else { return 1 }
        return min(container.width / remote.width, container.height / remote.height)
    }

    var scale: CGFloat { fitScale * zoom }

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
        DisplayLayout(container: container, remote: remote, zoom: zoom, offset: offset)
    }

    func clampedOffset(_ proposed: CGSize) -> CGSize {
        let maxX = max(0, (displaySize.width - container.width) / 2)
        let maxY = max(0, (displaySize.height - container.height) / 2)
        return CGSize(width: min(max(-maxX, proposed.width), maxX), height: min(max(-maxY, proposed.height), maxY))
    }
}
