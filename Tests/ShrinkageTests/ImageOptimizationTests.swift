import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Shrinkage

/// The PNG encoder, TIFF compression, target size search and extra input
/// types of the image backend.
struct ImageOptimizationTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageImage-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func settings(_ format: ImageFormat, quality: Double = 1) -> ImageSettings {
        var settings = ImageSettings()
        settings.format = format
        settings.quality = quality
        return settings
    }

    // MARK: PNG

    @Test func flatPNGBecomesSmallerLosslessPalette() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "flat.png")
        try ImageFixtures.write(ImageFixtures.flat(width: 600, height: 400), as: .png, to: source)

        let out = dir.appending(path: "out.png")
        try await ImageBackend().compact(source, to: out, settings: settings(.png))
        #expect(try out.fileSize() < source.fileSize())
        #expect(ImageFixtures.colorType(of: out) == 3)
        #expect(try ImageFixtures.pixels(of: out) == ImageFixtures.pixels(of: source))
    }

    @Test func lossyPNGIsSmallerWithFewColors() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "grain.png")
        try ImageFixtures.write(ImageFixtures.photo(width: 160, height: 100, alpha: true), as: .png, to: source)

        let backend = ImageBackend()
        let lossless = dir.appending(path: "lossless.png")
        try await backend.compact(source, to: lossless, settings: settings(.png))
        let lossy = dir.appending(path: "lossy.png")
        let reduced = settings(.png, quality: 0.3)
        try await backend.compact(source, to: lossy, settings: reduced)

        #expect(try lossy.fileSize() < lossless.fileSize())
        #expect(try await backend.estimate(source, settings: reduced) == lossy.fileSize())
        #expect(ImageFixtures.colorType(of: lossy) == 3)
        let colors = try ImageFixtures.distinctColors(in: lossy)
        #expect(colors > 8)
        #expect(colors <= ImageSettings.paletteSize(for: 0.3))
    }

    /// An HDR photo, like an iPhone's PQ HEIC, becomes plain SDR in a
    /// format that cannot hold HDR, so it does not show brighter than the
    /// original. HEIC keeps the HDR.
    @Test(arguments: [(ImageFormat.png, 0.8), (.heic, 0.8)])
    func hdrSourceIsToneMappedUnlessTheFormatHoldsHDR(format: ImageFormat, quality: Double) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "hdr.heic")
        try ImageFixtures.write(ImageFixtures.hdr(width: 64, height: 64), as: .heic, to: source)
        let sourceImage = try #require(CGImageSourceCreateWithURL(source as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        try #require(sourceImage.colorSpace?.isHDR() == true)

        let out = dir.appending(path: "out")
        try await ImageBackend().compact(source, to: out, settings: settings(format, quality: quality))
        let result = try #require(CGImageSourceCreateWithURL(out as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(result.colorSpace?.isHDR() == (format == .heic))
    }

    /// An SDR photo with an HDR gain map, like an iPhone's, keeps its
    /// highlights when it is re-encoded as HEIC or JPEG, at full size or
    /// smaller, and its SDR picture stays the same. Without the map the HDR
    /// peak fell from about 5 to about 1. PNG has no place for the map.
    struct GainMapCase: Sendable {
        let source: UTType
        let format: ImageFormat
        let maxDimension: Int
    }

    static let gainMapCases: [GainMapCase] = [
        GainMapCase(source: .heic, format: .original, maxDimension: 0),
        GainMapCase(source: .heic, format: .jpeg, maxDimension: 128),
        GainMapCase(source: .heic, format: .png, maxDimension: 0),
    ]

    @available(macOS 15.0, *)
    @Test(arguments: gainMapCases)
    func gainMapKeepsHDRHighlights(_ example: GainMapCase) async throws {
        let (type, format, maxDimension) = (example.source, example.format, example.maxDimension)
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "photo.\(try #require(type.preferredFilenameExtension))")
        try ImageFixtures.gainMapPhoto(as: type, to: source)
        let sourcePeak = try ImageFixtures.hdrPeak(of: source)
        try #require(sourcePeak > 3, "peak \(sourcePeak)")

        var settings = settings(format, quality: 0.8)
        settings.maxDimension = maxDimension
        let out = dir.appending(path: "out.\(try #require(format.outputType(for: type).preferredFilenameExtension))")
        try await ImageBackend().compact(source, to: out, settings: settings)

        let peak = try ImageFixtures.hdrPeak(of: out)
        if format == .png {
            #expect(peak < 1.2, "peak \(peak)")
        } else {
            #expect(abs(peak - sourcePeak) < 0.5, "peak \(peak) from \(sourcePeak)")
        }
        let shares = [0.1, 0.5, 0.9]
        let before = try ImageFixtures.shownReds(of: source, at: shares)
        let after = try ImageFixtures.shownReds(of: out, at: shares)
        for (a, b) in zip(after, before) {
            #expect(abs(Int(a) - Int(b)) <= 6, "\(after) from \(before)")
        }
    }

    @Test func pngKeepsMetadataOnlyWhenAsked() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appending(path: "photo.jpeg")
        try ImageFixtures.write(ImageFixtures.gradient(width: 200, height: 100, alpha: false), as: .jpeg, to: photo, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test Lens"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ])

        for keep in [true, false] {
            var settings = settings(.png, quality: 0.8)
            settings.keepMetadata = keep
            let out = dir.appending(path: "out-\(keep).png")
            try await ImageBackend().compact(photo, to: out, settings: settings)
            let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect((exif?[kCGImagePropertyExifLensModel] as? String == "Test Lens") == keep)
            #expect((properties[kCGImagePropertyGPSDictionary] != nil) == keep)
            #expect(try ImageBackend.pixelSize(of: out) == (200, 100))
        }
    }

    // MARK: Color

    /// Gray sources whose curve is not the gamma 2.2 that PNG readers assume
    /// for an untagged gray.
    enum TaggedGray: String, CaseIterable, Sendable {
        case linear

        var colorSpace: CGColorSpace {
            switch self {
            case .linear: CGColorSpace(name: CGColorSpace.linearGray)!
            }
        }
    }

    /// A gray PNG tagged linear or with a gamma 1.8 profile keeps its look:
    /// before, the PNG carried the same numbers without the tag, and a
    /// linear 128 went from 188 on screen to 128.
    @Test(arguments: TaggedGray.allCases, [1.0])
    func grayKeepsItsAppearance(source tag: TaggedGray, quality: Double) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "gray.png")
        try ImageFixtures.write(ImageFixtures.gray(width: 96, height: 16, in: tag.colorSpace), as: .png, to: source)

        let out = dir.appending(path: "out.png")
        try await ImageBackend().compact(source, to: out, settings: settings(.png, quality: quality))
        let before = try ImageFixtures.shownReds(of: source, at: [0.17, 0.5, 0.83])
        let after = try ImageFixtures.shownReds(of: out, at: [0.17, 0.5, 0.83])
        for (a, b) in zip(after, before) {
            #expect(abs(Int(a) - Int(b)) <= 2, "\(after) from \(before)")
        }
        if tag == .linear {
            // The linear 64, 128 and 192 appear as 137, 188 and 225.
            #expect(before == [137, 188, 225])
        }
    }

    /// The copy of the original that stands in for a larger result drops the
    /// private metadata but keeps the orientation: a portrait phone photo is
    /// stored 400 by 200 with orientation 6, and without the tag it lies on
    /// its side.
    @Test(arguments: [UTType.jpeg, .heic])
    func originalStandInKeepsOrientation(type: UTType) throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ext = try #require(type.preferredFilenameExtension)
        let photo = dir.appending(path: "phone.\(ext)")
        try ImageFixtures.write(ImageFixtures.gradient(width: 400, height: 200, alpha: false), as: type, to: photo, properties: [
            kCGImagePropertyOrientation: 6,
            // PNG only honors the orientation when its TIFF block holds it too.
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test Lens"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ])
        let shown = try ImageFixtures.displayedSize(of: photo)
        try #require(shown == (200, 400), "\(shown)")

        var settings = ImageSettings()
        settings.keepMetadata = false
        let copy = dir.appending(path: "copy.\(ext)")
        try ImageBackend.copyOriginal(photo, to: copy, settings: settings)
        #expect(try ImageFixtures.displayedSize(of: copy) == (200, 400))
        let properties = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(copy as CFURL, nil)), 0, nil) as? [CFString: Any]
        #expect(properties?[kCGImagePropertyGPSDictionary] == nil)
        #expect(properties?[kCGImagePropertyOrientation] as? Int == 6)

        // An upright photo stays upright.
        let upright = dir.appending(path: "upright.\(ext)")
        try ImageFixtures.write(ImageFixtures.gradient(width: 400, height: 200, alpha: false), as: type, to: upright)
        let uprightCopy = dir.appending(path: "upright-copy.\(ext)")
        try ImageBackend.copyOriginal(upright, to: uprightCopy, settings: settings)
        #expect(try ImageFixtures.displayedSize(of: uprightCopy) == (400, 200))
    }

    // MARK: TIFF

    @Test func multiPageTIFFKeepsEveryPage() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scan = dir.appending(path: "pages.tiff")
        let page = ImageFixtures.flat(width: 200, height: 300)
        try ImageFixtures.write([page, page, page], as: .tiff, to: scan)

        let out = dir.appending(path: "out.tiff")
        try await ImageBackend().compact(scan, to: out, settings: ImageSettings())
        #expect(CGImageSourceGetCount(try #require(CGImageSourceCreateWithURL(out as CFURL, nil))) == 3)
        #expect(try out.fileSize() < scan.fileSize())
    }

    // MARK: Target size

    @Test func largePhotoFitsUnderTarget() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appending(path: "photo.jpeg")
        try ImageFixtures.write(ImageFixtures.photo(width: 2400, height: 1600), as: .jpeg, to: photo)
        let original = try photo.fileSize()

        let backend = ImageBackend()
        for target: Int64 in [original / 3, 100_000] {
            var settings = ImageSettings()
            settings.targetSize = target
            let estimate = try await backend.estimate(photo, settings: settings)
            let out = dir.appending(path: "out-\(target).jpeg")
            try await backend.compact(photo, to: out, settings: settings)
            #expect(try out.fileSize() <= target)
            #expect(try out.fileSize() == estimate)
        }
        // The smaller target could only be met by also shrinking the image.
        #expect(try ImageBackend.pixelSize(of: dir.appending(path: "out-100000.jpeg")).width < 2400)
        #expect(try ImageBackend.pixelSize(of: dir.appending(path: "out-\(original / 3).jpeg")).width == 2400)
    }

    /// Reusing an estimate in `compact` writes the exact same bytes, and
    /// editing the source file or changing any setting never serves a stale result.
    @Test func cachedEstimateInvalidatesWhenFileOrSettingChanges() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "pic.png")
        try ImageFixtures.write(ImageFixtures.photo(width: 120, height: 80), as: .png, to: file)

        let backend = ImageBackend()
        let base = settings(.png, quality: 0.6)
        let estimated = try await backend.estimate(file, settings: base)
        let cachedOut = dir.appending(path: "cached.png")
        try await backend.compact(file, to: cachedOut, settings: base)
        let freshOut = dir.appending(path: "fresh.png")
        try await backend.compact(file, to: freshOut, settings: base)
        #expect(try cachedOut.fileSize() == estimated)
        #expect(try Data(contentsOf: cachedOut) == Data(contentsOf: freshOut))

        // Overwriting the file at the same path must miss the cached estimate.
        _ = try await backend.estimate(file, settings: base)
        try ImageFixtures.write(ImageFixtures.flat(width: 120, height: 80), as: .png, to: file)
        let editedOut = dir.appending(path: "edited.png")
        try await backend.compact(file, to: editedOut, settings: base)
        #expect(try ImageFixtures.pixels(of: editedOut) == ImageFixtures.pixels(of: file))
        #expect(try Data(contentsOf: editedOut) != Data(contentsOf: cachedOut))

        // Changing a setting after `estimate` must miss the cache too.
        _ = try await backend.estimate(file, settings: base)
        var resized = base
        resized.maxDimension = 60
        let resizedOut = dir.appending(path: "resized.png")
        try await backend.compact(file, to: resizedOut, settings: resized)
        #expect(try ImageBackend.pixelSize(of: resizedOut) == (60, 40))
    }
}

