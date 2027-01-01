import Foundation

/// One setting in the list's context menu: a submenu of choices, or a
/// single switch. Picking a choice gives the chosen rows their own settings.
struct QuickEdit<Settings>: Identifiable, Sendable {
    struct Option: Identifiable, Sendable {
        let label: String
        let apply: @Sendable (inout Settings) -> Void
        let isOn: @Sendable (Settings) -> Bool

        var id: String { label }
    }

    let title: String
    let options: [Option]
    /// Shown as a single checkable item rather than a submenu.
    let isSwitch: Bool

    var id: String { title }

    /// A submenu with one item per value.
    static func choice<Value: Equatable & Sendable>(
        _ title: String,
        _ keyPath: WritableKeyPath<Settings, Value> & Sendable,
        _ values: [Value],
        label: (Value) -> String
    ) -> QuickEdit {
        QuickEdit(title: title, options: values.map { value in
            Option(label: label(value), apply: { $0[keyPath: keyPath] = value }, isOn: { $0[keyPath: keyPath] == value })
        }, isSwitch: false)
    }

    /// A quality submenu. Slider steps leave values such as
    /// 0.7000000000000001, so a close value counts as picked.
    static func quality(_ title: String, _ keyPath: WritableKeyPath<Settings, Double> & Sendable, _ values: [Double]) -> QuickEdit {
        QuickEdit(title: title, options: values.map { value in
            Option(
                label: "\(Int((value * 100).rounded()))%",
                apply: { $0[keyPath: keyPath] = value },
                isOn: { abs($0[keyPath: keyPath] - value) < 0.001 }
            )
        }, isSwitch: false)
    }

    /// A single item that turns the setting on or off.
    static func toggle(_ title: String, _ keyPath: WritableKeyPath<Settings, Bool> & Sendable) -> QuickEdit {
        QuickEdit(title: title, options: [
            Option(label: title, apply: { $0[keyPath: keyPath].toggle() }, isOn: { $0[keyPath: keyPath] }),
        ], isSwitch: true)
    }

    /// The same edit applied to a value that holds these settings.
    func reaching<Root>(through path: WritableKeyPath<Root, Settings> & Sendable) -> QuickEdit<Root> {
        QuickEdit<Root>(title: title, options: options.map { option in
            QuickEdit<Root>.Option(
                label: option.label,
                apply: { option.apply(&$0[keyPath: path]) },
                isOn: { option.isOn($0[keyPath: path]) }
            )
        }, isSwitch: isSwitch)
    }
}
