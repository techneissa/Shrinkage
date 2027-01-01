import Foundation

extension PDFBackend {
    /// "150 DPI · Grayscale". With a target size the resolution is the
    /// highest one tried.
    func settingsLine(for file: URL, info: String, settings: PDFSettings) -> [String] {
        var parts: [String] = []
        // PostScript and EPS come out as PDF.
        if Ghostscript.isPostScript(file), let change = FormatChange.token(from: file, to: "pdf") {
            parts.append(change)
        }
        if let target = TargetSize.token(settings.targetSize) {
            parts.append(target)
        }
        parts.append("\(settings.dpi) DPI")
        if settings.colorMode == .grayscale {
            parts.append(ColorMode.grayscale.label)
        }
        if !settings.keepMetadata {
            parts.append("No metadata")
        }
        return parts
    }
}