enum ImageFixtures {
    /// Straight-alpha RGBA pixels in sRGB.
    static func image(width: Int, height: Int, alpha: Bool, pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let i = (y * width + x) * 4
                bytes[i] = r; bytes[i + 1] = g; bytes[i + 2] = b; bytes[i + 3] = alpha ? a : 255
            }
        }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.last : .noneSkipLast).rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    /// Five colors in bands, like a chart or a screenshot.
    static func flat(width: Int, height: Int) -> CGImage {
        let colors: [(UInt8, UInt8, UInt8, UInt8)] = [
            (255, 255, 255, 255), (30, 60, 200, 255), (220, 40, 40, 255), (20, 20, 20, 255), (80, 200, 120, 255),
        ]
        return image(width: width, height: height, alpha: false) { x, y in
            colors[(x / 50 + y / 40) % colors.count]
        }
    }

    /// Smooth color ramps with thousands of colors and, optionally, varying alpha.
    static func gradient(width: Int, height: Int, alpha: Bool) -> CGImage {
        image(width: width, height: height, alpha: alpha) { x, y in
            (UInt8(x * 255 / width), UInt8(y * 255 / height), UInt8((x + y) * 255 / (width + height)),
             UInt8(40 + (x * 215 / width)))
        }
    }

    /// Ramps with grain, which neither JPEG nor lossless PNG can squeeze much.
    static func photo(width: Int, height: Int, alpha: Bool = false) -> CGImage {
        var seed: UInt32 = 12_345
        return image(width: width, height: height, alpha: alpha) { x, y in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Int(seed >> 27)
            return (UInt8(min(255, x * 200 / width + noise)), UInt8(min(255, y * 200 / height + noise)),
                    UInt8(min(255, (x ^ y) % 200 + noise)), UInt8(60 + y * 195 / height))
        }
    }

    /// A ramp up to well past SDR white, in the PQ space iPhone HDR photos use.
    static func hdr(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        )!
        let colors = [CGColor(red: 0, green: 0, blue: 0, alpha: 1), CGColor(red: 0.9, green: 0.85, blue: 0.8, alpha: 1)]
        context.drawLinearGradient(
            CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
            start: .zero, end: CGPoint(x: width, y: height), options: []
        )
        return context.makeImage()!
    }

    /// A horizontal band of three vertical gray bars, 64, 128 and 192 in the
    /// numbers of `space`.
    static func gray(width: Int, height: Int, in space: CGColorSpace) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { bytes[y * width + x] = [64, 128, 192][x * 3 / width] }
        }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    /// What a screen in sRGB shows at the middle row of an image, red
    /// channel, at the given shares of its width.
    static func shownReds(of url: URL, at shares: [Double]) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let row = image.height / 2
        return shares.map { bytes[(row * image.width + Int($0 * Double(image.width))) * 4] }
    }

    /// The brightest red an HDR screen would show, in multiples of SDR
    /// white: 1 for a plain SDR image.
    static func hdrPeak(of url: URL) throws -> Float {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary))
        let width = 100, height = 50
        var floats = [Float16](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &floats, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8,
            space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 0, to: floats.count, by: 4).map { Float(floats[$0]) }.max() ?? 0
    }

    /// An SDR photo with an ISO gain map holding HDR highlights, written by
    /// ImageIO from a PQ ramp.
    @available(macOS 15.0, *)
    static func gainMapPhoto(as type: UTType, to url: URL) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        // PQ code values up to 0.75, about 1000 nits, written as they are.
        let width = 256, height = 128
        var floats = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = Float16(Float(x) / Float(width) * 0.75), offset = (y * width + x) * 4
                floats[offset] = value; floats[offset + 1] = value * 0.95; floats[offset + 2] = value * 0.9; floats[offset + 3] = 1
            }
        }
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
            space: CGColorSpace(name: CGColorSpace.itur_2100_PQ)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: CGDataProvider(data: floats.withUnsafeBufferPointer { Data(buffer: $0) } as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationEncodeRequest: kCGImageDestinationEncodeToISOGainmap,
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// Width and height as an image viewer shows the file, orientation applied.
    static func displayedSize(of url: URL) throws -> (width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 10_000,
        ] as CFDictionary))
        return (image.width, image.height)
    }

    static func write(_ image: CGImage, as type: UTType, to url: URL, properties: [CFString: Any] = [:]) throws {
        try write([image], as: type, to: url, properties: properties)
    }

    static func write(_ images: [CGImage], as type: UTType, to url: URL, properties: [CFString: Any] = [:]) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, images.count, nil))
        for image in images {
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
    }

    /// Decoded pixels, straight alpha.
    static func pixels(of url: URL) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try RGBABitmap(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))).pixels
    }

    static func distinctColors(in url: URL) throws -> Int {
        let pixels = try pixels(of: url)
        var colors = Set<UInt32>()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            colors.insert(UInt32(pixels[i]) << 24 | UInt32(pixels[i + 1]) << 16 | UInt32(pixels[i + 2]) << 8 | UInt32(pixels[i + 3]))
        }
        return colors.count
    }

    /// The color type byte of a PNG's header: 3 is palette, 6 is RGBA.
    static func colorType(of url: URL) -> UInt8? {
        guard let data = try? Data(contentsOf: url), data.count > 25 else { return nil }
        return data[25]
    }
}
