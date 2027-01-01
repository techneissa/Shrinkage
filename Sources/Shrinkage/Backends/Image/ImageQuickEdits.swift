import Foundation

extension ImageBackend {
    static var quickEdits: [QuickEdit<ImageSettings>] {
        [
            .choice("Target Size", \.targetSize, ImageSettings.targetPresets, label: TargetSize.label),
            .quality("Quality", \.quality, [1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3]),
            .choice("Longest Side", \.maxDimension, ImageSettings.dimensionPresets, label: ImageSettings.dimensionLabel),
            .choice("Format", \.format, ImageFormat.available, label: \.label),
            .toggle("Keep Metadata", \.keepMetadata),
        ]
    }
}
