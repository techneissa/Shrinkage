import AVFoundation
import Foundation

/// The file a video is written to. A result keeps its original's format
/// when the Mac can write it: AVFoundation writes MOV, MP4 and M4V, and
/// ffmpeg Matroska and MPEG transport streams (AVCHD's .mts too). Anything
/// else, such as AVI or WebM, becomes MP4.
enum VideoContainer: String, CaseIterable, Sendable {
    case mov, mp4, m4v, mkv, ts

    /// AVFoundation's file type, or nil for the ones only ffmpeg writes.
    var avFileType: AVFileType? {
        switch self {
        case .mov: .mov
        case .mp4: .mp4
        case .m4v: .m4v
        case .mkv, .ts: nil
        }
    }

    var ffmpegFormat: String {
        switch self {
        case .mov: "mov"
        case .mp4, .m4v: "mp4"
        case .mkv: "matroska"
        case .ts: "mpegts"
        }
    }

    /// The settings as they apply to this container. QuickTime and Photos
    /// play H.264 in a transport stream but not HEVC, so a transport stream
    /// is written as H.264, and HDR, which needs HEVC here, becomes SDR.
    func settings(_ settings: VideoSettings) -> VideoSettings {
        guard self == .ts else { return settings }
        var adjusted = settings
        adjusted.codec = .h264
        return adjusted
    }

    /// QuickTime's family, which takes the hvc1 tag and the movflags.
    var isQuickTimeFamily: Bool { avFileType != nil }

    /// Sound ffmpeg can copy into this container as it is.
    var copyableAudio: Set<String> {
        switch self {
        case .ts: ["aac", "ac3", "eac3", "mp2", "mp3"]
        default: VideoBackend.mp4AudioCodecs
        }
    }

    init?(extension ext: String) {
        switch ext.lowercased() {
        case "mov", "qt": self = .mov
        case "mp4": self = .mp4
        case "m4v": self = .m4v
        case "mkv": self = .mkv
        case "ts", "mts", "m2ts", "m2t": self = .ts
        default: return nil
        }
    }

    /// Where the result of `file` goes, given whether ffmpeg is installed.
    static func output(for file: URL, hasFFmpeg: Bool) -> VideoContainer {
        guard let own = VideoContainer(extension: file.pathExtension) else { return .mp4 }
        return own.avFileType != nil || hasFFmpeg ? own : .mp4
    }
}
