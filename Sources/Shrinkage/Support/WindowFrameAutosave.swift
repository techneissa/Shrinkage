import AppKit
import SwiftUI

/// Remembers the hosting window's size and position between launches.
///
/// SwiftUI's `Window` scene does not reliably restore its frame on its own,
/// so this hands the job to AppKit's frame autosave, which writes the frame
/// to `UserDefaults` on every move and resize and reads it back on launch.
/// Place it anywhere in the window's view tree; it draws nothing.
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
            // SwiftUI applies its default size after the view lands in the
            // window, so the saved frame is restored one turn later or it is
            // overwritten before it is ever seen.
            let name = name
            DispatchQueue.main.async {
                window.setFrameAutosaveName(name)
                window.setFrameUsingName(name)
            }
        }
    }
}
