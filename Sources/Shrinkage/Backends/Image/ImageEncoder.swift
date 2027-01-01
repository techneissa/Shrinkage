import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Encodes one source image into memory, searching quality and size when a
/// target size is set. Single-frame PNG goes through `PNGEncoder`; all else
/// through ImageIO.
///
/// Decoded pixels are kept between the attempts of a search, which encode
/// the same image many times at different qualities.
final class ImageEncoder {
    private let source: CGImageSource
    private let sourceProperties: [CFString: Any]
    private let type: UTType
    private let settings: ImageSettings
    private let frames: Int
    private let longest: Int
    /// An HDR photo, such as an iPhone's PQ HEIC, written to a format that
    /// cannot carry HDR is tone mapped to SDR by the system, as an SDR
    /// screen shows it. Left as is, its PQ profile travels into the result
    /// without the headroom the photo was tuned for, and viewers show it
    /// far brighter than the original.
    private let decodesToSDR: Bool
    /// The ISO gain map of an SDR photo with HDR highlights, such as an
    /// iPhone's. Written beside the re-encoded SDR image so the highlights
    /// survive; without it the result is the plain SDR rendering.
    private let gainMap: CFDictionary?
    private let isCancelled: @Sendable () -> Bool

    private var cachedFrame: (limit: Int, image: CGImage)?
    private var cachedBitmap: PreparedBitmap?

    /// The search never shrinks an image below this longest side.
    static let minimumSide = 256
    /// Each size step keeps this share of the longest side.
    static let shrinkFactor = 0.8
    /// The qualities a search tries, lowest first, in the slider's steps.
    static let searchQualities: [Double] = (6...20).map { Double($0) / 20 }

    init(
        file: URL,
        type: UTType,
        settings: ImageSettings,
        isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) throws {
        guard
            let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImageBackendError.unreadable }
        self.source = source
        sourceProperties = properties
        self.type = type
        self.settings = settings
        self.isCancelled = isCancelled
        frames = ImageBackend.frameCount(of: source, writingAs: type)
        longest = max(width, height)
        // Creating the image reads only its header; pixels decode on use.
        let isHDR = CGImageSourceCreateImageAtIndex(source, 0, nil)?.colorSpace?.isHDR() ?? false
        decodesToSDR = isHDR && !Self.keepsHDR(type)
        // The map belongs to the stored orientation, and only the pixels are
        // turned upright, so a rotated photo cannot keep it.
        let upright = (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        gainMap = frames == 1 && upright && Self.keepsGainMap(type) ? Self.isoGainMap(of: source) : nil
    }

    /// The formats ImageIO writes an ISO gain map into.
    private static func keepsGainMap(_ type: UTType) -> Bool {
        type.conforms(to: .heic) || type.conforms(to: .jpeg)
    }

    private static func isoGainMap(of source: CGImageSource) -> CFDictionary? {
        guard #available(macOS 15.0, *) else { return nil }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap)
    }

    /// HEIC and AVIF hold HDR; ImageIO writes the rest as plain SDR files.
    private static func keepsHDR(_ type: UTType) -> Bool {
        type.conforms(to: .heic) || type.conforms(to: ImageFormat.avifType)
    }

    private var decodeOptions: [CFString: Any] {
        decodesToSDR ? [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR] : [:]
    }

    func encode(progress: ProgressHandler) throws -> Data {
        let data = settings.targetSize > 0
            ? try encode(fittingUnder: settings.targetSize, progress: progress)
            : try attempt(quality: settings.quality, limit: baseLimit, progress: progress)
        progress(1)
        return data
    }

    /// Longest side before any target size search.
    private var baseLimit: Int {
        settings.maxDimension > 0 ? min(settings.maxDimension, longest) : longest
    }

    private var usesPNGEncoder: Bool {
        type.conforms(to: .png) && frames == 1
    }

    /// Formats whose size follows the quality setting.
    private var tunesQuality: Bool {
        usesPNGEncoder || (frames == 1 && [.jpeg, .heic, ImageFormat.avifType].contains { type.conforms(to: $0) })
    }

    // MARK: Target size

