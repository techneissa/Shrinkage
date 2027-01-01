import Accelerate
import CoreGraphics
import Foundation

/// 8-bit pixels with straight (not premultiplied) alpha, four bytes each,
/// top row first. This is the input of the PNG encoder and the quantizer.
struct RGBABitmap {
    /// How the PNG describes its colors.
    enum Profile: Equatable {
        /// An `sRGB` chunk.
        case sRGB
        /// No color chunk, as the source had none worth keeping.
        case untagged
        /// An RGB ICC profile such as Display P3, kept so colors do not shift.
        case icc(Data)
    }

    let width: Int
    let height: Int
    var pixels: [UInt8]
    let profile: Profile

    init(width: Int, height: Int, pixels: [UInt8], profile: Profile = .sRGB) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.profile = profile
    }

    /// Converts through vImage, which undoes premultiplied alpha exactly
    /// where a drawing context would round it away.
    init(_ image: CGImage) throws {
        let (space, profile) = Self.workingSpace(for: image.colorSpace)
        // Gray pixels are read as gray and alpha, then spread to RGBA.
        let channels = space.model == .monochrome ? 2 : 4
        guard let format = vImage_CGImageFormat(
            bitsPerComponent: 8,
            bitsPerPixel: 8 * channels,
            colorSpace: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        ) else { throw ImageBackendError.unreadable }
        let buffer = try vImage_Buffer(cgImage: image, format: format)
        defer { buffer.free() }

        let width = Int(buffer.width)
        let height = Int(buffer.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBufferPointer { target in
            for y in 0..<height {
                let row = buffer.data.advanced(by: y * buffer.rowBytes).assumingMemoryBound(to: UInt8.self)
                let out = target.baseAddress! + y * width * 4
                if channels == 4 {
                    out.update(from: row, count: width * 4)
                } else {
                    for x in 0..<width {
                        let gray = row[x * 2]
                        out[x * 4] = gray; out[x * 4 + 1] = gray; out[x * 4 + 2] = gray
                        out[x * 4 + 3] = row[x * 2 + 1]
                    }
                }
            }
        }
        self.init(width: width, height: height, pixels: pixels, profile: profile)
    }

    /// RGB images keep their own color space, tagged by name or profile.
    /// Gray images go untagged, as PNG readers assume gamma 2.2 for them, so
    /// a gray in any other curve (a linear or gamma 1.8 profile) is converted
    /// to gamma 2.2 here and keeps its look. Anything else, such as CMYK,
    /// becomes sRGB.
    private static func workingSpace(for space: CGColorSpace?) -> (CGColorSpace, Profile) {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        var space = space ?? sRGB
        if space.model == .indexed, let base = space.baseColorSpace {
            space = base
        }
        switch space.model {
        case .rgb:
            let name = space.name as String?
            if name == CGColorSpace.sRGB as String || name == "kCGColorSpaceDeviceRGB" {
                return (space, .sRGB)
            }
            if let icc = space.copyICCData() as Data? {
                return (space, .icc(icc))
            }
            return (sRGB, .sRGB)
        case .monochrome:
            let gamma22 = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
            let isGamma22 = (space.name as String?) == CGColorSpace.genericGrayGamma2_2 as String
            return (isGamma22 ? space : gamma22, .untagged)
        default:
            return (sRGB, .sRGB)
        }
    }

    /// Fully transparent pixels become transparent black. They look the
    /// same, and a single invisible color compresses far better.
    mutating func clearHiddenColors() {
        pixels.withUnsafeMutableBufferPointer { p in
            var i = 0
            while i < p.count {
                if p[i + 3] == 0 {
                    p[i] = 0; p[i + 1] = 0; p[i + 2] = 0
                }
                i += 4
            }
        }
    }

    var isOpaque: Bool {
        pixels.withUnsafeBufferPointer { p in
            var i = 3
            while i < p.count {
                if p[i] != 255 { return false }
                i += 4
            }
            return true
        }
    }

    var isGray: Bool {
        pixels.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                if p[i] != p[i + 1] || p[i] != p[i + 2] { return false }
                i += 4
            }
            return true
        }
    }

    /// Grayscale output cannot carry an RGB profile.
    var mayBeGray: Bool {
        if case .icc = profile { return false }
        return true
    }
}
