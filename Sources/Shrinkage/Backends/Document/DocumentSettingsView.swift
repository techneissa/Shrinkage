import SwiftUI

struct DocumentSettingsView: View {
    @Binding var settings: DocumentSettings

    var body: some View {
        TargetSizeField(
            bytes: $settings.targetSize,
            presets: DocumentSettings.targetPresets,
            method: "Lowers Image quality, then Longest side, until it fits."
        )

        SettingField(
            title: "Image quality",
            symbol: "photo",
            inline: true,
            info: "Quality of photos inside the document. Lower is smaller."
        ) {
            HStack(spacing: 8) {
                Slider(value: $settings.quality, in: DocumentSettings.qualityRange, step: 0.05)
                    .accessibilityLabel("Image quality")
                    .accessibilityValue(qualityLabel)
                Text(qualityLabel)
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            .frame(width: SettingLayout.controlWidth)
            .disabled(targetIsOn)
        }
        .help(targetIsOn ? "Target size sets this." : "Lower is smaller.")

        SettingField(
            title: "Longest side",
            symbol: "arrow.left.and.right.square",
            info: "Largest size for images inside the document. Never scales up."
        ) {
            SegmentedChoice(
                selection: $settings.maxDimension,
                options: DocumentSettings.dimensionPresets,
                label: ImageSettings.dimensionLabel,
                accessibilityLabel: "Longest side"
            )
        }
        .help(targetIsOn ? "The largest to keep. Target size lowers it as needed." : "Applies to every embedded image.")
    }

    private var targetIsOn: Bool {
        settings.targetSize != TargetSize.off
    }

    private var qualityLabel: String {
        "\(Int((settings.quality * 100).rounded()))%"
    }
}
