import AppKit
import SwiftUI

/// Opens the window with no text field focused. AppKit gives the first key
/// focus to the first text field, the output folder name, with its text
/// selected, so a Space meant for the file list would replace that name.
/// This view takes that first focus instead; it draws nothing and ignores
/// keys, so they travel on as if nothing were focused. Clicking a field
/// still focuses it as usual. Place it anywhere in the window's view tree.
struct NoInitialTextFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> HookView {
        HookView()
    }

    func updateNSView(_ nsView: HookView, context: Context) {}

    final class HookView: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.initialFirstResponder == nil else { return }
            // Set before the window is first shown, which is when AppKit
            // would otherwise pick the first text field.
            window.initialFirstResponder = self
            if window.isVisible, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                window.makeFirstResponder(self)
            }
        }
    }
}
