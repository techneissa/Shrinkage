import Foundation
import UniformTypeIdentifiers

struct DocumentSettings: Codable, Equatable, Sendable {
    var targetSize: Int64 = TargetSize.off
    /// JPEG quality for embedded photos, 0…1.
    var quality: Double = 0.7
    /// Longest side in pixels for embedded images; `0` keeps them as they are.
    var maxDimension: Int = 2048

    static let qualityRange: ClosedRange<Double> = 0.3...1.0
    static let dimensionPresets: [Int] = [0, 1024, 1600, 2048, 4096]
    static let targetPresets: [Int64] = [0, 500_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 25_000_000]

    /// Steps a target size search takes: quality first, since it costs
    /// less to look at, then the longest side.
    static let targetQualities: [Double] = [0.7, 0.55, 0.4, 0.3]
    static let targetDimensions: [Int] = [2048, 1600, 1024, 800]

    /// Settings to try in turn. With a target size these settings are the
    /// ceiling and each later step is smaller than the one before.
    var attempts: [DocumentSettings] {
        guard targetSize != TargetSize.off else { return [self] }
        var result = [self]
        var step = self
        // Slider steps leave values such as 0.7000000000000001.
        for quality in Self.targetQualities where quality < self.quality - 0.001 {
            step.quality = quality
            result.append(step)
        }
        for pixels in Self.targetDimensions where maxDimension == 0 || pixels < maxDimension {
            step.maxDimension = pixels
            result.append(step)
        }
        return result
    }

    /// Embedded images keep their file name and type; only quality and size
    /// change. PNG stays lossless, since screenshots and diagrams in a
    /// document should not lose colors.
    func imageSettings(for type: UTType) -> ImageSettings {
        var settings = ImageSettings()
        settings.quality = type.conforms(to: .png) ? 1.0 : quality
        settings.maxDimension = maxDimension
        settings.format = .original
        return settings
    }
}

extension DocumentSettings {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DocumentSettings()
        targetSize = container.value(.targetSize, default: defaults.targetSize)
        quality = container.value(.quality, default: defaults.quality)
        maxDimension = container.value(.maxDimension, default: defaults.maxDimension)
    }
}
