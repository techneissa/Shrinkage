import Foundation

extension DocumentBackend {
    /// "Images 70% · 2048 px". A target size replaces the quality, which
    /// it lowers as needed.
    func settingsLine(for file: URL, info: String, settings: DocumentSettings) -> [String] {
        var parts = [TargetSize.token(settings.targetSize) ?? "Images \(ImageBackend.percent(settings.quality))"]
        if settings.maxDimension > 0 {
            parts.append(ImageSettings.dimensionLabel(settings.maxDimension))
        }
        return parts
    }
}
