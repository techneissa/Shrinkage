import CoreGraphics
import Foundation

/// The ffmpeg side of `VideoBackend`, for movies AVFoundation cannot read.
/// It follows the AVFoundation side: the same size, bitrate and sound
/// rules, so a Matroska file comes out as the MOV next to it would.
extension VideoBackend {
    /// Sound MP4 can carry as it is and AVFoundation plays. MP3 is left
    /// out: AVFoundation does not see an MP3 track in an MP4 file.
    static let mp4AudioCodecs: Set<String> = ["aac", "ac3", "eac3", "alac", "opus", "flac"]

    /// How an HDR source is handled.
    enum FFmpegHDR: Equatable {
        /// An SDR source, left as it is.
        case none
        /// 10-bit HEVC with the source's color tags.
        case keep
        /// Tone mapped to BT.709 by VideoToolbox.
        case toneMap
    }

    /// HEVC with HDR set to Keep keeps HDR. Anything else becomes SDR when
    /// this ffmpeg can tone map. When it cannot, HEVC keeps HDR rather than
    /// write a washed-out picture, and H.264, which cannot carry HDR here,
    /// is refused.
    static func ffmpegHDR(
        _ video: MediaProbe.Video,
        settings: VideoSettings,
        capabilities: FFmpeg.Capabilities
    ) throws -> FFmpegHDR {
        guard video.isHDR else { return .none }
        if settings.keepsHDR { return .keep }
        if capabilities.canToneMap { return .toneMap }
        if settings.codec == .hevc { return .keep }
        throw FFmpegError.cannotToneMap
    }

    static func ffmpegAudioPlan(_ probe: MediaProbe, settings: VideoSettings, container: VideoContainer = .mp4) -> AudioPlan {
        guard let audio = probe.audio else { return .none }
        switch settings.audio {
        case .keep:
            return container.copyableAudio.contains(audio.codec) ? .passthrough(bitrate: audio.estimatedBitRate) : .aac
        case .aac: return .aac
        case .none: return .none
        }
    }

    /// Bitrate arithmetic, as for AVFoundation. Throws when the file would
    /// be refused by the run.
    static func ffmpegEstimate(
        _ probe: MediaProbe,
        settings: VideoSettings,
        capabilities: FFmpeg.Capabilities
    ) throws -> Int64 {
        guard let video = probe.video else { throw MediaError.noTrack("video") }
        _ = try capabilities.videoEncoder(settings.codec)
        _ = try ffmpegHDR(video, settings: settings, capabilities: capabilities)
        let audio = ffmpegAudioPlan(probe, settings: settings)
        let size = settings.outputSize(for: video.displaySize)
        let bitrate = settings.videoBitrate(
            for: size, frameRate: video.frameRate, seconds: probe.duration, audioBitrate: audio.bitrate
        )
        return Int64(Double(bitrate + audio.bitrate) / 8 * probe.duration)
    }

