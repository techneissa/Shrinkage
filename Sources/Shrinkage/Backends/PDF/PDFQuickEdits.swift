import Foundation

extension PDFBackend {
    static var quickEdits: [QuickEdit<PDFSettings>] {
        [
            .choice("Target Size", \.targetSize, PDFSettings.targetPresets, label: TargetSize.label),
            .choice("Resolution", \.dpi, PDFSettings.dpiPresets.reversed()) { "\($0) DPI" },
            .choice("Color", \.colorMode, ColorMode.allCases, label: \.label),
            .toggle("Keep Metadata", \.keepMetadata),
        ]
    }
}
