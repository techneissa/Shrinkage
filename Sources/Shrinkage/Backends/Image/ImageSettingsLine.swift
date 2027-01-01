import Foundation
import UniformTypeIdentifiers

extension ImageBackend {
    /// "JPEG · 80% · 2048 px". The format is the one written, so "Same"
    /// reads as the file's own format; the size only when it shrinks it. Quality shows only where it matters:
    /// a target size sets it, TIFF, GIF and BMP ignore it, and PNG at full
    /// quality is lossless.
    func settingsLine(for file: URL, info: String, settings: ImageSettings) -> [String] {
        let type = Self.outputType(for: file, settings: settings)
        var parts = [type.preferredFilenameExtension?.uppercased() ?? settings.format.label]
        // With Format left at Same, a format the Mac cannot write, such as
        // WebP or camera RAW, becomes JPEG; the row says so. A format picked
        // on purpose needs no warning.
        if settings.format == .original, let ext = type.preferredFilenameExtension,
           let change = FormatChange.token(from: file, to: ext) {
            parts[0] = change
        }
        if let target = TargetSize.token(settings.targetSize) {
            parts.append(target)
        } else if type.conforms(to: .png) {
            parts.append(settings.quality >= ImageSettings.losslessQuality ? "Lossless" : Self.percent(settings.quality))
        } else if [UTType.jpeg, .heic, ImageFormat.avifType].contains(where: type.conforms(to:)) {
            parts.append(Self.percent(settings.quality))
        }
        // The Info text is the pixel size, "4032 × 3024"; a smaller image is
        // not scaled up, so the limit only shows when it bites.
        let longest = info.split(separator: "×").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.max() ?? .max
        if settings.maxDimension > 0, longest > settings.maxDimension {
            parts.append(ImageSettings.dimensionLabel(settings.maxDimension))
        }
        if !settings.keepMetadata {
            parts.append("No metadata")
        }
        return parts
    }

    static func percent(_ quality: Double) -> String {
        "\(Int((quality * 100).rounded()))%"
    }
}
