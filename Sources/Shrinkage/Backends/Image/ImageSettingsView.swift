import SwiftUI

struct ImageSettingsView: View {
    @Binding var settings: ImageSettings

    var body: some View {
        TargetSizeField(
            bytes: $settings.targetSize,
            presets: ImageSettings.targetPresets,
            method: "Lowers Quality, then Longest side, until it fits."
        )

        SettingField(
            title: "Quality",
            symbol: "dial.medium",
            inline: true,
            info: "Lower is smaller. PNG is lossless at 100%."
        ) {
            HStack(spacing: 8) {
                Slider(value: $settings.quality, in: ImageSettings.qualityRange, step: 0.05)
                    .accessibilityLabel("Quality")
                    .accessibilityValue(qualityLabel)
                Text(qualityLabel)
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            .frame(width: SettingLayout.controlWidth)
            .disabled(hasTarget)
        }
        .help(qualityHelp)

        SettingField(
            title: "Longest side",
            symbol: "arrow.left.and.right.square",
            info: "Largest width or height in pixels. Never scales up."
        ) {
            SegmentedChoice(
                selection: $settings.maxDimension,
                options: ImageSettings.dimensionPresets,
                label: ImageSettings.dimensionLabel,
                accessibilityLabel: "Longest side"
            )
        }

        SettingField(
            title: "Format",
            symbol: "doc.badge.gearshape",
            info: "Same keeps each file's format. HEIC and AVIF are smallest, JPEG opens everywhere."
        ) {
            SegmentedChoice(
                selection: $settings.format,
                options: ImageFormat.available,
                label: \.label,
                accessibilityLabel: "Format"
            )
        }
        .help(formatHelp)

        KeepMetadataField(isOn: $settings.keepMetadata, help: "Camera, date, location and captions (EXIF, GPS and IPTC).")
    }

    private var hasTarget: Bool {
        settings.targetSize != TargetSize.off
    }

    private var qualityHelp: String {
        if hasTarget { return "Set by Target size." }
        switch settings.format {
        case .png: return "100% is lossless. Lower uses fewer colors."
        case .original: return "Lower is smaller. PNG is lossless at 100%."
        default: return "Lower is smaller."
        }
    }

    private var formatHelp: String {
        switch settings.format {
        case .original: "Keeps each file's own format. WebP and RAW become JPEG, or PNG if transparent."
        case .jpeg: "Opens everywhere. Good for photos."
        case .heic: "About half the size of JPEG. Opens on Apple devices and recent Windows."
        case .avif: "Smallest of all. Newer apps and browsers only."
        case .png: "Best for screenshots and graphics. Lossless at 100% Quality."
        }
    }

    private var qualityLabel: String {
        "\(Int((settings.quality * 100).rounded()))%"
    }
}
