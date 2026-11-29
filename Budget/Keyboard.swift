import UIKit

/// Puts a "Done" bar above every keyboard, so it can always be closed,
/// also number pads (which have no return key) and whichever field has focus.
@MainActor
enum Keyboard {
    private static var observers: [NSObjectProtocol] = []

    /// Closes the keyboard, whichever text field is active.
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @MainActor
    static func installDoneBar() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UITextField.textDidBeginEditingNotification,
                                            object: nil, queue: .main) { notification in
            let field = notification.object as? UITextField
            MainActor.assumeIsolated {
                // The search bar has its own Search key.
                guard let field, !(field is UISearchTextField), field.inputAccessoryView == nil else { return }
                field.inputAccessoryView = makeBar()
                field.reloadInputViews()
            }
        })
        observers.append(center.addObserver(forName: UITextView.textDidBeginEditingNotification,
                                            object: nil, queue: .main) { notification in
            let view = notification.object as? UITextView
            MainActor.assumeIsolated {
                guard let view, view.isEditable, view.inputAccessoryView == nil else { return }
                view.inputAccessoryView = makeBar()
                view.reloadInputViews()
            }
        })
    }

    @MainActor
    private static func makeBar() -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in
            MainActor.assumeIsolated {
                Keyboard.dismiss()
            }
        })
        bar.items = [UIBarButtonItem(systemItem: .flexibleSpace), done]
        bar.sizeToFit()
        return bar
    }
}