    /// The highest quality that fits, found by binary search. When even the
    /// lowest does not fit, the image shrinks step by step and the search
    /// runs again. The smallest result stands in when nothing fits.
    ///
    /// PNG attempts use quick compression. The slow pass, which never makes
    /// a result larger, runs on the winner, and on the lowest quality before
    /// the image is shrunk for missing the target by a quick margin.
    private func encode(fittingUnder target: Int64, progress: ProgressHandler) throws -> Data {
        // A search takes an unknown number of steps, so each step covers
        // a quarter of what is left of the bar.
        var steps = 0
        func run(_ quality: Double, _ limit: Int, quick: Bool = true) throws -> Data {
            let start = 1 - pow(0.75, Double(steps))
            let end = 1 - pow(0.75, Double(steps + 1))
            steps += 1
            return try attempt(quality: quality, limit: limit, quick: quick) { progress(start + (end - start) * $0) }
        }
        func candidate(_ quality: Double, _ limit: Int) throws -> Candidate {
            Candidate(data: try run(quality, limit), quality: quality, limit: limit, settled: !usesPNGEncoder)
        }
        func settle(_ candidate: Candidate) throws -> Candidate {
            guard !candidate.settled else { return candidate }
            let final = try run(candidate.quality, candidate.limit, quick: false)
            let data = final.count <= candidate.data.count ? final : candidate.data
            return Candidate(data: data, quality: candidate.quality, limit: candidate.limit, settled: true)
        }
        func fits(_ candidate: Candidate) -> Bool { Int64(candidate.data.count) <= target }

        let qualities = Self.searchQualities
        var limit = baseLimit
        var smallest: Candidate?
        while true {
            var first = try candidate(tunesQuality ? qualities[0] : settings.quality, limit)
            if !fits(first) { first = try settle(first) }
            if fits(first) {
                guard tunesQuality else { return try settle(first).data }
                var best = first
                var fitting = 0
                var failing = qualities.count
                while failing - fitting > 1 {
                    let middle = (fitting + failing) / 2
                    let next = try candidate(qualities[middle], limit)
                    if fits(next) {
                        best = next
                        fitting = middle
                    } else {
                        failing = middle
                    }
                }
                return try settle(best).data
            }
            if first.data.count < smallest?.data.count ?? .max { smallest = first }
            guard limit > Self.minimumSide else { return try settle(smallest ?? first).data }
            limit = max(Int(Double(limit) * Self.shrinkFactor), Self.minimumSide)
        }
    }

    private struct Candidate {
        let data: Data
        let quality: Double
        let limit: Int
        /// Past its slow pass, or never needing one.
        let settled: Bool
    }

    // MARK: One attempt

    private func checkCancellation() throws {
        if isCancelled() { throw CancellationError() }
    }

    private func attempt(
        quality: Double, limit: Int, quick: Bool = false, progress: (Double) -> Void
    ) throws -> Data {
        try checkCancellation()
        // ImageIO keeps 16-bit depth, which lossless output must not lose.
        let lossless = quality >= ImageSettings.losslessQuality
        let deep = (sourceProperties[kCGImagePropertyDepth] as? Int ?? 8) > 8
        guard usesPNGEncoder, !(lossless && deep) else {
            return try encodeWithImageIO(quality: quality, limit: limit, progress: progress)
        }
        let data = try encodePNG(quality: quality, limit: limit, quick: quick)
        progress(1)
        return data
    }

    /// Lower quality is never larger: smooth gradients can compress better
    /// losslessly than dithered, so the lossless result wins when smaller.
    private func encodePNG(quality: Double, limit: Int, quick: Bool) throws -> Data {
        let prepared = try preparedBitmap(limit: limit)
        let size = ImageSettings.paletteSize(for: quality)
        if quality >= ImageSettings.losslessQuality || (prepared.exactColors?.palette.count ?? .max) <= size {
            return quick ? prepared.quickLossless : prepared.lossless
        }
        let preparedPalette = prepared.preparedPalette(colors: size)
        try checkCancellation()
        let reduced = PNGEncoder.encode(preparedPalette, extra: prepared.metadata, quick: quick)
        if quick {
            return reduced.count < prepared.quickLossless.count ? reduced : prepared.quickLossless
        }
        // The slow lossless pass is up to about 15% smaller than the quick
        // one, so a palette well below the quick size needs no comparison.
        if reduced.count < prepared.quickLossless.count * 4 / 5 {
            return reduced
        }
        try checkCancellation()
        return reduced.count < prepared.lossless.count ? reduced : prepared.lossless
    }

