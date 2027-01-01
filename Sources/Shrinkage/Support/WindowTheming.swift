import AppKit
import SwiftUI

/// Sets up the hosting window for the theme: clear and non-opaque for
/// Frosted, so its background can blur the desktop, and with content under a
/// transparent title bar for Liquid Glass and Frosted, so the background is one
/// surface. Standard puts back only what it changed. Place it anywhere in
/// the window's view tree; it draws nothing.
struct WindowTheming: NSViewRepresentable {
    let theme: AppTheme

    func makeNSView(context: Context) -> HookView {
        HookView(theme: theme)
    }

    func updateNSView(_ nsView: HookView, context: Context) {
        nsView.theme = theme
    }

    final class HookView: NSView {
        var theme: AppTheme {
            didSet { if theme != oldValue { apply() } }
        }
        /// Whether this hook added the full-size content style, so it only
        /// removes what it added.
        private var addedFullSizeContent = false

        init(theme: AppTheme) {
            self.theme = theme
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window else { return }
            WindowTheming.apply(theme, to: window, addedFullSizeContent: &addedFullSizeContent)
        }
    }

    static func apply(_ theme: AppTheme, to window: NSWindow, addedFullSizeContent: inout Bool) {
        window.isOpaque = !theme.isTranslucent
        window.backgroundColor = theme.isTranslucent ? .clear : .windowBackgroundColor
        window.titlebarAppearsTransparent = theme.extendsUnderTitleBar
        if theme.extendsUnderTitleBar {
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
                addedFullSizeContent = true
            }
        } else if addedFullSizeContent {
            window.styleMask.remove(.fullSizeContentView)
            addedFullSizeContent = false
        }
        window.invalidateShadow()
    }
}
