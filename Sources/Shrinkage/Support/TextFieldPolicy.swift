import AppKit

/// Keeps system popups from flashing under text fields, and lets a click on
/// empty space end editing.
///
/// On macOS 14 and later the first focus of a text field after launch can
/// flash an empty box under it. The usual source is Password and one-time
/// code AutoFill (`SPRoundedWindow`, shown by `NSAutoFillHeuristicController`
/// about 200 ms after focus), which no `NSTextView` property reaches; only
/// the `NSAutoFillHeuristicsEnabled` default turns it off. Text completion,
/// inline prediction and Writing Tools can draw there too, and those are
/// switched off on the field editor the moment it takes focus.
@MainActor
enum TextFieldPolicy {
    private static var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private static var tokens: [any NSObjectProtocol] = []
    private static var clickMonitor: Any?

    /// Call from `applicationWillFinishLaunching`, before any window exists:
    /// the shared field editor reads these when it is first created. Set in
    /// the app's own domain, since registered defaults lose to the values
    /// chosen in System Settings.
    static func installLaunchDefaults() {
        let defaults = UserDefaults.standard
        for key in [
            "NSAutoFillHeuristicsEnabled",
            "NSAutomaticTextCompletionEnabled",
            "NSAutomaticInlinePredictionEnabled",
            "NSAutomaticSpellingCorrectionEnabled",
            "NSAutomaticQuoteSubstitutionEnabled",
            "NSAutomaticDashSubstitutionEnabled",
            "NSAutomaticTextReplacementEnabled",
            "NSAutomaticPeriodSubstitutionEnabled",
            "NSAutomaticCapitalizationEnabled",
        ] {
            defaults.set(false, forKey: key)
        }
    }

    /// Call from `applicationDidFinishLaunching`.
    static func installObserver() {
        let center = NotificationCenter.default
        // Each window's first responder is watched from the first time it
        // becomes key or main, so the policy lands on focus and not on the
        // first keystroke, which is when `textDidBeginEditing` posts.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                // Delivered on the main queue, so this is main-actor work in
                // practice; the marker only tells the compiler so.
                nonisolated(unsafe) let sender = notification.object
                MainActor.assumeIsolated {
                    if let window = sender as? NSWindow { watch(window) }
                }
            })
        }
        tokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            nonisolated(unsafe) let sender = notification.object
            MainActor.assumeIsolated {
                if let window = sender as? NSWindow { observations[ObjectIdentifier(window)] = nil }
            }
        })
        // For a window never seen becoming key.
        tokens.append(center.addObserver(forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main) { notification in
            nonisolated(unsafe) let sender = notification.object
            MainActor.assumeIsolated {
                if let editor = sender as? NSTextView, editor.isFieldEditor { apply(to: editor) }
            }
        })

        // AppKit keeps a text field focused until another control takes
        // focus. Clicking empty space should end editing too, as it does in
        // most Mac apps.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { endEditingIfClickedOutside(event) }
            return event
        }
    }

    private static func watch(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard observations[id] == nil else { return }
        observations[id] = window.observe(\.firstResponder, options: [.initial, .new]) { window, _ in
            MainActor.assumeIsolated {
                if let editor = window.firstResponder as? NSTextView { apply(to: editor) }
            }
        }
    }

    private static func apply(to editor: NSTextView) {
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.inlinePredictionType = .no
        if #available(macOS 15.0, *) {
            editor.writingToolsBehavior = .none
        }
    }

    private static func endEditingIfClickedOutside(_ event: NSEvent) {
        guard let window = event.window,
              let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor,
              let content = window.contentView else { return }
        // `hitTest` takes a point in the receiver's superview coordinates.
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(point)
        while let current = view {
            // The editor itself is an `NSText`.
            if current is NSText || current is NSTextField { return }
            view = current.superview
        }
        window.makeFirstResponder(nil)
    }
}
