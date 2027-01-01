import AVFoundation
import Foundation

/// What a sound is written as. Same keeps the original's format and its
/// kind of compression where the Mac can write it; the rest name a codec,
/// and with it a file type.
enum AudioFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case same
    case aac
    case mp3
    case opus
    case ogg
    case flac
    case alac

    var id: String { rawValue }

    var label: String {
        switch self {
        case .same: "Same"
        case .aac: "AAC"
        case .mp3: "MP3"
        case .opus: "Opus"
        case .ogg: "Ogg Vorbis"
        case .flac: "FLAC"
        case .alac: "Apple Lossless"
        }
    }

    /// The name on its segment, where the full one would not fit.
    var shortLabel: String {
        switch self {
        case .ogg: "Ogg"
        case .alac: "ALAC"
        default: label
        }
    }

    /// The codec a named format asks for; nil for Same, which depends on the file.
    var codec: AudioCodec? {
        switch self {
        case .same: nil
        case .aac: .aac
        case .mp3: .mp3
        case .opus: .opus
        case .ogg: .vorbis
        case .flac: .flac
        case .alac: .alac
        }
    }

    /// FLAC and Apple Lossless, which cannot trade quality for size.
    var isLossless: Bool { codec?.isLossless == true }

    /// The formats this Mac can write: AVFoundation's always, the others
    /// when ffmpeg has their encoder. `encoders` is nil without ffmpeg.
    static func available(encoders: Set<String>?) -> [AudioFormat] {
        allCases.filter { format in
            guard let encoder = format.codec?.ffmpegEncoder else { return true }
            return encoders?.contains(encoder) == true
        }
    }
}

struct AudioSettings: Codable, Equatable, Sendable {
    var format: AudioFormat = .same
    /// Bitrate in kbps for lossy results. Ignored for lossless.
    var bitrate: Int = 128
    var mono: Bool = false
    /// Size in bytes the result should fit under, or `TargetSize.off`.
    /// Lossless cannot trade quality for size, so with Same a target turns
    /// a lossless original into AAC; FLAC and Apple Lossless ignore it.
    var targetSize: Int64 = TargetSize.off
    /// Carries the title, artist, album, track number, cover art and
    /// chapters over.
    var keepMetadata: Bool = true

    static let bitratePresets: [Int] = [64, 96, 128, 192, 256]
    static let targetPresets: [Int64] = [0, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 25_000_000]

    var usesTarget: Bool {
        !format.isLossless && targetSize > TargetSize.off
    }

    /// The format is saved under its own key: the older "format" key held
    /// Lossy or Lossless and is read only to carry that choice over.
    private enum CodingKeys: String, CodingKey {
        case format = "audioFormat"
        case bitrate, mono, targetSize, keepMetadata
    }

    private enum LegacyKeys: String, CodingKey {
        case format
    }
}

extension AudioSettings {
    /// Settings saved by an older build keep every field they have.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AudioSettings()
        if let format = try? container.decode(AudioFormat.self, forKey: .format) {
            self.format = format
        } else {
            // Lossy ("aac") becomes Same, which keeps lossy files lossy;
            // Lossless becomes Apple Lossless.
            let legacy = try? decoder.container(keyedBy: LegacyKeys.self).decode(String.self, forKey: .format)
            format = legacy == "lossless" ? .alac : defaults.format
        }
        bitrate = container.value(.bitrate, default: defaults.bitrate)
        mono = container.value(.mono, default: defaults.mono)
        targetSize = container.value(.targetSize, default: defaults.targetSize)
        keepMetadata = container.value(.keepMetadata, default: defaults.keepMetadata)
    }
}
