import SwiftUI

/// "Fit under" sizes a result should not exceed, in bytes. `0` is off and
/// the kind's own quality settings decide the size.
enum TargetSize {
    static let off: Int64 = 0

    static func label(_ bytes: Int64) -> String {
        bytes == off ? "Off" : ByteFormat.string(bytes)
    }

    /// "≤ 500 KB" for a row's settings line, or nil when off.
    static func token(_ bytes: Int64) -> String? {
        bytes == off ? nil : "≤ \(ByteFormat.string(bytes))"
    }
}

/// The "Target size" row every kind's settings share. When a size is picked,
/// the backend searches its own quality settings for the largest result
/// that fits under it. `method` says how this kind gets there, for the info
/// popover. `isDisabled` greys out only the picker, so the (i) still opens.
struct TargetSizeField: View {
    @Binding var bytes: Int64
    let presets: [Int64]
    let method: String
    var isDisabled = false

    var body: some View {
        SettingField(
            title: "Target size",
            symbol: "scalemass",
            inline: true,
            info: "Keeps each result under this size. \(method)"
        ) {
            Picker("Target size", selection: $bytes) {
                ForEach(presets, id: \.self) { Text(TargetSize.label($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(isDisabled)
        }
        .help("Each result is made to fit under this size.")
    }
}
