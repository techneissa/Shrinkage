import AVFoundation
import Foundation

/// How a sound is compressed.
enum AudioCodec: Sendable, Equatable {
    case aac, alac, mp3, opus, vorbis, flac

    var isLossless: Bool { self == .alac || self == .flac }

    /// The ffmpeg encoder this codec needs, or nil for AAC and Apple
    /// Lossless, which AVFoundation writes and every ffmpeg has.
    var ffmpegEncoder: String? {
        switch self {
        case .aac, .alac: nil
        case .mp3: "libmp3lame"
        case .opus: "libopus"
        case .vorbis: "libvorbis"
        case .flac: "flac"
        }
    }

    /// Its name on a row: "MP3 128 kbps", "FLAC".
    var label: String {
        switch self {
        case .aac: "AAC"
        case .alac: "Apple Lossless"
        case .mp3: "MP3"
        case .opus: "Opus"
        case .vorbis: "Vorbis"
        case .flac: "FLAC"
        }
    }

    /// AVFoundation's format for the two it writes.
    var formatID: AudioFormatID? {
        switch self {
        case .aac: kAudioFormatMPEG4AAC
        case .alac: kAudioFormatAppleLossless
        default: nil
        }
    }

    /// The only container this codec goes in, or nil for AAC and Apple
    /// Lossless, which go in M4A, M4B or CAF.
    var ownContainer: AudioContainer? {
        switch self {
        case .aac, .alac: nil
        case .mp3: .mp3
        case .opus: .opus
        case .vorbis: .ogg
        case .flac: .flac
        }
    }
}

/// The file a sound is written to.
enum AudioContainer: String, CaseIterable, Sendable {
    case m4a, m4b, caf, mp3, ogg, opus, flac

    var fileExtension: String { rawValue }

    /// AVFoundation's file type, or nil for the ones only ffmpeg writes.
    var avFileType: AVFileType? {
        switch self {
        case .m4a, .m4b: .m4a
        case .caf: .caf
        case .mp3, .ogg, .opus, .flac: nil
        }
    }

    var ffmpegFormat: String {
        switch self {
        case .m4a, .m4b: "ipod"
        case .caf: "caf"
        case .mp3: "mp3"
        case .ogg: "ogg"
        case .opus: "opus"
        case .flac: "flac"
        }
    }

    /// M4A, M4B and CAF, which hold AAC or Apple Lossless.
    var isApple: Bool { avFileType != nil }

    /// The container a file's own extension names, if it is one of these.
    init?(extension ext: String) {
        switch ext.lowercased() {
        case "m4a": self = .m4a
        case "m4b": self = .m4b
        case "caf": self = .caf
        case "mp3": self = .mp3
        case "ogg", "oga": self = .ogg
        case "opus": self = .opus
        case "flac": self = .flac
        default: return nil
        }
    }
}

/// What a sound becomes: a codec in a container.
struct AudioTarget: Equatable, Sendable {
    let container: AudioContainer
    let codec: AudioCodec

    /// Resolves the Format setting for one file. A named format is written
    /// when the Mac can write it, and otherwise AAC or Apple Lossless stand
    /// in. Same keeps the original's format and its kind of compression:
    /// MP3 stays MP3 and FLAC stays FLAC. An uncompressed or unwritable
    /// original becomes Apple Lossless when it was lossless and AAC
    /// otherwise, in M4A. A target size needs a lossy result, so with Same
    /// it turns a lossless original into AAC.
    ///
    /// `encoders` is what ffmpeg encodes, nil without ffmpeg.
    /// `sourceIsLossless` says whether the original is lossless.
    static func resolve(
        for file: URL,
        settings: AudioSettings,
        encoders: Set<String>?,
        sourceIsLossless: Bool
    ) -> AudioTarget {
        let own = AudioContainer(extension: file.pathExtension)
        let apple = own?.isApple == true ? own! : .m4a
        func writable(_ codec: AudioCodec) -> Bool {
            codec.ffmpegEncoder.map { encoders?.contains($0) == true } ?? true
        }
        func named(_ codec: AudioCodec, fallback: AudioCodec) -> AudioTarget {
            guard writable(codec) else { return AudioTarget(container: apple, codec: fallback) }
            return AudioTarget(container: codec.ownContainer ?? apple, codec: codec)
        }

        if let codec = settings.format.codec {
            return named(codec, fallback: codec.isLossless ? .alac : .aac)
        }
        let lossless = sourceIsLossless && settings.targetSize == TargetSize.off
        switch own {
        case .mp3: return named(.mp3, fallback: .aac)
        // Ogg can also hold FLAC; that stays lossless, as Apple Lossless.
        case .ogg: return lossless ? AudioTarget(container: .m4a, codec: .alac) : named(.vorbis, fallback: .aac)
        case .opus: return named(.opus, fallback: .aac)
        case .flac: return lossless ? named(.flac, fallback: .alac) : AudioTarget(container: .m4a, codec: .aac)
        case .m4a, .m4b, .caf, nil: return AudioTarget(container: apple, codec: lossless ? .alac : .aac)
        }
    }

    /// The codec to write into `container`, a file name chosen earlier by
    /// `resolve`: that container's own codec, or for M4A, M4B and CAF the
    /// resolved one.
    func codec(in container: AudioContainer) -> AudioCodec {
        switch container {
        case .mp3: .mp3
        case .ogg: .vorbis
        case .opus: .opus
        case .flac: .flac
        case .m4a, .m4b, .caf: codec.ownContainer == nil ? codec : (codec.isLossless ? .alac : .aac)
        }
    }
}
