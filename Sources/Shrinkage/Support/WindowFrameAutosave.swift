import AppKit
import SwiftUI

/// Remembers the hosting window's size and position between launches.
///
/// SwiftUI's `Window` scene applies its default size and centers the window
/// after the hosting view attaches, which would overwrite an earlier restore
/// or make the window visibly jump after appearing. Restoring synchronously
/// before the window is shown, keeping it transparent during the first layout
/// pass when a saved frame exists, and re-applying before revealing it lets
/// the window open directly at its last placement without jumping.
struct WindowFrameAutosave: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> HookView {
        HookView(name: name)
    }

    func updateNSView(_ nsView: HookView, context: Context) {}

    final class HookView: NSView {
        private let name: String

        init(name: String) {
            self.name = name
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.frameAutosaveName != name else { return }

            // Let AppKit's frame autosave own placement instead of fighting
            // SwiftUI/AppKit scene restoration.
            window.isRestorable = false

            let savedKey = "NSWindow Frame \(name)"
            let hasSavedFrame = UserDefaults.standard.string(forKey: savedKey) != nil
            let shouldMaskReveal = hasSavedFrame && !window.isVisible

            if hasSavedFrame {
                window.setFrameUsingName(name)
            }
            if shouldMaskReveal {
                window.alphaValue = 0
            }

            let name = name
            DispatchQueue.main.async {
                if hasSavedFrame {
                    window.setFrameUsingName(name)
                }
                window.setFrameAutosaveName(name)
                if shouldMaskReveal {
                    window.alphaValue = 1
                }
            }
        }
    }
}