    private func encodeWithImageIO(quality: Double, limit: Int, progress: (Double) -> Void) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil) else {
            throw ImageBackendError.encodingFailed
        }
        // Loop count and similar settings live at the file level.
        let animationKeys = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary]
        if frames > 1, let fileProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] {
            let kept = fileProperties.filter { animationKeys.contains($0.key) }
            CGImageDestinationSetProperties(destination, kept as CFDictionary)
        }

        let base = imageProperties(quality: quality)
        for index in 0..<frames {
            try checkCancellation()
            let image = try thumbnail(at: index, limit: limit)
            var properties = base
            // Each frame carries its own delay.
            if frames > 1, let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] {
                for key in animationKeys {
                    if let block = frame[key] { properties[key] = block }
                }
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            if #available(macOS 15.0, *), let gainMap {
                CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeISOGainMap, gainMap)
            }
            progress(Double(index + 1) / Double(frames))
        }
        guard CGImageDestinationFinalize(destination) else {
            throw ImageBackendError.encodingFailed
        }
        return data as Data
    }

    // MARK: Decoding

    /// The thumbnail API is the one decoder path that resizes and applies
    /// EXIF orientation in a single step, so it is used even at full size.
    private func thumbnail(at index: Int, limit: Int) throws -> CGImage {
        if frames == 1, let cachedFrame, cachedFrame.limit == limit { return cachedFrame.image }
        let options = decodeOptions.merging([
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]) { $1 }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw ImageBackendError.unreadable
        }
        if frames == 1 { cachedFrame = (limit, image) }
        return image
    }

    /// Pixels for the PNG encoder. An upright image at full size is decoded
    /// directly, since the thumbnail path premultiplies alpha and would
    /// round translucent colors.
    private func preparedBitmap(limit: Int) throws -> PreparedBitmap {
        if let cachedBitmap, cachedBitmap.limit == limit { return cachedBitmap }
        let upright = (sourceProperties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        let image = limit >= longest && upright
            ? CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary)
            : nil
        var bitmap = try RGBABitmap(image ?? thumbnail(at: 0, limit: limit))
        bitmap.clearHiddenColors()
        let metadata = settings.keepMetadata ? metadataChunks(width: bitmap.width, height: bitmap.height) : []
        let prepared = PreparedBitmap(limit: limit, bitmap: bitmap, metadata: metadata)
        cachedBitmap = prepared
        return prepared
    }

    // MARK: Metadata

    private func imageProperties(quality: Double) -> [CFString: Any] {
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        var tiff: [CFString: Any] = [:]
        if settings.keepMetadata {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let block = sourceProperties[key] { properties[key] = block }
            }
            // The pixels are already upright, so any stored orientation must be reset.
            if let block = sourceProperties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff = block
                tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            }
            properties[kCGImagePropertyOrientation] = 1
        }
        // LZW. ImageIO otherwise writes TIFF uncompressed.
        if type.conforms(to: .tiff) {
            tiff[kCGImagePropertyTIFFCompression] = 5
        }
        if !tiff.isEmpty {
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        return properties
    }

    /// EXIF, GPS and IPTC as PNG chunks. ImageIO writes them into a blank
    /// image of the same size, so dimensions in the EXIF block match, and
    /// its metadata chunks are copied over.
    private func metadataChunks(width: Int, height: Int) -> [PNGChunk] {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ),
            let blank = context.makeImage()
        else { return [] }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return []
        }
        CGImageDestinationAddImage(destination, blank, imageProperties(quality: 1) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return [] }
        return PNGChunk.chunks(in: data as Data).filter { ["eXIf", "iTXt", "tEXt", "zTXt"].contains($0.type) }
    }
}

/// A decoded image at one size, with what every PNG attempt at that size
/// shares. Each part is made on first use.
private final class PreparedBitmap {
    let limit: Int
    let bitmap: RGBABitmap
    let metadata: [PNGChunk]
    /// The image's own palette, when it has at most 256 colors.
    lazy var exactColors = IndexedBitmap(exactColorsOf: bitmap)
    lazy var lossless = PNGEncoder.encodeLossless(bitmap, exactColors: exactColors, extra: metadata)
    lazy var quickLossless = PNGEncoder.encodeLossless(bitmap, exactColors: exactColors, extra: metadata, quick: true)
    private lazy var quantizer = PaletteQuantizer(bitmap)
    private var preparedPalettes: [Int: PNGEncoder.PreparedPalette] = [:]

    init(limit: Int, bitmap: RGBABitmap, metadata: [PNGChunk]) {
        self.limit = limit
        self.bitmap = bitmap
        self.metadata = metadata
    }

    /// The image reduced to a palette of `colors` and pre-filtered, kept for
    /// the final pass of a search so ordering, filtering and quick filter
    /// selection do not run a second time.
    func preparedPalette(colors: Int) -> PNGEncoder.PreparedPalette {
        if let known = preparedPalettes[colors] { return known }
        let indexed = quantizer.remap(bitmap, to: quantizer.palette(size: colors))
        let prepared = PNGEncoder.prepare(indexed)
        preparedPalettes[colors] = prepared
        return prepared
    }
}

extension PNGChunk {
    /// Every chunk in a PNG file, in order.
    static func chunks(in file: Data) -> [PNGChunk] {
        let bytes = [UInt8](file)
        var chunks: [PNGChunk] = []
        var offset = 8
        while offset + 12 <= bytes.count {
            let length = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            let body = offset + 8
            guard body + length + 4 <= bytes.count else { break }
            let type = String(decoding: bytes[offset + 4..<body], as: UTF8.self)
            chunks.append(PNGChunk(type: type, body: Data(bytes[body..<body + length])))
            offset = body + length + 4
        }
        return chunks
    }
}
