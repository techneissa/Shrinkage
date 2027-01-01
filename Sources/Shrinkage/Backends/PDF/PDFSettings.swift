import Foundation

struct PDFSettings: Codable, Equatable, Sendable {
    var targetSize: Int64 = TargetSize.off
    var dpi: Int = 150
    var colorMode: ColorMode = .color
    /// Carries the title, author, producer and dates over.
    var keepMetadata: Bool = true

    static let dpiRange: ClosedRange<Int> = 72...300
    static let dpiPresets: [Int] = [72, 100, 120, 150, 200, 300]
    static let targetPresets: [Int64] = [0, 500_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 25_000_000]

    /// Resolutions to try in turn. With a target size the chosen one is the
    /// ceiling and the presets below it follow, down to 72 DPI.
    var attemptDPIs: [Int] {
        guard targetSize != TargetSize.off else { return [dpi] }
        return [dpi] + Self.dpiPresets.filter { $0 < dpi }.sorted(by: >)
    }
}

extension PDFSettings {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PDFSettings()
        targetSize = container.value(.targetSize, default: defaults.targetSize)
        dpi = container.value(.dpi, default: defaults.dpi)
        colorMode = container.value(.colorMode, default: defaults.colorMode)
        keepMetadata = container.value(.keepMetadata, default: defaults.keepMetadata)
    }
}