    /// The only place that maps `VideoSettings` onto ffmpeg options. Only
    /// the first video and audio streams are kept; subtitles, data,
    /// chapters and metadata such as location are dropped, as AVFoundation
    /// drops them.
    static func ffmpegArguments(
        source: URL,
        destination: URL,
        probe: MediaProbe,
        settings requested: VideoSettings,
        capabilities: FFmpeg.Capabilities
    ) throws -> [String] {
        guard let video = probe.video else { throw MediaError.noTrack("video") }
        // The destination's name says what to write; see `outputFileName`.
        let container = VideoContainer(extension: destination.pathExtension) ?? .mp4
        let settings = container.settings(requested)
        let encoder = try capabilities.videoEncoder(settings.codec)
        let hdr = try ffmpegHDR(video, settings: settings, capabilities: capabilities)
        let audio = ffmpegAudioPlan(probe, settings: settings, container: container)
        // ffmpeg turns the picture upright first, so the size is the shown one.
        let size = settings.outputSize(for: video.displaySize)
        let bitrate = settings.videoBitrate(
            for: size, frameRate: video.frameRate, seconds: probe.duration, audioBitrate: audio.bitrate
        )
        let (width, height) = (Int(size.width), Int(size.height))
        // A display matrix is applied by ffmpeg itself; a `rotate` tag is
        // not, so the turn is made here and the tag is cleared so a player
        // does not turn the picture again.
        let upright = video.uprightFilter.map { $0 + "," } ?? ""

        var args = FFmpeg.commonArguments
        if hdr == .toneMap {
            args += ["-init_hw_device", "videotoolbox=vt", "-filter_hw_device", "vt"]
        }
        args += ["-i", FFmpeg.path(source), "-map", "0:\(video.index)"]
        if audio != .none, let track = probe.audio {
            args += ["-map", "0:\(track.index)"]
        }
        if settings.keepMetadata {
            args += ["-map_metadata", "0", "-sn", "-dn"]
        } else {
            args += ["-map_metadata", "-1", "-map_chapters", "-1", "-sn", "-dn"]
        }
        if video.rotatedByTag {
            args += ["-metadata:s:v:0", "rotate="]
        }

        switch hdr {
        case .none:
            args += ["-vf", "\(upright)scale=\(width):\(height),format=yuv420p"]
        case .keep:
            let tenBit = encoder == "libx265" ? "yuv420p10le" : "p010le"
            args += [
                "-vf", "\(upright)scale=\(width):\(height),format=\(tenBit)",
                "-profile:v", "main10",
                "-color_primaries", video.colorPrimaries ?? "bt2020",
                "-color_trc", video.colorTransfer ?? "arib-std-b67",
                "-colorspace", video.colorSpace ?? "bt2020nc",
            ]
        case .toneMap:
            // VideoToolbox converts the color, tone mapping as AVFoundation
            // does, and scales in the same pass. The mastering display and
            // light level data describe the HDR picture, so it goes; a
            // player would otherwise tone map the SDR result a second time.
            let sideData = ["MASTERING_DISPLAY_METADATA", "CONTENT_LIGHT_LEVEL", "DYNAMIC_HDR_PLUS"]
                .map { "sidedata=mode=delete:type=\($0)," }.joined()
            let toneMap = "scale_vt=w=\(width):h=\(height):color_matrix=bt709:color_primaries=bt709:color_transfer=bt709"
            args += [
                "-vf", "\(sideData)\(upright)format=p010le,hwupload,\(toneMap),hwdownload,format=p010le,format=yuv420p",
                "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            ]
        }

        args += ["-c:v", encoder, "-b:v", "\(bitrate)"]
        if settings.targetSize > TargetSize.off {
            // An average alone lets VideoToolbox overshoot on busy
            // pictures; a cap over two seconds keeps the file under target.
            args += ["-maxrate", "\(bitrate)", "-bufsize", "\(bitrate * 2)"]
        }
        if encoder.hasSuffix("_videotoolbox") {
            // A Mac without a hardware encoder for the codec still converts.
            args += ["-allow_sw", "1"]
        }
        if encoder == "libx265" {
            args += ["-x265-params", "log-level=error"]
        }
        if settings.codec == .hevc, container.isQuickTimeFamily {
            // The tag QuickTime and iOS need to play HEVC.
            args += ["-tag:v", "hvc1"]
        }

        switch audio {
        case .passthrough:
            args += ["-c:a", "copy"]
        case .aac:
            let rate = probe.audio?.sampleRate == 48_000 ? 48_000 : 44_100
            args += ["-c:a", capabilities.aacEncoder, "-b:a", "\(VideoAudio.aacBitrate)", "-ac", "2", "-ar", "\(rate)"]
        case .none:
            args += ["-an"]
        }
        if container.isQuickTimeFamily {
            // use_metadata_tags keeps Apple's own keys, such as the location.
            args += ["-movflags", settings.keepMetadata ? "+faststart+use_metadata_tags" : "+faststart"]
        }
        args += ["-f", container.ffmpegFormat, "-y", FFmpeg.path(destination)]
        return args
    }
}
