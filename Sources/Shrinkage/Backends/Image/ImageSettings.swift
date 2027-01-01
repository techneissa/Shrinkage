import Foundation

struct ImageSettings: Codable, Equatable, Hashable, Sendable {
    /// Lossy quality, 0…1. For PNG, 1 is lossless and lower values use fewer colors.
    var quality: Double = 0.8
    /// Longest side in pixels after resizing; `0` keeps the original size.
    var maxDimension: Int = 0
    var format: ImageFormat = .original
    /// Copies EXIF, GPS and IPTC blocks into the result.
    var keepMetadata: Bool = true
    /// Largest result in bytes, or `TargetSize.off`. When set, it decides
    /// the quality and, if that is not enough, the size.
    var targetSize: Int64 = TargetSize.off

    static let qualityRange: ClosedRange<Double> = 0.3...1.0
    static let dimensionPresets: [Int] = [0, 1024, 2048, 4096]
    static let targetPresets: [Int64] = [0, 100_000, 250_000, 500_000, 1_000_000, 2_000_000, 5_000_000]

    /// PNG at or above this quality is lossless.
    static let losslessQuality = 0.995

    static func dimensionLabel(_ pixels: Int) -> String {
        pixels == 0 ? "Original" : "\(pixels) px"
    }

    /// Colors in a lossy PNG palette: 32 at 30% quality, doubling about
    /// every 22% up to 256 at 95%.
    static func paletteSize(for quality: Double) -> Int {
        let bits = 5 + (quality - 0.3) / 0.65 * 3
        return min(256, max(2, Int(pow(2, bits).rounded())))
    }
}

extension ImageSettings {
    private enum CodingKeys: String, CodingKey {
        case quality, maxDimension, format, keepMetadata, targetSize
    }

    /// Settings saved by an older build keep every field they have.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ImageSettings()
        quality = container.value(.quality, default: defaults.quality)
        maxDimension = container.value(.maxDimension, default: defaults.maxDimension)
        format = container.value(.format, default: defaults.format)
        keepMetadata = container.value(.keepMetadata, default: defaults.keepMetadata)
        targetSize = container.value(.targetSize, default: defaults.targetSize)
    }
}
