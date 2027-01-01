import Foundation

extension DocumentBackend {
    static var quickEdits: [QuickEdit<DocumentSettings>] {
        [
            .choice("Target Size", \.targetSize, DocumentSettings.targetPresets, label: TargetSize.label),
            .quality("Image Quality", \.quality, [1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3]),
            .choice("Longest Side", \.maxDimension, DocumentSettings.dimensionPresets, label: ImageSettings.dimensionLabel),
        ]
    }
}
