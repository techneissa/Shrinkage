import AVFoundation
import Foundation

enum VideoCodec: String, CaseIterable, Identifiable, Sendable, Codable {
    case hevc
    case h264

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hevc: "HEVC"
        case .h264: "H.264"
        }
    }

    var avCodec: AVVideoCodecType {
        switch self {
        case .hevc: .hevc
        case .h264: .h264
        }
    }

    /// HEVC reaches the same quality with fewer bits.
    var bitrateFactor: Double {
        switch self {
        case .hevc: 0.65
        case .h264: 1.0
        }
    }
}

enum VideoQuality: String, CaseIterable, Identifiable, Sendable, Codable {
    case low
    case medium
    case high

    var id: String { rawValue }

    var label: String { rawValue.capitalized }

    /// Bits per pixel per frame for H.264.
    var bitsPerPixel: Double {
        switch self {
        case .low: 0.04
        case .medium: 0.08
        case .high: 0.15
        }
    }
}

enum VideoAudio: String, CaseIterable, Identifiable, Sendable, Codable {
    case keep
    case aac
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: "Keep"
        case .aac: "AAC"
        case .none: "None"
        }
    }

    static let aacBitrate = 96_000
}

/// What happens to HDR sources. SDR sources are never touched.
enum VideoHDR: String, CaseIterable, Identifiable, Sendable, Codable {
    case keep
    case sdr

    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: "Keep"
        case .sdr: "SDR"
        }
    }
}

/// The file a video is written as. Same keeps the original's where the Mac
/// can write it; the rest convert.
enum VideoFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case same, mp4, mov, mkv

    var id: String { rawValue }

    var label: String {
        switch self {
        case .same: "Same"
        case .mp4: "MP4"
        case .mov: "MOV"
        case .mkv: "MKV"
        }
    }

    /// MKV needs ffmpeg; the others AVFoundation writes.
    static func available(hasFFmpeg: Bool) -> [VideoFormat] {
        hasFFmpeg ? allCases : allCases.filter { $0 != .mkv }
    }
}

struct VideoSettings: Codable, Equatable, Sendable {
    var codec: VideoCodec = .hevc
    var format: VideoFormat = .same
    /// Lines of resolution, as in 1080p: the shorter side in pixels, so a
    /// portrait clip gets the same treatment as a landscape one. `0` keeps
    /// the original size. The key predates the short-side reading.
    var maxDimension: Int = 1080
    var quality: VideoQuality = .medium
    var hdr: VideoHDR = .keep
    var audio: VideoAudio = .keep
    /// Size in bytes the result should fit under, or `TargetSize.off`.
    var targetSize: Int64 = TargetSize.off
    /// Carries the recording date, location, camera and title over.
    var keepMetadata: Bool = true

    static let dimensionPresets: [Int] = [0, 2160, 1440, 1080, 720, 480]
    static let targetPresets: [Int64] = [0, 10_000_000, 25_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000]
    /// Lowest video bitrate a target size may push the encoder to.
    static let minimumTargetBitrate = 100_000

    /// H.264 here is always 8-bit, so HDR can only be kept with HEVC.
    var keepsHDR: Bool {
        codec == .hevc && hdr == .keep
    }

    static func dimensionLabel(_ pixels: Int) -> String {
        pixels == 0 ? "Original" : "\(pixels)p"
    }

    /// Output size with even dimensions, never upscaled. 1080p turns 4K
    /// into 1920 × 1080 and a portrait 2160 × 3840 clip into 1080 × 1920.
    func outputSize(for natural: CGSize) -> CGSize {
        let shortest = min(natural.width, natural.height)
        guard maxDimension > 0, shortest > Double(maxDimension) else {
            return CGSize(width: Self.even(natural.width), height: Self.even(natural.height))
        }
        let scale = Double(maxDimension) / shortest
        return CGSize(width: Self.even(natural.width * scale), height: Self.even(natural.height * scale))
    }

    func bitrate(for size: CGSize, frameRate: Float) -> Int {
        let fps = Double(frameRate > 0 ? frameRate : 30)
        let raw = quality.bitsPerPixel * size.width * size.height * fps * codec.bitrateFactor
        return Int(max(raw, 250_000))
    }

    /// The bitrate Quality asks for, or with a target size the share of the
    /// budget left after the sound, whichever is lower. A generous target
    /// never makes the file bigger than Quality alone would.
    func videoBitrate(for size: CGSize, frameRate: Float, seconds: Double, audioBitrate: Int) -> Int {
        let byQuality = bitrate(for: size, frameRate: frameRate)
        guard targetSize > TargetSize.off, seconds > 0 else { return byQuality }
        let budget = Double(targetSize) * 8 * 0.95 / seconds - Double(audioBitrate)
        return min(byQuality, max(Int(budget), Self.minimumTargetBitrate))
    }

    private static func even(_ value: Double) -> Double {
        max(2, (value / 2).rounded(.toNearestOrEven) * 2)
    }
}

extension VideoSettings {
    /// Settings saved by an older build keep every field they have.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = VideoSettings()
        codec = container.value(.codec, default: defaults.codec)
        format = container.value(.format, default: defaults.format)
        maxDimension = container.value(.maxDimension, default: defaults.maxDimension)
        quality = container.value(.quality, default: defaults.quality)
        hdr = container.value(.hdr, default: defaults.hdr)
        audio = container.value(.audio, default: defaults.audio)
        targetSize = container.value(.targetSize, default: defaults.targetSize)
        keepMetadata = container.value(.keepMetadata, default: defaults.keepMetadata)
    }
}
