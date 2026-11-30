import SwiftUI
import UIKit

/// The on-screen keyboard, through `UIKeyInput`: each keystroke and backspace arrives as it happens, with no
/// hidden text field to keep in sync. The key strip rides above the keyboard as its input accessory.
struct KeyInputField<Accessory: View>: UIViewRepresentable {
    @Binding var isActive: Bool
    let insert: (String) -> Void
    let deleteBackward: () -> Void
    @ViewBuilder let accessory: () -> Accessory

    func makeUIView(context: Context) -> KeyInputView {
        let view = KeyInputView()
        let host = UIHostingController(rootView: AnyView(accessory()))
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: 400, height: 52)
        host.view.autoresizingMask = .flexibleWidth
        view.accessoryHost = host
        view.onResign = { Task { @MainActor in isActive = false } }
        return view
    }

    func updateUIView(_ view: KeyInputView, context: Context) {
        view.insert = insert
        view.delete = deleteBackward
        view.accessoryHost?.rootView = AnyView(accessory())
        if isActive, !view.isFirstResponder {
            DispatchQueue.main.async { view.becomeFirstResponder() }
        } else if !isActive, view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
    }

    final class KeyInputView: UIView, UIKeyInput {
        var insert: (String) -> Void = { _ in }
        var delete: () -> Void = {}
        var onResign: () -> Void = {}
        var accessoryHost: UIHostingController<AnyView>?

        override var canBecomeFirstResponder: Bool { true }
        override var inputAccessoryView: UIView? { accessoryHost?.view }
        var hasText: Bool { true }
        var keyboardType: UIKeyboardType = .asciiCapable
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var autocorrectionType: UITextAutocorrectionType = .no
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
        var returnKeyType: UIReturnKeyType = .default

        func insertText(_ text: String) { insert(text) }
        func deleteBackward() { delete() }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { onResign() }
            return resigned
        }
    }
}
