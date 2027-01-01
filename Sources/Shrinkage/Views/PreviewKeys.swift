import AppKit

/// Finder's Quick Look keys for the file list. Space opens Quick Look on the
/// selection and closes it again, and Escape closes it. Keys typed into a
/// text field, held keys and Space with modifiers pass through untouched.
@MainActor
enum PreviewKeys {
    static let space: UInt16 = 49
    static let escape: UInt16 = 53

    /// Returns true when the key was used and should go no further.
    static func handle(_ event: NSEvent, model: ShrinkageModel) -> Bool {
        let editor = event.window?.firstResponder as? NSTextView
        return handle(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            isRepeat: event.isARepeat,
            isEditingText: editor?.isEditable == true,
            model: model
        )
    }

    static func handle(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool,
        isEditingText: Bool,
        model: ShrinkageModel
    ) -> Bool {
        let isSpace = keyCode == space && modifiers.intersection([.command, .option, .control, .shift]).isEmpty
        let isEscape = keyCode == escape
        guard isSpace || isEscape, !isRepeat, !isEditingText else { return false }
        if model.quickLookItem != nil {
            model.quickLookItem = nil
            return true
        }
        guard isSpace, !model.selection.isEmpty else { return false }
        model.quickLook(model.selection)
        return true
    }
}
