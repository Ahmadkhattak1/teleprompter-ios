import SwiftUI
import UIKit

/// Listens for a Bluetooth keyboard or page-turner (they send key presses such as arrows,
/// Page Up/Down, Space or Return) and reports the key name, e.g. "right", "pageDown", "space", "r".
struct KeyCatcher: UIViewRepresentable {
    let enabled: Bool
    let onKey: (String) -> Void

    func makeUIView(context: Context) -> KeyCatcherView {
        let v = KeyCatcherView()
        v.onKey = onKey
        return v
    }

    func updateUIView(_ v: KeyCatcherView, context: Context) {
        v.onKey = onKey
        v.enabled = enabled
        if enabled && v.window != nil && !v.isFirstResponder {
            DispatchQueue.main.async { v.becomeFirstResponder() }
        }
    }
}

final class KeyCatcherView: UIView {
    var onKey: ((String) -> Void)?
    var enabled = true

    override var canBecomeFirstResponder: Bool { enabled }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && enabled { becomeFirstResponder() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key, let name = Self.name(for: key) else { continue }
            onKey?(name)
            handled = true
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    static func name(for key: UIKey) -> String? {
        switch key.keyCode {
        case .keyboardSpacebar: return "space"
        case .keyboardReturnOrEnter, .keypadEnter: return "return"
        case .keyboardRightArrow: return "right"
        case .keyboardLeftArrow: return "left"
        case .keyboardUpArrow: return "up"
        case .keyboardDownArrow: return "down"
        case .keyboardPageUp: return "pageUp"
        case .keyboardPageDown: return "pageDown"
        default:
            let c = key.charactersIgnoringModifiers.lowercased()
            return c.isEmpty ? nil : c
        }
    }
}
