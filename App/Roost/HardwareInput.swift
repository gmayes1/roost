import GameController
import RoostKit
import UIKit

/// Raw keyboard and mouse input through GameController.
///
/// `GCKeyboard` reports every key by its hardware code, so modifiers on their own, Caps Lock and the right-hand
/// modifiers reach the Mac exactly as pressed. `GCMouse` reports raw movement and every button: while the mouse
/// is captured (pointer lock) it drives the Mac's pointer directly; otherwise UIKit handles the pointer and only
/// the extra buttons come through here (back and forward).
@MainActor
final class HardwareInput {
    private weak var model: SessionModel?
    private var observers: [NSObjectProtocol] = []
    /// True once a key event has arrived through GameController; from then on UIKit key presses are ignored.
    private(set) var keyboardLive = false
    private(set) var mouseConnected = false
    var onMouseConnectionChange: ((Bool) -> Void)?
    private var scrollRemainder = CGSize.zero
    private var held: Set<UInt32> = []

    func start(model: SessionModel) {
        self.model = model
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attachKeyboard() }
            },
            center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.releaseHeldKeys()
                    self?.keyboardLive = false
                }
            },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseHeldKeys() }
            },
            center.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attachMouse() }
            },
            center.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attachMouse() }
            },
        ]
        attachKeyboard()
        attachMouse()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
        GCMouse.current?.mouseInput?.mouseMovedHandler = nil
        releaseHeldKeys()
    }

    /// Lets go of anything still down, so the Mac never sees a stuck modifier.
    func releaseHeldKeys() {
        for keysym in held { model?.key(keysym, down: false) }
        held.removeAll()
    }

    // MARK: Keyboard

    private func attachKeyboard() {
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] _, _, code, pressed in
            MainActor.assumeIsolated { self?.key(code, pressed: pressed) }
        }
    }

    private func key(_ code: GCKeyCode, pressed: Bool) {
        keyboardLive = true
        guard let model, model.phase == .connected, let keysym = Self.keysym(for: code) else { return }
        if pressed { held.insert(keysym) } else { held.remove(keysym) }
        if pressed, model.wantsPointerCapture,
           held.isSuperset(of: [Keysym.control, Keysym.option]) {
            model.wantsPointerCapture = false
        }
        model.key(keysym, down: pressed)
    }

    // MARK: Mouse

    private func attachMouse() {
        let mouse = GCMouse.current
        mouseConnected = mouse != nil
        onMouseConnectionChange?(mouseConnected)
        guard let input = mouse?.mouseInput else { return }
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            MainActor.assumeIsolated { self?.moved(dx: CGFloat(dx), dy: CGFloat(dy)) }
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated { self?.button(.left, pressed) }
        }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated { self?.button(.right, pressed) }
        }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated { self?.button(.middle, pressed) }
        }
        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.scrolled(x: CGFloat(x), y: CGFloat(y)) }
        }
        for (index, extra) in (input.auxiliaryButtons ?? []).enumerated() {
            extra.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated { if pressed { self?.auxiliary(index) } }
            }
        }
    }

    private var captured: Bool {
        guard let model else { return false }
        return model.pointerLocked && model.phase == .connected
    }

    private func moved(dx: CGFloat, dy: CGFloat) {
        guard captured, let model else { return }
        let gain = max(1, model.remoteSize.width / 1600)
        model.nudge(dx: dx * gain, dy: -dy * gain)
    }

    private func button(_ button: RFBSession.MouseButton, _ pressed: Bool) {
        guard captured, let model else { return }
        model.button(button, down: pressed)
    }

    private func scrolled(x: CGFloat, y: CGFloat) {
        guard captured, let model else { return }
        scrollRemainder.width += x
        scrollRemainder.height += y
        let ticksX = Int(scrollRemainder.width), ticksY = Int(scrollRemainder.height)
        scrollRemainder.width -= CGFloat(ticksX)
        scrollRemainder.height -= CGFloat(ticksY)
        if ticksX != 0 || ticksY != 0 { model.scroll(dx: ticksX, dy: -ticksY) }
    }

    /// Thumb buttons: back and forward in the Mac's frontmost app.
    private func auxiliary(_ index: Int) {
        guard let model, model.phase == .connected else { return }
        switch index {
        case 0: model.tap(UInt32(Character("[").asciiValue!), modifiers: [Keysym.command])
        case 1: model.tap(UInt32(Character("]").asciiValue!), modifiers: [Keysym.command])
        default: model.tap(Keysym.up, modifiers: [Keysym.control])
        }
    }

    // MARK: Key map (US layout, as the Mac interprets keysyms)

    static func keysym(for code: GCKeyCode) -> UInt32? {
        if let ascii = printable[code] { return UInt32(ascii.asciiValue!) }
        return special[code]
    }

    private static let printable: [GCKeyCode: Character] = {
        var map: [GCKeyCode: Character] = [
            .keyA: "a", .keyB: "b", .keyC: "c", .keyD: "d", .keyE: "e", .keyF: "f", .keyG: "g", .keyH: "h",
            .keyI: "i", .keyJ: "j", .keyK: "k", .keyL: "l", .keyM: "m", .keyN: "n", .keyO: "o", .keyP: "p",
            .keyQ: "q", .keyR: "r", .keyS: "s", .keyT: "t", .keyU: "u", .keyV: "v", .keyW: "w", .keyX: "x",
            .keyY: "y", .keyZ: "z",
            .one: "1", .two: "2", .three: "3", .four: "4", .five: "5", .six: "6", .seven: "7", .eight: "8",
            .nine: "9", .zero: "0",
            .spacebar: " ", .hyphen: "-", .equalSign: "=", .openBracket: "[", .closeBracket: "]",
            .backslash: "\\", .semicolon: ";", .quote: "'", .graveAccentAndTilde: "`", .comma: ",",
            .period: ".", .slash: "/",
        ]
        map[.keypadPlus] = "+"
        map[.keypadHyphen] = "-"
        map[.keypadAsterisk] = "*"
        map[.keypadSlash] = "/"
        map[.keypadPeriod] = "."
        map[.keypadEqualSign] = "="
        let keypadDigits: [GCKeyCode] = [.keypad0, .keypad1, .keypad2, .keypad3, .keypad4, .keypad5, .keypad6, .keypad7, .keypad8, .keypad9]
        for (digit, code) in keypadDigits.enumerated() { map[code] = Character(String(digit)) }
        return map
    }()

    private static let special: [GCKeyCode: UInt32] = {
        var map: [GCKeyCode: UInt32] = [
            .returnOrEnter: Keysym.returnKey, .keypadEnter: 0xFF8D, .escape: Keysym.escape,
            .deleteOrBackspace: Keysym.backspace, .deleteForward: Keysym.delete, .tab: Keysym.tab,
            .capsLock: 0xFFE5, .insert: 0xFF63, .home: Keysym.home, .end: Keysym.end,
            .pageUp: Keysym.pageUp, .pageDown: Keysym.pageDown,
            .leftArrow: Keysym.left, .rightArrow: Keysym.right, .upArrow: Keysym.up, .downArrow: Keysym.down,
            .leftShift: Keysym.shift, .rightShift: 0xFFE2, .leftControl: Keysym.control, .rightControl: 0xFFE4,
            .leftAlt: Keysym.option, .rightAlt: 0xFFEA, .leftGUI: Keysym.command, .rightGUI: 0xFFE8,
        ]
        let functionKeys: [GCKeyCode] = [.F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12]
        for (index, code) in functionKeys.enumerated() { map[code] = Keysym.function(index + 1) }
        return map
    }()
}
